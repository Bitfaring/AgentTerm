#pragma once
#include <filesystem>
#include <optional>
#include <string>

namespace agentterm {

/// How the host that answers compares with this app: a host outlives the app, so after an update the
/// one that runs may be the one before.
enum class HostMatch { Same, HostOlder, HostNewer };

/// Two releases, "0.10.0" after "0.9.0" and a release after its betas ("0.10.0-beta.2"). The same
/// when either is not known: a build of a developer is "dev".
HostMatch MatchOfRelease(const std::string& host, const std::string& own);
/// The same of two versions of the protocol.
HostMatch MatchOfProtocol(int host, int own);

/// Which build of the host a program is, from what the linker wrote in it. Nothing when it cannot be read.
std::optional<std::string> RevisionOf(const std::filesystem::path& program);

/// What the user is told of it, and what to do.
struct HostMatchWords {
    std::string title, detail;
    /// The button that puts this app's host in its place; none for another computer's, which is
    /// restarted there.
    std::string action;
    bool isOtherCopy = false;
    /// `computer` is the name of another one; empty for this PC. `release` is the host's own when only
    /// the build is another, not the protocol.
    static HostMatchWords Of(HostMatch match, const std::string& computer, const std::optional<std::string>& release);
    /// The host is that of another copy of the app, at `path`.
    static HostMatchWords OfOtherCopy(const std::string& path);
};

}
