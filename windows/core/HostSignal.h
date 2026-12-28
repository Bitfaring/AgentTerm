#pragma once
#include <string>

#include "Programs.h"
#include "Text.h"

namespace agentterm {

/// The event a host on this port waits for: set by the app when the host is to stop, as before
/// another release of it is started.
inline std::wstring StopEventName(uint16_t port) {
    return L"Local\\AgentTermHostStop-" + std::to_wstring(port);
}

inline bool IsHostRunning(uint16_t port) { return bool(OwnedHandle(OpenEventW(SYNCHRONIZE, FALSE, StopEventName(port).c_str()))); }

/// How `agenttermd.exe` ends.
namespace host_exit {
inline constexpr int kStopped = 0, kFailed = 1;
/// Another program has its port.
inline constexpr int kPortInUse = 2;
/// The hosts before it died one after another, so it did not run.
inline constexpr int kKeepsDying = 3;
/// So many deaths within so many seconds are too many.
inline constexpr int kDeathsThatBreak = 3;
inline constexpr double kDeathWindow = 60;
}

}
