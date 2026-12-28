#pragma once
#include <optional>
#include <string>
#include <vector>

#include "Protocol.h"

namespace agentterm {

/// What a device needs to reach a host and pair with it, as a link shown in a QR code. The code
/// works once, for a few minutes, and is traded for a token of the device's own.
struct PairingInfo {
    /// The shortest way first.
    std::vector<Route> routes;
    uint16_t port = 0;
    std::string code;
    std::string name;

    std::string Link() const;
    /// Nothing when it is no pairing link this release can read.
    static std::optional<PairingInfo> Of(std::string_view link);
};

}
