#pragma once
#include <windows.h>

#include <filesystem>
#include <optional>
#include <string>
#include <vector>

#include "HostSignal.h"
#include "Protocol.h"

namespace agentterm {

/// What a running host leaves in its state folder, `host-<port>.json`, so that the host after it
/// can tell a death from a stop: a stop that was asked for removes it, and a host that was killed or
/// crashed cannot. The file's time is when the host was last known to be alive. As
/// clients/Sources/AgentTermHost/Server/HostMarker.swift.
struct HostMarker {
    DWORD pid = GetCurrentProcessId();
    double startedAt = Now();
    std::vector<EndedSession> sessions;
    /// When the hosts before this one died, those within the last minute.
    std::vector<double> deaths;
    std::optional<std::string> stopReason;

    static constexpr size_t kDeathsThatBreak = host_exit::kDeathsThatBreak;
    static constexpr double kDeathWindow = host_exit::kDeathWindow;

    static std::filesystem::path File(uint16_t port);
    /// With when its host was last known to be alive.
    static std::optional<std::pair<HostMarker, double>> Read(const std::filesystem::path& file);
    void Write(const std::filesystem::path& file) const;
    static void Touch(const std::filesystem::path& file);
    /// The process that left it still runs as a host.
    bool IsRunning() const;
};

/// The reports nobody has seen yet, in `failures.json`, so that a host started again still has them.
namespace failure_log {
inline constexpr size_t kLimit = 20;
std::vector<PartFailure> Read();
void Write(const std::vector<PartFailure>& failures);
}

}
