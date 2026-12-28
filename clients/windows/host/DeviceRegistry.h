#pragma once
#include <filesystem>
#include <functional>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "Protocol.h"
#include "SecureChannel.h"

namespace agentterm {

/// Who may talk to the host: this computer itself, by a token honored on the loopback interface
/// only, and devices that were paired. A pairing code works once and for a few minutes; of a
/// device's token only the hash is kept. As clients/Sources/AgentTermHost/Devices/DeviceRegistry.swift.
class DeviceRegistry {
public:
    struct Identity {
        /// Nothing for this computer's own app.
        std::optional<std::string> device;
        bool operator==(const Identity&) const = default;
    };
    struct Code {
        std::string value;
        double expiresAt = 0;
    };
    static constexpr double kCodeLifetime = 5 * 60;

    /// An empty `file` keeps the devices in memory only.
    DeviceRegistry(std::string localToken, std::filesystem::path file, std::function<double()> now = Now);

    /// Where the file of devices was put, when it could not be read.
    const std::optional<std::filesystem::path>& WasSetAside() const { return setAside_; }

    /// Makes a new code and forgets any earlier one.
    Code CreateCode();
    void CancelCode() { code_.reset(); }
    /// Trades a code for a new device and its token.
    std::optional<std::pair<DeviceInfo, std::string>> Redeem(std::string_view code, std::string_view name, std::optional<std::string> kind);

    /// The key a device's greeting names: the code on show, or a paired device's token.
    std::optional<ChannelKey> KeyOf(const std::array<uint8_t, ChannelKey::kIdLength>& id) const;
    std::optional<Identity> Authenticate(std::string_view token, bool isLocal, std::optional<std::string> kind);

    std::vector<DeviceInfo> Devices(const std::set<std::string>& connected) const;
    /// False when there is no such device.
    bool Revoke(const std::string& id);

private:
    struct Record {
        DeviceInfo info;
        std::string tokenHash;
    };
    void Save() const;

    std::string localToken_;
    std::filesystem::path file_;
    std::function<double()> now_;
    std::vector<Record> records_;
    std::optional<std::filesystem::path> setAside_;
    std::optional<Code> code_;
};

}
