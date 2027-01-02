#include "WebSocket.h"

#include <mstcpip.h>
#include <ws2tcpip.h>

#include <algorithm>
#include <chrono>

#include "Crypto.h"
#include "Text.h"

namespace agentterm {

namespace {

constexpr size_t kLongestHead = 16 * 1024;
/// What was received and not dealt with yet, past which no more is read.
constexpr size_t kMostUnhandled = 16 * 1024 * 1024;

/// The value of a header, or empty.
std::string Header(std::string_view head, std::string_view name) {
    for (const std::string& line : Split(head, '\n')) {
        const size_t colon = line.find(':');
        if (colon != std::string::npos && SameIgnoringCase(Trim(line.substr(0, colon)), name)) return Trim(line.substr(colon + 1));
    }
    return {};
}

void SetUp(SOCKET socket) {
    const DWORD on = 1;
    // A key typed is sent at once.
    setsockopt(socket, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof on);
    // A phone that went away without a word is noticed within a minute or so.
    tcp_keepalive alive{1, 30'000, 5'000};
    DWORD unused = 0;
    WSAIoctl(socket, SIO_KEEPALIVE_VALS, &alive, sizeof alive, nullptr, 0, &unused, nullptr, nullptr);
}

}

bool SendAll(SOCKET socket, ByteView data) {
    while (!data.empty()) {
        const int count = send(socket, reinterpret_cast<const char*>(data.data()), int(std::min<size_t>(data.size(), 1 << 20)), 0);
        if (count <= 0) return false;
        data = data.subspan(size_t(count));
    }
    return true;
}

void StartSockets() {
    static const int started = [] {
        WSADATA data;
        return WSAStartup(MAKEWORD(2, 2), &data);
    }();
    (void)started;
}

std::string ErrorWords(unsigned long code) {
    wchar_t* text = nullptr;
    // In English, as all the app says.
    DWORD length = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code,
        MAKELANGID(LANG_ENGLISH, SUBLANG_ENGLISH_US), reinterpret_cast<wchar_t*>(&text), 0, nullptr);
    if (length == 0)
        length = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0,
            reinterpret_cast<wchar_t*>(&text), 0, nullptr);
    std::string words = length ? Trim(ToUtf8({text, length})) : "error " + std::to_string(code);
    LocalFree(text);
    return words;
}

namespace websocket {

std::string AcceptKey(std::string_view key) {
    return ToBase64(Sha1(AsBytes(std::string(key) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
}

Bytes Encode(Opcode opcode, ByteView payload, bool isMasked) {
    Bytes out;
    out.reserve(payload.size() + 14);
    out.push_back(uint8_t(0x80 | uint8_t(opcode)));
    const uint8_t mask = isMasked ? 0x80 : 0;
    if (payload.size() < 126) {
        out.push_back(uint8_t(mask | payload.size()));
    } else if (payload.size() <= 0xFFFF) {
        out.push_back(mask | 126);
        for (int shift = 8; shift >= 0; shift -= 8) out.push_back(uint8_t(payload.size() >> shift));
    } else {
        out.push_back(mask | 127);
        for (int shift = 56; shift >= 0; shift -= 8) out.push_back(uint8_t(uint64_t(payload.size()) >> shift));
    }
    if (!isMasked) {
        Append(out, payload);
        return out;
    }
    const Bytes key = RandomBytes(4);
    Append(out, key);
    for (size_t i = 0; i < payload.size(); ++i) out.push_back(uint8_t(payload[i] ^ key[i % 4]));
    return out;
}

Parsed Decode(ByteView buffer, size_t& start, size_t most, bool isMasked, Frame& frame) {
    const ByteView data = buffer.subspan(start);
    if (data.size() < 2) return Parsed::NeedsMore;
    const uint8_t opcode = data[0] & 0x0F;
    const bool isControl = opcode >= 8;
    // No extension was agreed on, and each side masks as it has to.
    if ((data[0] & 0x70) != 0 || (opcode > 2 && opcode < 8) || opcode > 10 || ((data[1] & 0x80) != 0) != isMasked) return Parsed::Invalid;
    uint64_t length = data[1] & 0x7F;
    size_t at = 2;
    if (length >= 126) {
        const size_t count = length == 126 ? 2 : 8;
        if (isControl) return Parsed::Invalid;
        if (data.size() < at + count) return Parsed::NeedsMore;
        length = 0;
        for (size_t i = 0; i < count; ++i) length = length << 8 | data[at + i];
        at += count;
    }
    if (length > most || (isControl && (data[0] & 0x80) == 0)) return Parsed::Invalid;
    const size_t keyAt = at;
    if (isMasked) at += 4;
    if (data.size() < at + length) return Parsed::NeedsMore;
    frame.isFinal = (data[0] & 0x80) != 0;
    frame.opcode = Opcode(opcode);
    const ByteView payload = data.subspan(at, size_t(length));
    frame.payload.assign(payload.begin(), payload.end());
    if (isMasked)
        for (size_t i = 0; i < frame.payload.size(); ++i) frame.payload[i] ^= data[keyAt + i % 4];
    start += at + size_t(length);
    return Parsed::Frame;
}

}

std::shared_ptr<Connection> Connection::Accepted(SOCKET socket) {
    SetUp(socket);
    return std::shared_ptr<Connection>(new Connection(socket, false));
}

std::shared_ptr<Connection> Connection::Connect(const std::string& host, uint16_t port, std::chrono::milliseconds patience, std::string& problem) {
    StartSockets();
    const auto deadline = std::chrono::steady_clock::now() + patience;
    addrinfoW hints{};
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    addrinfoW* found = nullptr;
    if (const int error = GetAddrInfoW(ToWide(host).c_str(), std::to_wstring(port).c_str(), &hints, &found)) {
        problem = ErrorWords(DWORD(error));
        return nullptr;
    }
    // IPv4 first: the host listens on nothing else.
    std::vector<addrinfoW*> addresses;
    for (addrinfoW* one = found; one; one = one->ai_next) addresses.push_back(one);
    std::stable_sort(addresses.begin(), addresses.end(), [](auto* a, auto* b) { return (a->ai_family == AF_INET) > (b->ai_family == AF_INET); });
    SOCKET connected = INVALID_SOCKET;
    for (addrinfoW* address : addresses) {
        const SOCKET one = ::socket(address->ai_family, address->ai_socktype, address->ai_protocol);
        if (one == INVALID_SOCKET) continue;
        u_long nonBlocking = 1;
        ioctlsocket(one, FIONBIO, &nonBlocking);
        int error = 0;
        if (connect(one, address->ai_addr, int(address->ai_addrlen)) != 0) error = WSAGetLastError();
        if (error == WSAEWOULDBLOCK) {
            const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now());
            WSAPOLLFD poll{one, POLLWRNORM, 0};
            const int ready = left.count() > 0 ? WSAPoll(&poll, 1, int(left.count())) : 0;
            int length = sizeof error;
            error = WSAETIMEDOUT;
            if (ready > 0) getsockopt(one, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&error), &length);
        }
        if (error == 0) {
            nonBlocking = 0;
            ioctlsocket(one, FIONBIO, &nonBlocking);
            connected = one;
            break;
        }
        problem = ErrorWords(DWORD(error));
        closesocket(one);
    }
    FreeAddrInfoW(found);
    if (connected == INVALID_SOCKET) return nullptr;
    SetUp(connected);
    std::shared_ptr<Connection> connection(new Connection(connected, true));

    const std::string key = ToBase64(RandomBytes(16));
    const std::string request = "GET / HTTP/1.1\r\nHost: " + host + ":" + std::to_string(port) +
        "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n";
    const DWORD wait = DWORD(std::max<long long>(500, std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now()).count()));
    setsockopt(connected, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&wait), sizeof wait);
    size_t end = std::string::npos;
    if (SendAll(connected, AsBytes(request)))
        while ((end = AsText(connection->received_).find("\r\n\r\n")) == std::string::npos && connection->received_.size() < kLongestHead)
            if (!connection->Receive(connection->received_)) break;
    const std::string_view head = AsText(connection->received_).substr(0, end);
    if (end == std::string::npos || !head.starts_with("HTTP/1.1 101") || Header(head, "Sec-WebSocket-Accept") != websocket::AcceptKey(key)) {
        problem = "What answers there is not AgentTerm.";
        return nullptr;
    }
    connection->received_.erase(connection->received_.begin(), connection->received_.begin() + ptrdiff_t(end + 4));
    const DWORD forever = 0;
    setsockopt(connected, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&forever), sizeof forever);
    return connection;
}

Connection::~Connection() {
    // Its threads hold it while they run, so there are none left.
    closesocket(socket_);
}

void Connection::Start(Events events) {
    events_ = std::move(events);
    isStarted_ = true;
    std::thread([self = shared_from_this()] { self->Read(); }).detach();
}

bool Connection::Receive(Bytes& buffer) {
    uint8_t piece[64 * 1024];
    const int count = recv(socket_, reinterpret_cast<char*>(piece), sizeof piece, 0);
    if (count <= 0) return false;
    buffer.insert(buffer.end(), piece, piece + count);
    return true;
}

bool Connection::ShakeHands() {
    if (isClient_) return true;
    size_t end;
    while ((end = AsText(received_).find("\r\n\r\n")) == std::string::npos)
        if (received_.size() > kLongestHead || !Receive(received_)) return false;
    const std::string_view head = AsText(received_).substr(0, end);
    const std::string key = Header(head, "Sec-WebSocket-Key");
    if (!head.starts_with("GET ") || !SameIgnoringCase(Header(head, "Upgrade"), "websocket") || key.empty()) {
        SendAll(socket_, AsBytes("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"));
        return false;
    }
    const std::string answer = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + websocket::AcceptKey(key) + "\r\n\r\n";
    received_.erase(received_.begin(), received_.begin() + ptrdiff_t(end + 4));
    return SendAll(socket_, AsBytes(answer));
}

std::string Connection::ReadMessages() {
    Bytes joined;
    Opcode joinedAs = Opcode::Continuation;
    while (true) {
        size_t start = 0;
        websocket::Frame frame;
        websocket::Parsed parsed;
        while ((parsed = websocket::Decode(received_, start, largest_, !isClient_, frame)) == websocket::Parsed::Frame) {
            if (events_.heard) events_.heard();
            switch (frame.opcode) {
            case Opcode::Close:
                Send(Opcode::Close, frame.payload);
                return {};
            case Opcode::Ping:
                Send(Opcode::Pong, frame.payload);
                break;
            case Opcode::Pong:
                break;
            default: {
                if ((frame.opcode == Opcode::Continuation) != (joinedAs != Opcode::Continuation)) return "What it sends cannot be read.";
                if (frame.opcode != Opcode::Continuation) joinedAs = frame.opcode;
                if (joined.size() + frame.payload.size() > largest_) return "It sent a message that is too large.";
                if (joined.empty())
                    joined = std::move(frame.payload);
                else
                    Append(joined, frame.payload);
                if (!frame.isFinal) break;
                const size_t size = joined.size();
                {
                    // Whoever sends faster than it is dealt with waits.
                    std::unique_lock lock(mutex_);
                    wake_.wait(lock, [&] { return isClosed_ || unhandled_ < kMostUnhandled; });
                    if (isClosed_) return {};
                    unhandled_ += size;
                }
                events_.message(joinedAs, std::move(joined));
                joined = {};
                joinedAs = Opcode::Continuation;
            }
            }
        }
        if (parsed == websocket::Parsed::Invalid) return "What it sends cannot be read.";
        received_.erase(received_.begin(), received_.begin() + ptrdiff_t(start));
        if (!Receive(received_)) return {};
    }
}

void Connection::Read() {
    std::string reason;
    if (ShakeHands()) {
        std::thread writer([this] { Write(); });
        reason = ReadMessages();
        Close();
        writer.join();
    } else {
        Close();
    }
    if (events_.closed) events_.closed(std::move(reason));
    events_ = {};
}

void Connection::Write() {
    std::unique_lock lock(mutex_);
    while (true) {
        wake_.wait(lock, [&] { return isClosed_ || !outgoing_.empty(); });
        if (isClosed_) return;
        const Bytes next = std::move(outgoing_.front());
        outgoing_.pop_front();
        lock.unlock();
        const bool isSent = SendAll(socket_, next);
        if (isSent && events_.sent) events_.sent(next.size());
        if (!isSent) shutdown(socket_, SD_BOTH);
        lock.lock();
        if (!isSent) return;
    }
}

size_t Connection::Send(Opcode opcode, ByteView payload) {
    Bytes frame = websocket::Encode(opcode, payload, isClient_);
    const size_t size = frame.size();
    {
        std::lock_guard lock(mutex_);
        if (isClosed_) return 0;
        outgoing_.push_back(std::move(frame));
    }
    wake_.notify_all();
    return size;
}

void Connection::Handled(size_t bytes) {
    {
        std::lock_guard lock(mutex_);
        unhandled_ -= std::min(unhandled_, bytes);
    }
    wake_.notify_all();
}

void Connection::Close() {
    {
        std::lock_guard lock(mutex_);
        if (isClosed_) return;
        isClosed_ = true;
        outgoing_.clear();
    }
    wake_.notify_all();
    // The socket stays the connection's until its threads are done: its number must not be another's.
    shutdown(socket_, SD_BOTH);
}

std::unique_ptr<Listener> Listener::Listen(const std::string& address, uint16_t port, std::function<void(SOCKET)> accepted, std::string& problem) {
    StartSockets();
    const SOCKET socket = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in at{};
    at.sin_family = AF_INET;
    at.sin_port = htons(port);
    const BOOL on = TRUE;
    // Nobody else can take connections on the same address and port, which Windows would allow.
    setsockopt(socket, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&on), sizeof on);
    int length = sizeof at;
    if (socket == INVALID_SOCKET || inet_pton(AF_INET, address.c_str(), &at.sin_addr) != 1 || bind(socket, reinterpret_cast<sockaddr*>(&at), sizeof at) != 0 ||
        listen(socket, SOMAXCONN) != 0 || getsockname(socket, reinterpret_cast<sockaddr*>(&at), &length) != 0) {
        problem = ErrorWords(DWORD(WSAGetLastError()));
        closesocket(socket);
        return nullptr;
    }
    std::unique_ptr<Listener> listener(new Listener);
    listener->socket_ = socket;
    listener->port_ = ntohs(at.sin_port);
    listener->thread_ = std::thread([self = listener.get(), accepted = std::move(accepted)] {
        while (!self->isStopping_) {
            const SOCKET client = accept(self->socket_, nullptr, nullptr);
            if (client != INVALID_SOCKET) {
                accepted(client);
                continue;
            }
            const int error = WSAGetLastError();
            // A client that was gone before it was taken is no fault of the listener's.
            if (error == WSAECONNRESET || self->isStopping_) continue;
            if (error == WSAENOBUFS || error == WSAEMFILE) {
                Sleep(200);
                continue;
            }
            self->hasFailed_ = true;
            return;
        }
    });
    return listener;
}

Listener::~Listener() {
    isStopping_ = true;
    closesocket(socket_);
    if (thread_.joinable()) thread_.join();
}

}
