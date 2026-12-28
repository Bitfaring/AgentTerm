#pragma once
#include <atomic>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "Bytes.h"
#include "Frame.h"
#include "Loop.h"
#include "Protocol.h"
#include "SecureChannel.h"
#include "WebSocket.h"

namespace agentterm {

class HostKeeper;

/// Does something on the window's thread.
using ToWindow = std::function<void(std::function<void()>)>;

/// The connection to one host, this PC's or another computer's: finds a way to it, makes the secret
/// channel, signs in, and comes back whenever it is lost. All it tells is told on the window's thread.
class HostLink {
public:
    struct Target {
        /// This PC's own host, which `keeper` starts.
        HostKeeper* keeper = nullptr;
        /// Tried in this order.
        std::vector<Route> routes;
        uint16_t port = 0;
        /// This device's own at that host. Empty while it is still to be paired.
        std::string token;
        /// Traded for a token, once.
        std::string code;
        /// What this PC is called there.
        std::string name;
    };
    enum class State {
        Connecting,
        Connected,
        /// Tried again by itself, a little later.
        Away,
        /// Not tried again: the host does not know this device, or the code.
        Refused,
    };
    struct Events {
        std::function<void(State, std::string reason)> changed;
        std::function<void(const Message&)> message;
        std::function<void(SessionId, const Bytes&)> output;
    };

    HostLink(Target target, ToWindow toWindow, Events events);
    ~HostLink();

    void Send(Message message);
    void SendInput(SessionId session, Bytes data);
    /// Now, rather than when its turn comes.
    void TryNow();
    /// The ways the host said it can be reached by from now on.
    void SetRoutes(std::vector<Route> routes);
    /// Nothing more is told from now on. What is left ends on another thread, as a way may be being
    /// tried that does not answer.
    static void Leave(std::unique_ptr<HostLink> link);

private:
    void Dial();
    void Received(Opcode opcode, const Bytes& data, uint64_t dial);
    void Take(ByteView data, bool isText);
    void SignIn();
    void Lost(std::string reason, bool isRefused);
    void Transmit(ByteView data, bool isText);
    void Watch(uint64_t dial);
    void Tell(State state, std::string reason = {});
    void Pass(std::function<void()> work, size_t size);

    Target target_;
    const ToWindow toWindow_;
    const Events events_;
    /// Whether the window still listens. Looked at on its thread only.
    const std::shared_ptr<bool> isHeard_ = std::make_shared<bool>(true);
    std::atomic<bool> isLeaving_ = false;

    // On the loop only.
    std::shared_ptr<Connection> connection_;
    /// Which connection an event is of: one of an earlier one no longer counts.
    uint64_t dial_ = 0;
    std::optional<NoiseHandshake> greeting_;
    std::optional<SecureSender> sender_;
    std::optional<SecureReceiver> receiver_;
    message_parts::Joiner joiner_;
    uint32_t nextMessage_ = 1;
    bool isIn_ = false;
    /// Why the host is about to close, as it said.
    std::string said_;
    std::chrono::milliseconds wait_{0};
    Loop::Clock::time_point heardAt_;
    std::string connectedHost_;

    Loop loop_{"link"};
};

}
