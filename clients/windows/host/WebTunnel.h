#pragma once
#include <winsock2.h>

#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>

#include "Bytes.h"
#include "ComputerFiles.h"
#include "Frame.h"
#include "Loop.h"
#include "Protocol.h"

// The web servers of this PC, looked at from a device: each connection the device's browser makes is
// one the host makes here, its bytes carried over the connection the device has already. As
// clients/Sources/AgentTermHost/Server/HostServer+Web.swift.

namespace agentterm {

/// Why a page is not opened on a port, in words. The host's own is not for a page: from here, it
/// would be this PC itself that connects.
std::optional<std::string> RefusalOf(double port, uint16_t own);

/// Whether a server answers on a port of this PC. Waits for it.
bool AnswersOn(uint16_t port);

/// One connection to a server on this PC.
class WebTunnel : public std::enable_shared_from_this<WebTunnel> {
public:
    /// From threads of its own, `closed` last: the server closed it, or there is none.
    struct Events {
        std::function<void()> connected;
        std::function<void(Bytes)> received;
        /// The server took so many more bytes.
        std::function<void(size_t)> took;
        std::function<void()> closed;
    };

    explicit WebTunnel(uint16_t port) : port_(port) {}
    ~WebTunnel();
    void Start(Events events);

    /// Bytes of the device's for the server, which may come before there is a connection.
    void Send(Bytes data);
    /// The device took so many more bytes.
    void Took(size_t bytes);
    /// One more piece may be read from the server, once the device took enough of those before.
    void ReadOn();
    void Close();

private:
    void Run();
    void Read();
    void Write();

    const uint16_t port_;
    Events events_;

    std::mutex mutex_;
    std::condition_variable wake_;
    SOCKET socket_ = INVALID_SOCKET;
    std::deque<Bytes> outgoing_;
    /// Sent to the device and not said to be taken yet.
    size_t untaken_ = 0;
    bool mayRead_ = false;
    bool isClosed_ = false;
};

/// The connections of one client, by its own numbers. Used on the host's loop.
class WebTunnels : public std::enable_shared_from_this<WebTunnels> {
public:
    struct Way {
        std::function<void(const Message&)> say;
        std::function<void(const DataFrame&)> send;
        /// How much waits to go to the client, of everything.
        std::function<size_t()> unsent;
    };

    WebTunnels(Loop::Mailbox loop, Way way) : loop_(std::move(loop)), way_(std::move(way)) {}

    /// `own` is the host's port.
    void Open(uint32_t id, double port, uint16_t own);
    void Received(uint32_t id, const Bytes& data);
    void Took(uint32_t id, double bytes);
    void Close(uint32_t id);
    void CloseAll();
    /// Less waits to go to the client now.
    void ReadOn();

private:
    /// Does `work` on the loop, if the connection is still the client's by then.
    void Tell(uint32_t id, const std::weak_ptr<WebTunnel>& tunnel, std::function<void(WebTunnels&)> work);
    void ReadOn(WebTunnel& tunnel);

    const Loop::Mailbox loop_;
    const Way way_;
    std::map<uint32_t, std::shared_ptr<WebTunnel>> open_;
};

}
