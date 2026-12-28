#include "HostLink.h"

#include <algorithm>
#include <thread>

#include "Channel.h"
#include "Files.h"
#include "HostKeeper.h"
#include "Log.h"

namespace agentterm {

namespace {

constexpr auto kDialPatience = std::chrono::seconds(5);
constexpr auto kSignInPatience = std::chrono::seconds(10);
constexpr auto kFirstWait = std::chrono::milliseconds(250), kLongestWait = std::chrono::milliseconds(15'000);
constexpr auto kPingEvery = std::chrono::seconds(10), kLostAfter = std::chrono::seconds(30);

}

HostLink::HostLink(Target target, ToWindow toWindow, Events events) : target_(std::move(target)), toWindow_(std::move(toWindow)), events_(std::move(events)) {
    loop_.Post([this] { Dial(); });
}

HostLink::~HostLink() {
    isLeaving_ = true;
    loop_.Sync([this] {
        ++dial_;
        if (connection_) connection_->Close();
        connection_.reset();
    });
    loop_.Stop();
}

void HostLink::Leave(std::unique_ptr<HostLink> link) {
    if (!link) return;
    *link->isHeard_ = false;
    link->isLeaving_ = true;
    std::thread([link = std::move(link)] {}).detach();
}

void HostLink::Tell(State state, std::string reason) {
    toWindow_([isHeard = isHeard_, this, state, reason = std::move(reason)] {
        if (*isHeard) events_.changed(state, reason);
    });
}

void HostLink::Pass(std::function<void()> work, size_t size) {
    // Taken as dealt with once the window did: a host that writes faster than it draws waits.
    toWindow_([isHeard = isHeard_, work = std::move(work), size, connection = std::weak_ptr(connection_)] {
        if (*isHeard) work();
        if (const auto open = connection.lock()) open->Handled(size);
    });
}

void HostLink::Send(Message message) {
    loop_.Post([this, message = std::move(message)] {
        if (!isIn_) return;
        const std::string text = message.Encoded();
        const auto frames = message_parts::Frames(AsBytes(text), nextMessage_);
        if (frames.empty()) return Transmit(AsBytes(text), true);
        ++nextMessage_;
        for (const DataFrame& frame : frames) Transmit(frame.Encoded(), false);
    });
}

void HostLink::SendInput(SessionId session, Bytes data) {
    loop_.Post([this, session, data = std::move(data)]() mutable {
        if (isIn_) Transmit(DataFrame{DataFrame::Kind::Input, session, std::move(data)}.Encoded(), false);
    });
}

void HostLink::TryNow() {
    loop_.Post([this] {
        if (connection_) return;
        wait_ = {};
        Dial();
    });
}

void HostLink::SetRoutes(std::vector<Route> routes) {
    loop_.Post([this, routes = std::move(routes)]() mutable { target_.routes = std::move(routes); });
}

void HostLink::Dial() {
    if (isLeaving_ || connection_) return;
    const uint64_t dial = ++dial_;
    Tell(State::Connecting);
    std::vector<Route> routes = target_.routes;
    if (target_.keeper) {
        if (const std::string problem = target_.keeper->EnsureRunning(); !problem.empty()) return Lost(problem, true);
        routes = {{RemoteWay::Local, "127.0.0.1"}};
    }
    std::string problem = "It has no address.";
    for (const Route& route : routes) {
        if (isLeaving_) return;
        connection_ = Connection::Connect(route.host, target_.port, kDialPatience, problem);
        if (connection_) break;
    }
    if (!connection_) return Lost(problem, false);
    said_.clear();
    joiner_.Reset();
    heardAt_ = Loop::Clock::now();
    connection_->Start({
        .message = [this, dial](Opcode opcode, Bytes data) { loop_.Post([this, dial, opcode, data = std::move(data)] { Received(opcode, data, dial); }); },
        .sent = [](size_t) {},
        .heard = [this, dial] {
            loop_.Post([this, dial] {
                if (dial == dial_) heardAt_ = Loop::Clock::now();
            });
        },
        .closed = [this, dial](std::string reason) {
            loop_.Post([this, dial, reason = std::move(reason)] {
                if (dial == dial_) Lost(said_.empty() ? reason : said_, false);
            });
        },
    });
    Watch(dial);
    loop_.After(kSignInPatience, [this, dial] {
        if (dial == dial_ && connection_ && !isIn_) Lost("It did not answer.", false);
    });
    // Within this computer nothing can be listened to; anywhere else nothing goes in the open.
    if (target_.keeper) return SignIn();
    auto [greeting, handshake] = greeting::Start(ChannelKey::OfText(target_.token.empty() ? target_.code : target_.token));
    greeting_.emplace(std::move(handshake));
    connection_->Send(Opcode::Binary, greeting);
}

void HostLink::Watch(uint64_t dial) {
    loop_.After(kPingEvery, [this, dial] {
        if (dial != dial_ || !connection_) return;
        // A computer that went to sleep, or a network that changed, says nothing of it.
        if (Loop::Clock::now() - heardAt_ > kLostAfter) return Lost("The connection was lost.", false);
        connection_->Send(Opcode::Ping, {});
        Watch(dial);
    });
}

void HostLink::SignIn() {
    Message message{"hello", {{"token", target_.token}, {"client", target_.name}}};
    if (target_.token.empty()) message = {"pair", {{"code", target_.code}, {"device", target_.name}}};
    // A computer: a host tells its notices only to one that says what it is, and the released ones
    // know no other word for one.
    message.body["kind"] = "mac";
    Transmit(AsBytes(message.Encoded()), true);
}

void HostLink::Transmit(ByteView data, bool isText) {
    if (!connection_) return;
    if (!sender_) {
        connection_->Send(isText ? Opcode::Text : Opcode::Binary, data);
        return;
    }
    for (const Bytes& piece : sender_->Seal(data, isText)) connection_->Send(Opcode::Binary, piece);
}

void HostLink::Received(Opcode opcode, const Bytes& data, uint64_t dial) {
    if (dial != dial_ || !connection_) return;
    if (greeting_) {
        connection_->Handled(data.size());
        if (opcode == Opcode::Binary && data.size() == 1 && data[0] == greeting::kUnknownKey)
            return Lost(target_.token.empty() ? "The link is not good any more: each works once, for a few minutes. Copy a new one there." : "It does not know this PC any more. Pair with it again.", true);
        auto answered = greeting_->ReadSecond(data);
        greeting_.reset();
        if (!answered) return Lost("A secure connection to it could not be made. Check that AgentTerm there is up to date, then try again.", false);
        sender_.emplace(answered->second.sending);
        receiver_.emplace(answered->second.receiving);
        return SignIn();
    }
    if (receiver_) {
        std::optional<SecureReceiver::Message> message;
        // Changed, repeated or out of its place.
        if (opcode != Opcode::Binary || !receiver_->Open(data, message)) return Lost("What it sent could not be read.", false);
        if (message)
            Take(message->data, message->isText);
        // The rest of it still comes: a message larger than what may wait would never be whole.
        if (connection_) connection_->Handled(data.size() - std::min(data.size(), message ? message->data.size() : 0));
        return;
    }
    Take(data, opcode == Opcode::Text);
}

void HostLink::Take(ByteView data, bool isText) {
    const size_t size = data.size();
    Bytes joined;
    if (!isText) {
        auto frame = DataFrame::Decode(data);
        if (frame && frame->kind == DataFrame::Kind::Output)
            return Pass([this, session = frame->session, payload = std::move(frame->payload)] { events_.output(session, payload); }, size);
        auto whole = frame ? joiner_.Add(*frame) : std::nullopt;
        connection_->Handled(size);
        if (!whole) return;
        joined = std::move(*whole);
        data = joined;
    }
    const size_t held = isText ? size : 0;
    auto message = Message::Decode(AsText(data));
    if (!message) {
        connection_->Handled(held);
        return Log("a message of the host could not be read");
    }
    if (message->name == "error" && !isIn_) {
        said_ = message->body.value("_0", std::string("It refused the connection."));
        connection_->Handled(held);
        if (said_ == "invalid token") return Lost("It does not know this PC any more. Pair with it again.", true);
        return;
    }
    if (message->name == "paired") {
        target_.token = message->body.value("token", std::string());
        target_.code.clear();
    }
    if (message->name == "welcome") {
        const int version = message->body.value("version", 0);
        if (version != kProtocolVersion && !target_.keeper) {
            connection_->Handled(held);
            return Lost(version > kProtocolVersion ? "AgentTerm there is newer than on this PC. Update it here, then try again." : "AgentTerm there is older than on this PC. Update it there, then try again.", true);
        }
        isIn_ = true;
        wait_ = {};
        Tell(State::Connected);
    }
    Pass([this, message = std::move(*message)] { events_.message(message); }, held);
}

void HostLink::Lost(std::string reason, bool isRefused) {
    ++dial_;
    if (connection_) connection_->Close();
    connection_.reset();
    greeting_.reset();
    sender_.reset();
    receiver_.reset();
    if (std::exchange(isIn_, false) && target_.keeper) target_.keeper->Died();
    if (reason.empty()) reason = "The connection was closed.";
    Tell(isRefused ? State::Refused : State::Away, reason);
    if (isRefused || isLeaving_) return;
    wait_ = std::clamp(wait_ * 2, std::chrono::milliseconds(kFirstWait), std::chrono::milliseconds(kLongestWait));
    loop_.After(wait_, [this, dial = dial_] {
        if (dial == dial_) Dial();
    });
}

}
