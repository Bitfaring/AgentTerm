#include "HostKeeper.h"

#include <winsock2.h>

#include <iphlpapi.h>

#include <vector>

#include "Files.h"
#include "HostSignal.h"
#include "Log.h"
#include "WebSocket.h"

namespace agentterm {

namespace {

constexpr auto kStartPatience = std::chrono::seconds(15);

std::string KeepsDyingWords() {
    return "It stopped unexpectedly " + std::to_string(host_exit::kDeathsThatBreak) + " times within a minute, so it is not started again by itself. Try Again starts it; its log is " + FromPath(StateDirectory() / "host.log") + ".";
}

/// The name of the program that listens on a port of this PC, when Windows tells.
std::string ProgramOnPort(uint16_t port) {
    ULONG size = 0;
    GetExtendedTcpTable(nullptr, &size, FALSE, AF_INET, TCP_TABLE_OWNER_PID_LISTENER, 0);
    // Some may have come since it said how large it is.
    std::vector<uint8_t> memory(size + 4096);
    size = ULONG(memory.size());
    if (GetExtendedTcpTable(memory.data(), &size, FALSE, AF_INET, TCP_TABLE_OWNER_PID_LISTENER, 0) != NO_ERROR) return {};
    const auto* table = reinterpret_cast<const MIB_TCPTABLE_OWNER_PID*>(memory.data());
    for (DWORD index = 0; index < table->dwNumEntries; ++index) {
        const auto& row = table->table[index];
        if (ntohs(uint16_t(row.dwLocalPort)) != port) continue;
        const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, row.dwOwningPid));
        wchar_t path[1024];
        DWORD length = DWORD(std::size(path));
        if (process && QueryFullProcessImageNameW(process.Get(), 0, path, &length)) return FromPath(std::filesystem::path(std::wstring_view(path, length)).filename());
    }
    return {};
}

/// What the host leaves where the next one looks for it.
std::optional<Json> Marker() {
    auto marker = ParseJson(ReadText(StateDirectory() / ("host-" + std::to_string(LocalPort()) + ".json")).value_or(""));
    if (!marker || !marker->is_object()) return std::nullopt;
    return marker;
}

bool IsRunning() { return IsHostRunning(LocalPort()); }

}

std::string HostKeeper::EnsureRunning() {
    if (IsRunning()) {
        wasRunning_ = true;
        return {};
    }
    // One that stops as asked, by whomever, takes its marker away or says in it why.
    if (wasRunning_.exchange(false)) {
        const auto marker = Marker();
        if (marker && !marker->contains("stopReason") && died) died();
    }
    if (keepsDying_) return KeepsDyingWords();
    const std::wstring program = (ProgramDirectory() / "agenttermd.exe").wstring();
    std::wstring command = CommandLine(program, {});
    STARTUPINFOW how{};
    how.cb = sizeof how;
    PROCESS_INFORMATION made{};
    // Out of this program's job, when it is in one that allows it: the sessions outlive the window.
    const DWORD flags = CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS;
    const std::wstring folder = ToPath(HomeDirectory()).wstring();
    if (!CreateProcessW(program.c_str(), command.data(), nullptr, nullptr, FALSE, flags | CREATE_BREAKAWAY_FROM_JOB, nullptr, folder.c_str(), &how, &made) &&
        !CreateProcessW(program.c_str(), command.data(), nullptr, nullptr, FALSE, flags, nullptr, folder.c_str(), &how, &made))
        return "The part of AgentTerm that keeps the sessions (agenttermd.exe) could not be started: " + ErrorWords(GetLastError());
    const OwnedHandle process(made.hProcess), thread(made.hThread);
    Log("started the host");
    const auto until = std::chrono::steady_clock::now() + kStartPatience;
    while (!IsRunning() && std::chrono::steady_clock::now() < until)
        if (WaitForSingleObject(process.Get(), 20) == WAIT_OBJECT_0) break;
    DWORD status = 0;
    if (WaitForSingleObject(process.Get(), 50) == WAIT_OBJECT_0 && GetExitCodeProcess(process.Get(), &status)) {
        // Another start of it was quicker.
        if (IsRunning()) {
            wasRunning_ = true;
            return {};
        }
        if (status == host_exit::kKeepsDying) {
            keepsDying_ = true;
            return KeepsDyingWords();
        }
        if (status == host_exit::kPortInUse) {
            const std::string name = ProgramOnPort(LocalPort());
            return (name.empty() ? std::string("Another program") : name) + " uses port " + std::to_string(LocalPort()) + ", which AgentTerm needs. Close that program, then try again.";
        }
        return "The part of AgentTerm that keeps the sessions stopped as it was started. Its log is " + FromPath(StateDirectory() / "host.log") + ".";
    }
    wasRunning_ = true;
    return {};
}

std::optional<std::string> HostKeeper::OtherCopy() {
    const auto marker = Marker();
    if (!marker) return std::nullopt;
    const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, marker->value("pid", DWORD(0))));
    wchar_t path[1024];
    DWORD size = DWORD(std::size(path));
    if (!process || !QueryFullProcessImageNameW(process.Get(), 0, path, &size)) return std::nullopt;
    const std::wstring_view running(path, size);
    // The number may have been given to another program since.
    if (!running.ends_with(L"\\agenttermd.exe")) return std::nullopt;
    std::error_code error;
    if (std::filesystem::equivalent(std::filesystem::path(running), ProgramDirectory() / "agenttermd.exe", error) || error) return std::nullopt;
    return FromPath(std::filesystem::path(running));
}

void HostKeeper::Stop() {
    wasRunning_ = false;
    const OwnedHandle stop(OpenEventW(EVENT_MODIFY_STATE, FALSE, StopEventName(LocalPort()).c_str()));
    if (stop) SetEvent(stop.Get());
}

}
