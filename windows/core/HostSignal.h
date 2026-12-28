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

}
