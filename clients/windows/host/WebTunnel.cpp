#include "WebTunnel.h"

#include <mstcpip.h>
#include <ws2tcpip.h>

#include <algorithm>
#include <thread>

#include "WebSocket.h"

namespace agentterm {

namespace {

constexpr long kConnectSeconds = 5;

SOCKET Connected(const sockaddr* address, int length) {
    const SOCKET one = ::socket(address->sa_family, SOCK_STREAM, IPPROTO_TCP);
    if (one == INVALID_SOCKET) return one;
    const DWORD on = 1;
    setsockopt(one, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof on);
    // Windows asks a port that refused again, for two seconds: a server on the other loopback address
    // would be as late with each connection. A Windows too old for this still does.
    TCP_INITIAL_RTO_PARAMETERS once{TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS, TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS};
    DWORD unused = 0;
    WSAIoctl(one, SIO_TCP_INITIAL_RTO, &once, sizeof once, nullptr, 0, &unused, nullptr, nullptr);

    u_long nonBlocking = 1;
    ioctlsocket(one, FIONBIO, &nonBlocking);
    int error = connect(one, address, length) == 0 ? 0 : WSAGetLastError();
    if (error == WSAEWOULDBLOCK) {
        // Not WSAPoll, which says nothing of a refusal before Windows 10 2004.
        fd_set done, failed;
        FD_ZERO(&done);
        FD_ZERO(&failed);
        FD_SET(one, &done);
        FD_SET(one, &failed);
        timeval patience{kConnectSeconds, 0};
        error = WSAETIMEDOUT;
        int size = sizeof error;
        if (select(int(one) + 1, nullptr, &done, &failed, &patience) > 0) getsockopt(one, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&error), &size);
    }
    nonBlocking = 0;
    if (error == 0 && ioctlsocket(one, FIONBIO, &nonBlocking) == 0) return one;
    closesocket(one);
    return INVALID_SOCKET;
}

/// A server may listen on one of the two only: Vite on ::1, as "localhost" is that first. Never
/// another machine's.
SOCKET ConnectedTo(uint16_t port) {
    StartSockets();
    sockaddr_in four{};
    four.sin_family = AF_INET;
    four.sin_port = htons(port);
    four.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    const SOCKET first = Connected(reinterpret_cast<const sockaddr*>(&four), sizeof four);
    if (first != INVALID_SOCKET) return first;
    sockaddr_in6 six{};
    six.sin6_family = AF_INET6;
    six.sin6_port = htons(port);
    six.sin6_addr.s6_addr[15] = 1;
    return Connected(reinterpret_cast<const sockaddr*>(&six), sizeof six);
}

}

std::optional<std::string> RefusalOf(double port, uint16_t own) {
    if (!(port >= 1 && port <= 65'535)) return web_words::NothingListens(int64_t(std::clamp(port, -1e15, 1e15)), "this computer");
    return uint16_t(port) == own ? std::optional<std::string>(web_words::kNotAllowed) : std::nullopt;
}

bool AnswersOn(uint16_t port) {
    const SOCKET one = ConnectedTo(port);
    if (one == INVALID_SOCKET) return false;
    closesocket(one);
    return true;
}

// ---- One connection

WebTunnel::~WebTunnel() {
    // Its threads hold it while they run, so there are none left.
    if (socket_ != INVALID_SOCKET) closesocket(socket_);
}

void WebTunnel::Start(Events events) {
    events_ = std::move(events);
    std::thread([self = shared_from_this()] { self->Run(); }).detach();
}

void WebTunnel::Run() {
    const SOCKET connected = ConnectedTo(port_);
    bool isOpen = connected != INVALID_SOCKET;
    {
        std::lock_guard lock(mutex_);
        socket_ = connected;
        // Meanwhile.
        if (isClosed_) isOpen = false;
    }
    if (isOpen) {
        events_.connected();
        std::thread writer([this] { Write(); });
        Read();
        Close();
        writer.join();
    }
    events_.closed();
    events_ = {};
}

void WebTunnel::Read() {
    Bytes piece(web_tunnel::kPiece);
    while (true) {
        size_t room = 0;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return isClosed_ || (mayRead_ && untaken_ < web_tunnel::kWindow); });
            if (isClosed_) return;
            mayRead_ = false;
            room = std::min(web_tunnel::kPiece, web_tunnel::kWindow - untaken_);
        }
        const int count = recv(socket_, reinterpret_cast<char*>(piece.data()), int(room), 0);
        if (count <= 0) return;
        {
            std::lock_guard lock(mutex_);
            if (isClosed_) return;
            untaken_ += size_t(count);
        }
        events_.received(Bytes(piece.begin(), piece.begin() + count));
    }
}

void WebTunnel::Write() {
    /// Taken by the server and not told yet.
    size_t untold = 0;
    while (true) {
        Bytes next;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return isClosed_ || !outgoing_.empty(); });
            if (isClosed_) return;
            next = std::move(outgoing_.front());
            outgoing_.pop_front();
        }
        if (!SendAll(socket_, next)) return Close();
        untold += next.size();
        if (untold < web_tunnel::kTellAfter) continue;
        events_.took(untold);
        untold = 0;
    }
}

void WebTunnel::Send(Bytes data) {
    {
        std::lock_guard lock(mutex_);
        if (isClosed_) return;
        outgoing_.push_back(std::move(data));
    }
    wake_.notify_all();
}

void WebTunnel::Took(size_t bytes) {
    {
        std::lock_guard lock(mutex_);
        untaken_ -= std::min(untaken_, bytes);
    }
    wake_.notify_all();
}

void WebTunnel::ReadOn() {
    {
        std::lock_guard lock(mutex_);
        if (mayRead_) return;
        mayRead_ = true;
    }
    wake_.notify_all();
}

void WebTunnel::Close() {
    {
        std::lock_guard lock(mutex_);
        if (isClosed_) return;
        isClosed_ = true;
        outgoing_.clear();
        // The socket stays its own until its threads are done: its number must not be another's.
        if (socket_ != INVALID_SOCKET) shutdown(socket_, SD_BOTH);
    }
    wake_.notify_all();
}

// ---- Those of a client

void WebTunnels::Tell(uint32_t id, const std::weak_ptr<WebTunnel>& tunnel, std::function<void(WebTunnels&)> work) {
    loop_.Post([self = weak_from_this(), id, tunnel, work = std::move(work)] {
        const auto tunnels = self.lock();
        if (!tunnels) return;
        // The client may have closed it since, and opened another by the same number.
        const auto found = tunnels->open_.find(id);
        if (found != tunnels->open_.end() && found->second == tunnel.lock()) work(*tunnels);
    });
}

void WebTunnels::ReadOn(WebTunnel& tunnel) {
    // A terminal comes first on a slow network.
    if (way_.unsent() < web_tunnel::kWindow) tunnel.ReadOn();
}

void WebTunnels::ReadOn() {
    if (way_.unsent() >= web_tunnel::kWindow) return;
    for (const auto& [id, tunnel] : open_) tunnel->ReadOn();
}

void WebTunnels::Open(uint32_t id, double port, uint16_t own) {
    if (open_.contains(id) || RefusalOf(port, own) || open_.size() >= web_tunnel::kMostOpen) return way_.say({"tunnelClosed", {{"id", id}}});
    const auto tunnel = std::make_shared<WebTunnel>(uint16_t(port));
    open_[id] = tunnel;
    const auto self = shared_from_this();
    const std::weak_ptr<WebTunnel> weak = tunnel;
    const auto readOn = [id](WebTunnels& tunnels) { tunnels.ReadOn(*tunnels.open_.at(id)); };
    tunnel->Start({
        .connected = [self, id, weak, readOn] { self->Tell(id, weak, readOn); },
        .received =
            [self, id, weak, readOn](Bytes data) {
                self->Tell(id, weak, [id, readOn, data = std::move(data)](WebTunnels& tunnels) {
                    tunnels.way_.send({DataFrame::Kind::Tunnel, id, data});
                    readOn(tunnels);
                });
            },
        .took = [self, id, weak](size_t bytes) { self->Tell(id, weak, [id, bytes](WebTunnels& tunnels) { tunnels.way_.say({"tunnelTook", {{"id", id}, {"bytes", bytes}}}); }); },
        .closed =
            [self, id, weak] {
                self->Tell(id, weak, [id](WebTunnels& tunnels) {
                    tunnels.open_.erase(id);
                    tunnels.way_.say({"tunnelClosed", {{"id", id}}});
                });
            },
    });
}

void WebTunnels::Received(uint32_t id, const Bytes& data) {
    if (const auto found = open_.find(id); found != open_.end()) found->second->Send(data);
}

void WebTunnels::Took(uint32_t id, double bytes) {
    const auto found = open_.find(id);
    if (found == open_.end()) return;
    found->second->Took(size_t(std::clamp(bytes, 0.0, double(web_tunnel::kWindow))));
    ReadOn(*found->second);
}

void WebTunnels::Close(uint32_t id) {
    const auto node = open_.extract(id);
    if (!node.empty()) node.mapped()->Close();
}

void WebTunnels::CloseAll() {
    for (const auto& [id, tunnel] : open_) tunnel->Close();
    open_.clear();
}

}
