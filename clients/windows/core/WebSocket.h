#pragma once
#include <winsock2.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "Bytes.h"

namespace agentterm {

/// Starts Windows' sockets, once.
void StartSockets();

enum class Opcode : uint8_t { Continuation = 0, Text = 1, Binary = 2, Close = 8, Ping = 9, Pong = 10 };

/// The part of RFC 6455 with no socket in it.
namespace websocket {

struct Frame {
    bool isFinal = true;
    Opcode opcode = Opcode::Text;
    Bytes payload;
};

std::string AcceptKey(std::string_view key);
Bytes Encode(Opcode opcode, ByteView payload, bool isMasked);

enum class Parsed { Frame, NeedsMore, Invalid };
/// Takes one frame off the front of `buffer` from `start` on, which it moves past it.
Parsed Decode(ByteView buffer, size_t& start, size_t most, bool isMasked, Frame& frame);

}

/// One WebSocket connection, of either side. Its events come from threads of its own; the last is
/// always `closed`, once.
class Connection : public std::enable_shared_from_this<Connection> {
public:
    struct Events {
        /// A whole message. `Handled` is to be called with its size once it was dealt with.
        std::function<void(Opcode, Bytes)> message;
        /// Some of what was sent went out: so many bytes.
        std::function<void(size_t)> sent;
        /// Anything came from the other side, a pong too.
        std::function<void()> heard;
        /// Why, in words, or empty when the other side just went.
        std::function<void(std::string)> closed;
    };

    static constexpr size_t kLargestMessage = 4 * 1024 * 1024;

    /// A client that connected to a listener. `Start` begins with the handshake.
    static std::shared_ptr<Connection> Accepted(SOCKET socket);
    /// Connects and shakes hands on the calling thread. Null with `problem` filled when it cannot.
    static std::shared_ptr<Connection> Connect(const std::string& host, uint16_t port, std::chrono::milliseconds patience, std::string& problem);
    ~Connection();

    void Start(Events events);
    /// How many bytes go out for it, as `sent` will tell; 0 once closed.
    size_t Send(Opcode opcode, ByteView payload);
    void Handled(size_t bytes);
    /// At once: what was not sent yet is not.
    void Close();
    /// The most a message may have from now on.
    void LimitMessages(size_t bytes) { largest_ = bytes; }

private:
    Connection(SOCKET socket, bool isClient) : socket_(socket), isClient_(isClient) {}
    void Read();
    void Write();
    std::string ReadMessages();
    bool ShakeHands();
    bool Receive(Bytes& buffer);

    SOCKET socket_;
    const bool isClient_;
    std::atomic<size_t> largest_ = kLargestMessage;
    Events events_;
    Bytes received_;

    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Bytes> outgoing_;
    size_t unhandled_ = 0;
    bool isClosed_ = false;
    bool isStarted_ = false;
};

/// Takes connections on one address, from a thread of its own.
class Listener {
public:
    /// Port 0 takes any that is free. Null with `problem` filled when it cannot.
    static std::unique_ptr<Listener> Listen(const std::string& address, uint16_t port, std::function<void(SOCKET)> accepted, std::string& problem);
    ~Listener();
    uint16_t Port() const { return port_; }
    /// It ended by itself, as when its address went away.
    bool HasFailed() const { return hasFailed_; }

private:
    Listener() = default;
    std::atomic<SOCKET> socket_ = INVALID_SOCKET;
    uint16_t port_ = 0;
    std::atomic<bool> isStopping_ = false;
    std::atomic<bool> hasFailed_ = false;
    std::thread thread_;
};

/// Sends all of it on a socket that waits. False once the other side is gone.
bool SendAll(SOCKET socket, ByteView data);

/// What a Windows error is, in words.
std::string ErrorWords(unsigned long code);

}
