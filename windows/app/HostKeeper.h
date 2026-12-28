#pragma once
#include <atomic>
#include <optional>
#include <string>

namespace agentterm {

/// Keeps this PC's host running: `agenttermd.exe`, which sits beside this program and outlives it
/// with its sessions. Used from the thread of the connection to it.
class HostKeeper {
public:
    /// Starts the host unless it runs. Empty once it answers, or why it does not. One that stopped
    /// by itself again and again is not started any more until `Forgive`.
    std::string EnsureRunning();
    /// The user asks for it again.
    void Forgive() { keepsDying_ = false; }
    bool KeepsDying() const { return keepsDying_; }

    /// The program of the host that runs, when it is another copy of the app's.
    static std::optional<std::string> OtherCopy();
    /// Asks it to stop, as before another release of it is started. Its sessions end.
    void Stop();

private:
    std::atomic<bool> keepsDying_ = false;
};

}
