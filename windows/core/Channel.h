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
#else
inline constexpr bool kIsRelease = false;
inline constexpr std::string_view kAppName = "AgentTerm Dev";
inline constexpr uint16_t kDefaultPort = 7718;
inline constexpr std::string_view kLinkScheme = "agentterm-dev";
#endif

/// A link of either build is understood by both.
inline bool IsLinkScheme(std::string_view scheme) {
    return scheme == "agentterm" || scheme == "agentterm-dev";
}

/// "0.16.0", or "dev" for a build that was not told.
inline constexpr std::string_view kVersion = AGENTTERM_VERSION;

}
