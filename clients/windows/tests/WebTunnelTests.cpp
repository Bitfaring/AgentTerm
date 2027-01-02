#include <winsock2.h>
#include <ws2tcpip.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <set>
#include <thread>

#include "ProcessTree.h"
#include "Test.h"
#include "WebSocket.h"
#include "WebTunnel.h"

// The web servers of the computer: the cases of
// clients/Tests/AgentTermHostTests/Files/WebTunnelTests.swift, with real servers on both addresses.

using namespace agentterm;

namespace {

/// A server on this computer, which does with each connection what it is told, on a thread of its own.
class WebServer {
public:
    explicit WebServer(std::function<void(SOCKET)> serve, int family = AF_INET) {
        StartSockets();
        listening_ = ::socket(family, SOCK_STREAM, IPPROTO_TCP);
        sockaddr_in four{};
        sockaddr_in6 six{};
        four.sin_family = AF_INET, four.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        six.sin6_family = AF_INET6, six.sin6_addr.s6_addr[15] = 1;
        sockaddr* const at = family == AF_INET ? reinterpret_cast<sockaddr*>(&four) : reinterpret_cast<sockaddr*>(&six);
        socklen_t length = family == AF_INET ? sizeof four : sizeof six;
        CHECK(bind(listening_, at, length) == 0 && listen(listening_, 128) == 0 && getsockname(listening_, at, &length) == 0);
        port_ = ntohs(family == AF_INET ? four.sin_port : six.sin6_port);
        accepting_ = std::thread([this, serve = std::move(serve)] {
            while (!isStopping_) {
                fd_set waiting;
                FD_ZERO(&waiting);
                FD_SET(listening_, &waiting);
                timeval patience{0, 20'000};
                if (select(int(listening_) + 1, &waiting, nullptr, nullptr, &patience) <= 0) continue;
                const SOCKET one = accept(listening_, nullptr, nullptr);
                if (one == INVALID_SOCKET) continue;
                open_.push_back(one);
                serving_.emplace_back([serve, one] {
                    serve(one);
                    shutdown(one, SD_BOTH);
                });
            }
        });
    }
    ~WebServer() {
        isStopping_ = true;
        accepting_.join();
        closesocket(listening_);
        // Also those a test that fails has left open.
        for (const SOCKET one : open_) shutdown(one, SD_BOTH);
        for (std::thread& one : serving_) one.join();
        for (const SOCKET one : open_) closesocket(one);
    }
    uint16_t Port() const { return port_; }

private:
    SOCKET listening_ = INVALID_SOCKET;
    uint16_t port_ = 0;
    std::atomic<bool> isStopping_ = false;
    std::thread accepting_;
    std::vector<std::thread> serving_;
    std::vector<SOCKET> open_;
};

/// Until the other side is done, or `end` came: all it sent.
Bytes ReadUntil(SOCKET socket, std::string_view end) {
    Bytes all;
    char piece[16 * 1024];
    while (!AsText(all).ends_with(end)) {
        const int count = recv(socket, piece, sizeof piece, 0);
        if (count <= 0) break;
        Append(all, AsBytes(std::string_view(piece, size_t(count))));
    }
    return all;
}

std::function<void(SOCKET)> Answering(Bytes body) {
    return [body = std::move(body)](SOCKET socket) {
        ReadUntil(socket, "\n\n");
        SendAll(socket, body);
    };
}

Bytes Large() {
    Bytes data(3'000'000);
    for (size_t at = 0; at < data.size(); ++at) data[at] = uint8_t(at * 7 + (at >> 9));
    return data;
}

/// A device and the host's loop, and what came to it of each connection.
struct Device {
    std::mutex mutex;
    std::condition_variable changed;
    std::map<uint32_t, Bytes> received;
    std::map<uint32_t, size_t> took;
    std::set<uint32_t> closed;
    size_t largest = 0;
    std::atomic<size_t> unsent = 0;
    /// Whether it says what it took.
    std::atomic<bool> isTaking = true;
    /// The port that is the host's own.
    uint16_t own = 7;
    Loop loop{"test"};
    std::shared_ptr<WebTunnels> tunnels;

    Device() {
        tunnels = std::make_shared<WebTunnels>(loop.Box(),
            WebTunnels::Way{
                .say =
                    [this](const Message& message) {
                        const uint32_t id = message.body["id"];
                        std::lock_guard lock(mutex);
                        if (message.name == "tunnelClosed") closed.insert(id);
                        else took[id] += message.body["bytes"].get<size_t>();
                        changed.notify_all();
                    },
                .send =
                    [this](const DataFrame& frame) {
                        if (isTaking) loop.Post([this, id = frame.session, count = frame.payload.size()] { tunnels->Took(id, double(count)); });
                        std::lock_guard lock(mutex);
                        CHECK(frame.kind == DataFrame::Kind::Tunnel && !closed.contains(frame.session));
                        largest = std::max(largest, frame.payload.size());
                        Append(received[frame.session], frame.payload);
                        changed.notify_all();
                    },
                .unsent = [this] { return unsent.load(); },
            });
    }
    ~Device() {
        Do([](WebTunnels& all) { all.CloseAll(); });
        loop.Stop();
    }
    void Do(std::function<void(WebTunnels&)> work) { loop.Sync([&] { work(*tunnels); }); }
    void Open(uint32_t id, int port, std::string_view text = {}) {
        Do([&](WebTunnels& all) {
            all.Open(id, port, own);
            if (!text.empty()) all.Received(id, ToBytes(text));
        });
    }
    bool Until(const std::function<bool()>& is, std::chrono::milliseconds patience = std::chrono::seconds(10)) {
        std::unique_lock lock(mutex);
        return changed.wait_for(lock, patience, is);
    }
    size_t Count(uint32_t id) {
        std::lock_guard lock(mutex);
        return received[id].size();
    }
};

constexpr auto kAWhile = std::chrono::milliseconds(300);

}

// WEB-1
TEST(APageComesWhole) {
    const Bytes large = Large();
    WebServer server(Answering(large));
    Device device;
    for (const uint32_t id : {1u, 2u, 3u}) device.Open(id, server.Port(), "GET / HTTP/1.1\n\n");
    CHECK(device.Until([&] { return device.closed.size() == 3; }));
    for (const uint32_t id : {1u, 2u, 3u}) CHECK(device.received[id] == large);
    CHECK_EQUAL(device.largest, web_tunnel::kPiece);

    // An upload, of which no more is on its way than the window.
    Bytes uploaded;
    WebServer taking([&](SOCKET socket) {
        uploaded = ReadUntil(socket, "END");
        SendAll(socket, AsBytes("ok"));
    });
    Bytes body = large;
    Append(body, AsBytes("END"));
    device.Open(9, taking.Port());
    for (size_t sent = 0; sent < body.size();) {
        size_t room = 0;
        if (!device.Until([&] { return (room = web_tunnel::kWindow - (sent - device.took[9])) > 0; })) break;
        const size_t count = std::min({web_tunnel::kPiece, body.size() - sent, room});
        device.Do([&](WebTunnels& all) { all.Received(9, Bytes(body.begin() + ptrdiff_t(sent), body.begin() + ptrdiff_t(sent + count))); });
        sent += count;
    }
    CHECK(device.Until([&] { return device.closed.contains(9); }));
    CHECK(uploaded == body && AsText(device.received[9]) == "ok");
}

// WEB-2
TEST(WhatIsNotTakenIsNotSentOn) {
    WebServer server(Answering(Bytes(2'000'000)));
    Device device;
    device.isTaking = false;
    device.Open(7, server.Port(), "\n\n");
    CHECK(device.Until([&] { return device.received[7].size() == web_tunnel::kWindow; }));
    std::this_thread::sleep_for(kAWhile);
    CHECK_EQUAL(device.Count(7), web_tunnel::kWindow);
    device.Do([](WebTunnels& all) { all.Took(7, 100'000); });
    CHECK(device.Until([&] { return device.received[7].size() == web_tunnel::kWindow + 100'000; }));

    // While much else waits to go to the device nothing is read, and then it goes on.
    device.unsent = web_tunnel::kWindow;
    device.Do([](WebTunnels& all) { all.Took(7, 50'000); });
    std::this_thread::sleep_for(kAWhile);
    const size_t held = device.Count(7);
    // The piece that was asked for before may still come.
    CHECK(held <= web_tunnel::kWindow + 100'000 + web_tunnel::kPiece);
    device.unsent = 0;
    device.Do([](WebTunnels& all) { all.ReadOn(); });
    CHECK(device.Until([&] { return device.received[7].size() == web_tunnel::kWindow + 150'000; }));

    // Closed by the device, it goes on no more, whatever is said of it.
    device.Do([](WebTunnels& all) { all.Close(7), all.Took(7, 100'000), all.Received(7, Bytes(1)); });
    std::this_thread::sleep_for(kAWhile);
    CHECK_EQUAL(device.Count(7), web_tunnel::kWindow + 150'000);
    CHECK(device.closed.empty());
}

// WEB-3
TEST(AServerOnTheOtherLoopbackIsReached) {
    WebServer server(Answering(ToBytes("vite")), AF_INET6);
    const auto start = std::chrono::steady_clock::now();
    CHECK(AnswersOn(server.Port()));
    // Windows would ask the first address for two seconds.
    CHECK(std::chrono::steady_clock::now() - start < std::chrono::milliseconds(1500));
    Device device;
    device.Open(1, server.Port(), "\n\n");
    CHECK(device.Until([&] { return device.closed.contains(1); }));
    CHECK_EQUAL(AsText(device.received[1]), "vite");
}

// WEB-4
TEST(WhatIsNotReachedIsRefused) {
    uint16_t nobodys = 0;
    { nobodys = WebServer([](SOCKET) {}).Port(); }
    CHECK(!AnswersOn(nobodys));
    CHECK(RefusalOf(7717, 7717) == web_words::kNotAllowed && !RefusalOf(3000, 7717));
    for (const double port : {0.0, -1.0, 65'536.0, 1e300}) CHECK(RefusalOf(port, 7717).value_or("").find("Nothing answers on port") == 0);

    std::atomic<int> open = 0;
    WebServer server([&](SOCKET socket) {
        ++open;
        ReadUntil(socket, "never");
        --open;
    });
    Device device;
    // What answers there is the host itself.
    device.own = server.Port();
    const std::pair<uint32_t, int> refused[] = {{1, server.Port()}, {2, nobodys}, {3, 0}, {4, 99'999}};
    for (const auto& [id, port] : refused) device.Open(id, port);
    CHECK(device.Until([&] { return device.closed == std::set<uint32_t>{1, 2, 3, 4}; }));
    device.own = 7;
    for (uint32_t id = 100; id < 100 + web_tunnel::kMostOpen + 2; ++id) device.Open(id, server.Port());
    CHECK(device.Until([&] { return device.closed.size() == 6 && device.closed.contains(165); }));
    const auto reaches = [&](int count) {
        for (int look = 0; look < 500 && open != count; ++look) std::this_thread::sleep_for(std::chrono::milliseconds(10));
        return open == count;
    };
    CHECK(reaches(int(web_tunnel::kMostOpen)));

    // One closed by the device leaves its number and its place to another, whose end it is not.
    device.Do([](WebTunnels& all) { all.Close(100); });
    device.Open(100, server.Port());
    CHECK(reaches(int(web_tunnel::kMostOpen)));
    std::this_thread::sleep_for(kAWhile);
    CHECK(!device.closed.contains(100));
    // None outlives the device's own connection.
    device.Do([](WebTunnels& all) { all.CloseAll(); });
    CHECK(reaches(0));
}

// WEB-5
TEST(OnlyThePortsOfTheProgramsAreFound) {
    WebServer four([](SOCKET) {}), six([](SOCKET) {}, AF_INET6);
    const std::set<int> own = ListeningPorts(WithDescendants(AllPrograms(), {GetCurrentProcessId()}));
    CHECK(own.contains(four.Port()) && own.contains(six.Port()));
    CHECK(ListeningPorts({}).empty());
    // Windows' own, which listens on ports of every PC.
    CHECK(!ListeningPorts({4}).contains(four.Port()));
}
