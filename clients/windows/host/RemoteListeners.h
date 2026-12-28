#pragma once
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <optional>

#include "Addresses.h"
#include "Loop.h"
#include "Protocol.h"
#include "WebSocket.h"

namespace agentterm {

/// The ways a device reaches this PC: which the user turned on, and a listener on each of their
/// addresses, as the interfaces come and go. Used on the host's loop. As
/// clients/Sources/AgentTermHost/Devices/RemoteListeners.swift.
class RemoteListeners {
public:
    struct Events {
        std::function<void(SOCKET, RemoteWay)> accept;
        /// Who came that way goes too.
        std::function<void(RemoteWay)> turnedOff;
        /// How each way is doing, and where the host is listening of them.
        std::function<void(const std::vector<RemoteWayState>&, const std::vector<Route>&)> told;
        std::function<void(const PartFailure&)> failed;
        std::function<void(const std::string&)> recovered;
    };

    RemoteListeners(Loop& loop, std::filesystem::path file, Events events);

    /// Which ways the user chose: where the file went when it could not be read.
    std::optional<std::filesystem::path> Load();
    /// Listens from now on on the port the loopback listener got, looking again every so often.
    void Start(uint16_t port);
    void Stop();
    void Set(RemoteWay way, bool isOn);
    /// Looks at each way off the loop, listens where it should, and says so.
    void Tell();

private:
    struct Listening {
        std::unique_ptr<Listener> listener;
        RemoteWay way;
    };
    struct Look {
        Addresses addresses;
        bool isAllowed = false;
    };

    static Look LookNow();
    bool IsOn(RemoteWay way) const;
    void Sync(const Look& look);
    void StopListening(const std::string& address);
    void Recover(const std::string& address);

    Loop& loop_;
    std::filesystem::path file_;
    Events events_;
    uint16_t port_ = 0;
    std::map<RemoteWay, bool> choices_;
    std::map<std::string, Listening> listeners_;
    /// The failures told of listeners, by address, until they listen.
    std::map<std::string, std::string> failures_;
    std::optional<Addresses> last_;
    bool wasAllowed_ = false;
    bool isStopped_ = false;
    /// Tailscale's command takes a moment. Last, so that it is over before the rest goes.
    Loop looking_{"ways"};
};

}
