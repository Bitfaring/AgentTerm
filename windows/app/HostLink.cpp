#include "HostLink.h"

#include <algorithm>
#include <thread>

#include "Channel.h"
#include "Files.h"
#include "HostKeeper.h"
#include "Log.h"

namespace agentterm {

namespace {

constexpr auto kDialPatience = std::chrono::seconds(8);
/// How long a way has before the next is tried as well. A computer on the same network answers well
/// within it.
constexpr auto kHeadStart = std::chrono::seconds(1);
constexpr auto kSignInPatience = std::chrono::seconds(10);
constexpr auto kFirstWait = std::chrono::milliseconds(250), kLongestWait = std::chrono::milliseconds(15'000);
/// A host that says nothing for this long is asked, and lost when it says nothing for that long
/// after. This PC's own is not on a network that could go.
constexpr auto kQuiet = std::chrono::seconds(4), kQuietHere = std::chrono::seconds(9), kPatience = std::chrono::seconds(6);
constexpr auto kLookEvery = std::chrono::seconds(1), kWasAsleep = std::chrono::seconds(5);
constexpr const char* kCodeIsOver = "The link is not good any more: each works once, for a few minutes. Copy a new one there.";

}

HostLink::HostLink(Target target, ToWindow toWindow, Events events) : target_(std::move(target)), toWindow_(std::move(toWindow)), events_(std::move(events)) {
    loop_.Post([this] { Dial(); });
}

HostLink::~HostLink() {
    isLeaving_ = true;
    loop_.Sync([this] {
        ++dial_;
        for (Attempt& one : attempts_)
            if (one.connection) one.connection->Close();
        attempts_.clear();
        connection_.reset();
    });
    dialers_.clear();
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
        // Refused, it is not tried again by itself, and what waited would only be more and more.
        if (isRefused_) return;
        if (!isIn_) return waiting_.push_back(message);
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
        if (isDialing_ || connection_) return;
        wait_ = {};
        Dial();
    });
}

void HostLink::SetRoutes(std::vector<Route> routes) {
    loop_.Post([this, routes = std::move(routes)]() mutable { target_.routes = std::move(routes); });
}

void HostLink::Dial() {
    if (isLeaving_ || isDialing_ || connection_) return;
    ++dial_;
    isRefused_ = false;
    Tell(State::Connecting);
    std::vector<Route> routes = target_.routes;
    if (target_.keeper) {
        if (const std::string problem = target_.keeper->EnsureRunning(); !problem.empty()) return Lost(problem, true);
        routes = {{RemoteWay::Local, "127.0.0.1"}};
    }
    if (routes.empty()) return Lost("It has no address.", false);
    attempts_.clear();
    for (const Route& route : routes) attempts_.push_back({.route = route});
    started_ = 0;
    isDialing_ = true;
    said_.clear(), firstReason_.clear(), refusal_.clear();
    joiner_.Reset();
    hasSaidUnreadable_ = false;
    std::erase_if(dialers_, [](const Dialer& one) { return one.isOver->load(); });
    StartNext();
}

void HostLink::StartNext() {
    if (!isDialing_ || connection_ || started_ >= attempts_.size()) return;
    const size_t index = started_++;
    const auto isOver = std::make_shared<std::atomic<bool>>(false);
    dialers_.push_back({isOver, std::jthread([this, isOver, dial = dial_, index, host = attempts_[index].route.host, port = target_.port] {
        std::string problem;
        auto connection = Connection::Connect(host, port, kDialPatience, problem);
        loop_.Post([this, dial, index, connection = std::move(connection), problem] { Opened(dial, index, connection, problem); });
        *isOver = true;
    })});
    loop_.After(kHeadStart, [this, dial = dial_, index] {
        // Unless a failure has started it already.
        if (dial == dial_ && started_ == index + 1) StartNext();
    });
}

void HostLink::Opened(uint64_t dial, size_t index, std::shared_ptr<Connection> connection, const std::string& problem) {
    if (dial != dial_ || connection_) {
        if (connection) connection->Close();
        return;
    }
    if (!connection) return Failed(index, problem);
    Attempt& attempt = attempts_[index];
    attempt.connection = connection;
    // Its thread is not waited for: it may have something to tell when this has gone.
    const Loop::Mailbox box = loop_.Box();
    connection->Start({
        .message = [this, box, dial, index](Opcode opcode, Bytes data) {
            box.Post([this, dial, index, opcode, data = std::move(data)] {
                if (dial != dial_ || index >= attempts_.size() || !attempts_[index].connection) return;
                if (attempts_[index].greeting) return Greeted(index, opcode, data);
                if (attempts_[index].connection == connection_) Received(opcode, data);
            });
        },
        .sent = [](size_t) {},
        .heard = [this, box, dial] {
            box.Post([this, dial] {
                if (dial == dial_) heardAt_ = Loop::Clock::now(), isPinged_ = false;
            });
        },
        .closed = [this, box, dial, index](std::string reason) { box.Post([this, dial, index, reason = std::move(reason)] { Closed(dial, index, reason); }); },
    });
    loop_.After(kSignInPatience, [this, dial, index] {
        if (dial != dial_ || isIn_ || !attempts_[index].connection) return;
        if (connection_) return Lost("It did not answer.", false);
        Failed(index, "It did not answer.");
    });
    // Within this computer nothing can be listened to; anywhere else nothing goes in the open.
    if (target_.keeper) {
        Use(index);
        return SignIn();
    }
    auto [greeting, handshake] = greeting::Start(ChannelKey::OfText(target_.token.empty() ? target_.code : target_.token));
    attempt.greeting.emplace(std::move(handshake));
    connection->Send(Opcode::Binary, greeting);
}

void HostLink::Use(size_t index) {
    connection_ = attempts_[index].connection;
    isDialing_ = false;
    for (size_t other = 0; other < attempts_.size(); ++other) {
        if (other == index || !attempts_[other].connection) continue;
        attempts_[other].connection->Close();
        attempts_[other].connection.reset();
    }
    heardAt_ = watchedAt_ = Loop::Clock::now();
    isPinged_ = false;
    Watch(dial_);
}

void HostLink::Failed(size_t index, std::string reason, bool isRefusal) {
    Attempt& attempt = attempts_[index];
    if (attempt.hasFailed) return;
    attempt.hasFailed = true;
    if (attempt.connection) attempt.connection->Close();
    attempt.connection.reset();
    attempt.greeting.reset();
    if (isRefusal) refusal_ = reason;
    if (firstReason_.empty()) firstReason_ = std::move(reason);
    const size_t failed = size_t(std::count_if(attempts_.begin(), attempts_.end(), [](const Attempt& one) { return one.hasFailed; }));
    if (failed == attempts_.size()) return Lost(refusal_.empty() ? firstReason_ : refusal_, !refusal_.empty());
    if (failed == started_) StartNext();
}

void HostLink::Closed(uint64_t dial, size_t index, const std::string& reason) {
    if (dial != dial_ || index >= attempts_.size() || !attempts_[index].connection) return;
    if (attempts_[index].connection == connection_) return Lost(said_.empty() ? reason : said_, false);
    Failed(index, reason.empty() ? "The connection was closed." : reason);
}

void HostLink::Greeted(size_t index, Opcode opcode, const Bytes& data) {
    Attempt& attempt = attempts_[index];
    attempt.connection->Handled(data.size());
    // Said in the open: on a network with others one of them may have answered in its place, and
    // another way may still reach it.
    if (opcode == Opcode::Binary && data.size() == 1 && data[0] == greeting::kUnknownKey) return Failed(index, target_.token.empty() ? kCodeIsOver : kNotKnownThere, true);
    auto answered = attempt.greeting->ReadSecond(data);
    attempt.greeting.reset();
    if (!answered) return Failed(index, "A secure connection to it could not be made. Check that AgentTerm there is up to date, then try again.");
    Use(index);
    sender_.emplace(answered->second.sending);
    receiver_.emplace(answered->second.receiving);
    SignIn();
}

void HostLink::Watch(uint64_t dial) {
    loop_.After(kLookEvery, [this, dial] {
        if (dial != dial_ || !connection_) return;
        const auto now = Loop::Clock::now();
        // This computer slept: the host is asked anew, it may well be there.
        if (now - std::exchange(watchedAt_, now) > kWasAsleep) heardAt_ = now - kQuietHere, isPinged_ = false;
        const auto quiet = target_.keeper ? kQuietHere : kQuiet;
        if (isPinged_ && now - heardAt_ > quiet + kPatience) return Lost("The connection was lost.", false);
        if (!isPinged_ && now - heardAt_ >= quiet) {
            // From here on its patience counts.
            heardAt_ = now - quiet;
            isPinged_ = true;
            connection_->Send(Opcode::Ping, {});
        }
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

void HostLink::Received(Opcode opcode, const Bytes& data) {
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
        Log("a message of the host could not be read");
        // Said once; the rest goes on.
        if (!std::exchange(hasSaidUnreadable_, true)) Pass([this] { events_.message({"error", {{"_0", kUnreadableMessage}}}); }, 0);
        return;
    }
    if (message->name == "error" && !isIn_) {
        said_ = message->body.value("_0", std::string("It refused the connection."));
        connection_->Handled(held);
        if (said_ == "invalid token") return Lost(kNotKnownThere, true);
        if (!target_.code.empty()) return Lost(said_ == "invalid pairing code" ? kCodeIsOver : said_, true);
        return;
    }
    if (message->name == "paired") {
        target_.token = message->body.value("token", std::string());
        target_.code.clear();
    }
    if (message->name == "welcome") {
        isIn_ = true;
        wait_ = {};
        Tell(State::Connected);
        for (Message& one : std::exchange(waiting_, {})) Send(std::move(one));
    }
    Pass([this, message = std::move(*message)] { events_.message(message); }, held);
}

void HostLink::Lost(std::string reason, bool isRefused) {
    ++dial_;
    isRefused_ = isRefused;
    for (Attempt& one : attempts_)
        if (one.connection) one.connection->Close();
    attempts_.clear();
    connection_.reset();
    isDialing_ = false;
    waiting_.clear();
    sender_.reset();
    receiver_.reset();
    isIn_ = false;
    if (reason.empty()) reason = "The connection was closed.";
    Tell(isRefused ? State::Refused : State::Away, reason);
    if (isRefused || isLeaving_) return;
    wait_ = std::clamp(wait_ * 2, std::chrono::milliseconds(kFirstWait), std::chrono::milliseconds(kLongestWait));
    loop_.After(wait_, [this, dial = dial_] {
        if (dial == dial_) Dial();
    });
}

}
