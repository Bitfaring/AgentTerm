#include <condition_variable>
#include <future>
#include <mutex>

#include "../app/HostLink.h"
#include "../app/PairedHosts.h"
#include "HostMatch.h"
#include "Test.h"

using namespace agentterm;

namespace {

constexpr auto kPatience = std::chrono::seconds(5);

/// What a link told, waited for.
class Heard {
public:
    HostLink::Events Events() {
        return {
            .changed = [this](HostLink::State state, const std::string& reason) { Add((state == HostLink::State::Connected ? "connected" : state == HostLink::State::Refused ? "refused: " : state == HostLink::State::Away ? "away: " : "connecting") + reason); },
            .message = [this](const Message& message) { Add("message " + message.name); },
            .output = [](SessionId, const Bytes&) {},
        };
    }
    void Add(std::string what) {
        const std::lock_guard lock(mutex_);
        all_.push_back(std::move(what));
        wake_.notify_all();
    }
    bool Wait(const std::string& start) {
        std::unique_lock lock(mutex_);
        return wake_.wait_for(lock, kPatience, [&] { return IsThere(start); });
    }
    bool Has(const std::string& start) {
        const std::lock_guard lock(mutex_);
        return IsThere(start);
    }

private:
    bool IsThere(const std::string& start) const {
        return std::any_of(all_.begin(), all_.end(), [&](const std::string& one) { return one.starts_with(start); });
    }

    std::mutex mutex_;
    std::condition_variable wake_;
    std::vector<std::string> all_;
};

/// A host of one connection: it knows `token`, or nobody.
struct StandIn {
    StandIn(const std::string& address, uint16_t port, std::string token, Heard& heard) {
        std::string problem;
        listener = Listener::Listen(address, port, [this, token, &heard](SOCKET socket) {
            connection = Connection::Accepted(socket);
            connection->Start({.message =
                                   [this, token, &heard](Opcode, Bytes data) {
                                       connection->Handled(data.size());
                                       if (receiver) {
                                           std::optional<SecureReceiver::Message> message;
                                           if (!receiver->Open(data, message) || !message) return;
                                           const auto said = Message::Decode(AsText(message->data));
                                           heard.Add("host heard " + (said ? said->name : std::string("nothing")));
                                           if (!said || said->name != "hello") return;
                                           Say({"welcome", {{"version", kProtocolVersion + 1}, {"host", "Studio"}}});
                                           // What other devices ask for, and this app does not.
                                           Seal(DataFrame{DataFrame::Kind::Tunnel, 9, ToBytes("HTTP/1.1")}.Encoded(), false);
                                           Say({"tunnelClosed", {{"id", 9}}});
                                           Say({"pictureSaved", {{"id", 1}, {"path", "C:/a.jpg"}}});
                                           Say(Message::Of("macInUse", true));
                                           return;
                                       }
                                       auto answer = token.empty() ? std::nullopt : greeting::Answer(data, ChannelKey::OfText(token));
                                       if (!answer) {
                                           connection->Send(Opcode::Binary, ByteView(&greeting::kUnknownKey, 1));
                                           return;
                                       }
                                       sender.emplace(answer->second.sending);
                                       receiver.emplace(answer->second.receiving);
                                       connection->Send(Opcode::Binary, answer->first);
                                   },
                .sent = [](size_t) {}, .heard = [] {}, .closed = [](std::string) {}});
        }, problem);
    }
    ~StandIn() {
        listener.reset();
        if (connection) connection->Close();
    }
    void Say(const Message& message) { Seal(ToBytes(message.Encoded()), true); }
    void Seal(const Bytes& data, bool isText) {
        for (const Bytes& piece : sender->Seal(data, isText)) connection->Send(Opcode::Binary, piece);
    }
    std::shared_ptr<Connection> connection;
    std::optional<SecureSender> sender;
    std::optional<SecureReceiver> receiver;
    std::unique_ptr<Listener> listener;
};

HostLink::Target TargetOf(uint16_t port, std::vector<Route> routes) { return {.routes = std::move(routes), .port = port, .token = "the token", .name = "This PC"}; }

}

TEST(AnotherWayIsUsedWhenAStrangerAnswersOne) {
    Heard heard;
    StandIn stranger("127.0.0.41", 0, {}, heard);
    CHECK(stranger.listener != nullptr);
    const uint16_t port = stranger.listener->Port();
    StandIn host("127.0.0.42", port, "the token", heard);
    CHECK(host.listener != nullptr);
    HostLink link(TargetOf(port, {{RemoteWay::Local, "127.0.0.41"}, {RemoteWay::Tailscale, "127.0.0.42"}}), [](std::function<void()> work) { work(); }, heard.Events());
    // Asked before there is a connection: sent once there is.
    link.Send({"routes"});
    CHECK(heard.Wait("connected"));
    // One of another version is connected to all the same: the window says so.
    CHECK(heard.Wait("message welcome"));
    CHECK(heard.Wait("host heard routes"));
    // What is not for it is no message that could not be read.
    CHECK(heard.Wait("message macInUse") && !heard.Has("message error"));
}

TEST(AHostThatDoesNotKnowTheDeviceIsNotAskedAgain) {
    Heard heard;
    StandIn host("127.0.0.41", 0, {}, heard);
    CHECK(host.listener != nullptr);
    HostLink link(TargetOf(host.listener->Port(), {{RemoteWay::Local, "127.0.0.41"}}), [](std::function<void()> work) { work(); }, heard.Events());
    CHECK(heard.Wait("refused: It does not know this PC any more."));
}

TEST(OneComputerPairedWithTwiceIsOne) {
    const PairedHost first{"1", "Studio", 7717, "a", {{RemoteWay::Local, "studio.local"}, {RemoteWay::Tailscale, "100.64.0.1"}}};
    PairedHost second{"2", "Studio", 7717, "b", {{RemoteWay::Tailscale, "100.64.0.1"}}};
    CHECK(first.IsSame(second));
    second.routes.push_back({RemoteWay::Local, "other.local"});
    CHECK(!first.IsSame(second));
    second.routes = {{RemoteWay::Tailscale, "100.64.0.1"}}, second.port = 7718;
    CHECK(!first.IsSame(second));
}

TEST(AHostOfAnotherReleaseIsKnown) {
    CHECK(MatchOfRelease("0.9.0", "0.10.0") == HostMatch::HostOlder);
    CHECK(MatchOfRelease("0.10.0", "0.10.0-beta.2") == HostMatch::HostNewer);
    CHECK(MatchOfRelease("0.10.0-beta.10", "0.10.0-beta.9") == HostMatch::HostNewer);
    CHECK(MatchOfRelease("dev", "0.10.0") == HostMatch::Same);
    CHECK(MatchOfRelease("", "0.10.0") == HostMatch::Same);
    CHECK(MatchOfProtocol(47, 48) == HostMatch::HostOlder);
    wchar_t own[1024];
    GetModuleFileNameW(nullptr, own, DWORD(std::size(own)));
    CHECK(RevisionOf(own).has_value());
    CHECK(RevisionOf(own) == RevisionOf(own));
    CHECK(!RevisionOf(L"C:\\Windows\\win.ini"));
    CHECK_EQUAL(HostMatchWords::Of(HostMatch::HostOlder, {}, "0.9.0").title, "The host that is running is from AgentTerm 0.9.0, older than this app.");
}

TEST(WhatToLookAtNamesTheWaysThatWereTried) {
    CHECK_EQUAL(ReachAdvice({{RemoteWay::Tailscale, "a"}}, "this PC", "Studio"), "Check that Tailscale is connected on this PC and on Studio. AgentTerm has to be open there.");
    CHECK(ReachAdvice({{RemoteWay::Local, "a"}, {RemoteWay::Tailscale, "b"}}, "this PC", "Studio").starts_with("Studio was tried over Local Network and Tailscale."));
}
