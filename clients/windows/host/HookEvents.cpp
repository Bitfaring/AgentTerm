#include "HookEvents.h"

#include <windows.h>

#include <cwchar>
#include <fstream>
#include <optional>

#include "AgentHooks.h"
#include "Files.h"
#include "Log.h"
#include "Text.h"

namespace agentterm::hooks {

namespace {

constexpr std::wstring_view kSession = L"session-";

/// The session of "session-3.events.001798903588123-4711"; nothing for a file that is still being
/// written, which has another name, and for what is none of a hook's.
std::optional<SessionId> SessionOf(const std::wstring& name) {
    const size_t dot = name.find(L'.');
    if (!name.starts_with(kSession) || dot == std::wstring::npos || dot == kSession.size()) return std::nullopt;
    const size_t last = dot + kEventsSuffix.size();
    if (name.compare(dot, kEventsSuffix.size(), kEventsSuffix) != 0 || name.find(L'.', last) != last || name.find(L'.', last + 1) != std::wstring::npos) return std::nullopt;
    uint64_t id = 0;
    for (const wchar_t digit : name.substr(kSession.size(), dot - kSession.size())) {
        if (digit < L'0' || digit > L'9') return std::nullopt;
        id = id * 10 + uint64_t(digit - L'0');
        if (id > UINT32_MAX) return std::nullopt;
    }
    return SessionId(id);
}

}

bool Save(std::string_view input, const std::string& agent, const std::string& event, const std::filesystem::path& file, double at) {
    const std::string record = Record(input, agent, event, at);
    const std::wstring process = std::to_wstring(GetCurrentProcessId());
    std::filesystem::path place = file;
    if (file.native().ends_with(kEventsSuffix)) {
        // In the order they began, by their names.
        wchar_t moment[32];
        swprintf(moment, std::size(moment), L".%015.0f-", at * 1000);
        place += moment + process;
    }
    // Written under another name and then put in place, so that the host finds it whole.
    const std::filesystem::path fresh = place.native() + L"." + process;
    {
        std::ofstream out(fresh, std::ios::binary | std::ios::trunc);
        out.write(record.data(), std::streamsize(record.size()));
        out.close();
        if (!out) return false;
    }
    // While a host from before 2.0 reads the one before, it cannot be replaced; nor can one be moved that
    // another program looks into.
    for (int attempt = 0; attempt < 100; ++attempt) {
        if (MoveFileExW(fresh.c_str(), place.c_str(), MOVEFILE_REPLACE_EXISTING)) return true;
        Sleep(5);
    }
    DeleteFileW(fresh.c_str());
    return false;
}

std::filesystem::path HookEvents::FileOf(SessionId id) const { return folder_ / (std::wstring(kSession) + std::to_wstring(id) + std::wstring(kEventsSuffix)); }

HookEvents::Taken HookEvents::TakeAll() {
    /// Longer than any program looks into a file that was just written.
    constexpr auto kLongestHeld = std::chrono::seconds(10);
    // In the order of their names.
    std::set<std::wstring> names;
    std::error_code error;
    for (std::filesystem::directory_iterator at(folder_, error), end; !error && at != end; at.increment(error)) names.insert(at->path().filename().wstring());
    std::erase_if(read_, [&](const std::wstring& name) { return !names.contains(name); });
    std::erase_if(held_, [&](const auto& one) { return !names.contains(one.first); });

    Taken taken;
    std::set<SessionId> waiting;
    for (const std::wstring& name : names) {
        const auto id = SessionOf(name);
        // What came after one that cannot be read yet waits for it.
        if (!id || waiting.contains(*id)) continue;
        const std::filesystem::path file = folder_ / name;
        if (!read_.contains(name)) {
            auto text = ReadText(file);
            const DWORD problem = text ? ERROR_SUCCESS : GetLastError();
            if (problem == ERROR_FILE_NOT_FOUND) continue;
            if (!text && Clock::now() - held_.try_emplace(name, Clock::now()).first->second < kLongestHeld) {
                waiting.insert(*id);
                taken.isMissed = true;
                continue;
            }
            if (text) taken.events.emplace_back(*id, std::move(*text));
            else Log("what a hook said could not be read (error " + std::to_string(problem) + "): " + ToUtf8(name));
            held_.erase(name);
            read_.insert(name);
        }
        DeleteFileW(file.c_str());
    }
    return taken;
}

}
