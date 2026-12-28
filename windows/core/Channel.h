#pragma once
#include <cstdint>
#include <string>
#include <string_view>

namespace agentterm::channel {

// A released build and one made on a developer's machine never share anything: each has its own
// name, data folder, port and pairing link.
#ifdef AGENTTERM_RELEASE
inline constexpr bool kIsRelease = true;
inline constexpr std::string_view kAppName = "AgentTerm";
inline constexpr uint16_t kDefaultPort = 7717;
inline constexpr std::string_view kLinkScheme = "agentterm";
inline constexpr std::string_view kSetupName = "agentterm", kOtherSetupName = "agentterm-dev";
inline constexpr const char* kEventsVariable = "AGENTTERM_EVENTS";
inline constexpr const char* kUsageVariable = "AGENTTERM_USAGE";
#else
inline constexpr bool kIsRelease = false;
inline constexpr std::string_view kAppName = "AgentTerm Dev";
inline constexpr uint16_t kDefaultPort = 7718;
inline constexpr std::string_view kLinkScheme = "agentterm-dev";
inline constexpr std::string_view kSetupName = "agentterm-dev", kOtherSetupName = "agentterm";
inline constexpr const char* kEventsVariable = "AGENTTERM_DEV_EVENTS";
inline constexpr const char* kUsageVariable = "AGENTTERM_DEV_USAGE";
#endif

// `kSetupName` is whose the hooks in an agent's configuration are. The two variables name, to what
// runs in a session, the files its agent's hooks and Claude Code's status line write in: each
// build's own, so that the other build's hooks leave this build's sessions alone.

/// A link of either build is understood by both.
inline bool IsLinkScheme(std::string_view scheme) {
    return scheme == "agentterm" || scheme == "agentterm-dev";
}

/// "0.16.0", or "dev" for a build that was not told.
inline constexpr std::string_view kVersion = AGENTTERM_VERSION;

}
