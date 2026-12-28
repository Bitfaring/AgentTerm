#include "HostMatch.h"

#include <windows.h>

#include <fstream>

#include "Text.h"

namespace agentterm {

HostMatch MatchOfProtocol(int host, int own) { return host < own ? HostMatch::HostOlder : host > own ? HostMatch::HostNewer : HostMatch::Same; }

HostMatch MatchOfRelease(const std::string& host, const std::string& own) {
    if (host.empty() || host == "dev" || own == "dev" || host == own) return HostMatch::Same;
    const auto parts = [](const std::string& version) {
        const size_t dash = version.find('-');
        return std::pair(ToWide(version.substr(0, dash)), dash == std::string::npos ? std::wstring() : ToWide(version.substr(dash + 1)));
    };
    const auto compare = [](const std::wstring& a, const std::wstring& b) {
        return CompareStringEx(LOCALE_NAME_INVARIANT, SORT_DIGITSASNUMBERS, a.c_str(), int(a.size()), b.c_str(), int(b.size()), nullptr, nullptr, 0) - CSTR_EQUAL;
    };
    const auto [hostMain, hostSuffix] = parts(host);
    const auto [ownMain, ownSuffix] = parts(own);
    int order = compare(hostMain, ownMain);
    if (order == 0 && hostSuffix.empty() != ownSuffix.empty()) order = hostSuffix.empty() ? 1 : -1;
    else if (order == 0) order = compare(hostSuffix, ownSuffix);
    return MatchOfProtocol(order, 0);
}

std::optional<std::string> RevisionOf(const std::filesystem::path& program) {
    std::ifstream file(program, std::ios::binary);
    IMAGE_DOS_HEADER first{};
    IMAGE_NT_HEADERS64 header{};
    if (!file.read(reinterpret_cast<char*>(&first), sizeof first) || first.e_magic != IMAGE_DOS_SIGNATURE) return std::nullopt;
    if (!file.seekg(first.e_lfanew) || !file.read(reinterpret_cast<char*>(&header), sizeof header) || header.Signature != IMAGE_NT_SIGNATURE) return std::nullopt;
    char text[40];
    snprintf(text, sizeof text, "%08lx-%08lx", header.FileHeader.TimeDateStamp, header.OptionalHeader.SizeOfImage);
    return text;
}

HostMatchWords HostMatchWords::Of(HostMatch match, const std::string& computer, const std::optional<std::string>& release) {
    constexpr const char* kRestart = "Restart Host…";
    const bool isOlder = match == HostMatch::HostOlder;
    if (!computer.empty())
        return isOlder
            ? HostMatchWords{"AgentTerm on " + computer + " is from an older release", "Update AgentTerm on " + computer + ". If it was just updated, restart its host there. Until then some things will not work.", {}}
            : HostMatchWords{"This app is older than AgentTerm on " + computer, "Update this app to the release that goes with " + computer + "'s. Until then some things will not work.", {}};
    const std::string wait = isOlder ? "It kept running when the app was updated. Some things will not work until it is restarted."
                                     : "Update this app, or restart the host to use this app's own. Some things will not work until then.";
    if (!release) return {isOlder ? "The host that is running is from an older version of AgentTerm." : "The host that is running is from a newer version of AgentTerm.", wait, kRestart};
    if (match == HostMatch::Same) return {"The host that is running was built from other sources than this app's.", "Restart it to use the host this app comes with.", kRestart};
    return {"The host that is running is from AgentTerm " + *release + (isOlder ? ", older" : ", newer") + " than this app.", isOlder ? "It kept running when the app was updated. Restart it to use this version's host." : wait, kRestart};
}

HostMatchWords HostMatchWords::OfOtherCopy(const std::string& path) {
    return {"These sessions are held by the host of another copy of AgentTerm.", path + ". It may be another version, and things may not work as they should.", "Use This App's Host…", true};
}

}
