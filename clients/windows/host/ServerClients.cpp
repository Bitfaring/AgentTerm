#include "Channel.h"
#include "Files.h"
#include "HostMatch.h"
#include "Log.h"
#include "Server.h"
#include "Text.h"

namespace agentterm {

namespace {

/// Which build this host is, for the app to know its own by.
const std::string& Revision() {
    static const std::string kOwn = RevisionOf(ProgramDirectory() / "agenttermd.exe").value_or("");
    return kOwn;
}
/// A client that never signs in is not kept around, nor may it send much.
constexpr auto kSignInWithin = std::chrono::seconds(10);
constexpr size_t kLargestUnknown = 64 * 1024;
constexpr auto kLastWords = std::chrono::milliseconds(200);

/// A client is no longer sent a session's output once this much waits to go to it, and is caught up
/// once less than `kCaughtUp` does: one that does not read, an iPhone suspended with its connection
/// open, would have the host keep all of it.
constexpr size_t kCaughtUp = 1024 * 1024;
}

Server::Client* Server::Find(ClientId id) {
    const auto found = clients_.find(id);
    return found == clients_.end() ? nullptr : &found->second;
}

void Server::Accept(SOCKET socket, std::optional<RemoteWay> way) {
    const ClientId id = nextClient_++;
    Client& client = clients_[id];
    client.id = id;
    client.way = way;
    client.connection = Connection::Accepted(socket);
    client.connection->LimitMessages(kLargestUnknown);
    client.tunnels = TunnelsOf(id);
    const std::weak_ptr<Connection> weak = client.connection;
    // The connection's thread is not waited for, and may end after the host's.
    const Loop::Mailbox box = loop_.Box();
    client.connection->Start({
        .message =
            [this, box, id, weak](Opcode opcode, Bytes data) {
                box.Post([this, id, weak, opcode, data = std::move(data)] {
                    Received(id, opcode, data);
                    if (const auto connection = weak.lock()) connection->Handled(data.size());
                });
            },
        .sent =
            [this, box, id](size_t count) {
                box.Post([this, id, count] {
                    Client* client = Find(id);
                    if (!client) return;
                    client->unsent -= std::min(client->unsent, count);
                    client->tunnels->ReadOn();
                    if (client->unsent < kCaughtUp && !client->behind.empty()) CatchUp(*client);
                });
            },
        .heard = [] {},
        .closed = [this, box, id](std::string) { box.Post([this, id] { Drop(id); }); },
    });
    loop_.After(kSignInWithin, [this, id] {
        const Client* client = Find(id);
        if (client && !client->IsAuthenticated()) Drop(id);
    });
}

void Server::Received(ClientId id, Opcode opcode, const Bytes& data) {
    Client* client = Find(id);
    if (!client) return;
    const bool needsChannel = client->way == RemoteWay::Local;
    if (opcode == Opcode::Text) {
        // Once there is a channel nothing in the open is listened to, nor where one is needed: let
        // go without a word.
        if (client->receiver || needsChannel) return Drop(id);
        return Receive(*client, data, true);
    }
    if (client->receiver) {
        std::optional<SecureReceiver::Message> message;
        // Changed, repeated or out of its place.
        if (!client->receiver->Open(data, message)) return Drop(id);
        if (message) Receive(*client, message->data, message->isText);
        return;
    }
    if (!client->IsAuthenticated())
        if (const auto key = greeting::KeyId(data)) return Greeted(*client, data, *key);
    if (needsChannel) return Drop(id);
    Receive(*client, data, false);
}

void Server::Greeted(Client& client, ByteView greeting, const std::array<uint8_t, ChannelKey::kIdLength>& id) {
    if (client.isRefused) return;
    const auto key = registry_.KeyOf(id);
    if (!key) {
        client.isRefused = true;
        TransmitAsIs(client, ByteView(&greeting::kUnknownKey, 1), Opcode::Binary);
        return CloseSoon(client.id);
    }
    auto answer = greeting::Answer(greeting, *key);
    if (!answer) return Drop(client.id);
    TransmitAsIs(client, answer->first, Opcode::Binary);
    client.receiver.emplace(answer->second.receiving);
    client.sender.emplace(answer->second.sending);
}

void Server::Receive(Client& client, ByteView data, bool isText) {
    if (!isText) {
        if (const auto frame = DataFrame::Decode(data)) Handle(client, *frame);
        return;
    }
    const auto message = Message::Decode(AsText(data));
    if (message && IsClientMessage(*message)) return Handle(client, *message);
    // Nothing of a peer that has not signed in is written in the log.
    if (!client.IsAuthenticated()) return Refuse(client, "malformed message");
    const std::string name = message && message->name.size() <= 40 && message->name.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") == std::string::npos ? message->name : "not a message";
    Log("a message could not be read: " + name);
    SendError(client, "malformed message");
}

void Server::Close(Client& client) {
    Drop(client.id);
}

void Server::CloseSoon(ClientId id) {
    loop_.After(kLastWords, [this, id] { Drop(id); });
}

void Server::Drop(ClientId id) {
    auto node = clients_.extract(id);
    if (node.empty()) return;
    Client& client = node.mapped();
    client.connection->Close();
    client.tunnels->CloseAll();
    for (const SessionId attached : client.attached)
        if (Session* session = FindSession(attached)) {
            const auto before = session->arbiter.Driver();
            Arbitrated(*session, before, session->arbiter.Remove(id));
        }
    if (client.isInFront) UpdateInUse();
    if (client.IsDevice()) {
        BroadcastDevices();
        activity_.WentAway(*client.identity->device);
    }
}

void Server::Refuse(Client& client, const std::string& reason) {
    if (client.isRefused) return;
    client.isRefused = true;
    SendError(client, reason);
    CloseSoon(client.id);
}

void Server::SendError(Client& client, const std::string& words, std::optional<int64_t> request) {
    Message message = Message::Of("error", words);
    SetOptional(message.body, "request", request);
    Send(client, message);
}

void Server::Send(Client& client, const Message& message) {
    const std::string text = message.Encoded();
    const auto frames = message_parts::Frames(AsBytes(text), client.nextMessage);
    if (frames.empty()) return Transmit(client, AsBytes(text), true);
    ++client.nextMessage;
    for (const DataFrame& frame : frames) Send(client, frame);
}

void Server::Send(Client& client, const DataFrame& frame) {
    Transmit(client, frame.Encoded(), false);
}

void Server::Transmit(Client& client, ByteView data, bool isText) {
    if (!client.sender) return TransmitAsIs(client, data, isText ? Opcode::Text : Opcode::Binary);
    for (const Bytes& piece : client.sender->Seal(data, isText)) TransmitAsIs(client, piece, Opcode::Binary);
}

void Server::TransmitAsIs(Client& client, ByteView data, Opcode opcode) {
    client.unsent += client.connection->Send(opcode, data);
}

void Server::Broadcast(const Message& message, const Client* except) {
    for (auto& [id, client] : clients_)
        if (client.IsAuthenticated() && &client != except) Send(client, message);
}

void Server::CatchUp(Client& client) {
    const auto behind = std::exchange(client.behind, {});
    for (const auto& [id, have] : behind) {
        Session* session = FindSession(id);
        if (!session || !client.attached.contains(id)) continue;
        // From where it has all: nothing twice, nothing lost. What is no longer kept is sent as the
        // screen, as on attaching.
        if (session->written - have <= int64_t(session->recent.Count()))
            SendReplay(client, *session, session->recent.Suffix(size_t(session->written - have)), have, std::nullopt);
        else
            SendScreen(client, *session, std::nullopt);
    }
}

bool Server::LetIn(Client& client, const Message& message) {
    const Json& body = message.body;
    if (message.name == "hello") {
        client.name = body["client"];
        client.kind = Optional<std::string>(body, "kind");
        // The token of this PC's own app is honored on its own address only.
        const auto identity = registry_.Authenticate(body["token"].get_ref<const std::string&>(), !client.way, client.kind);
        if (identity)
            Admit(client, *identity);
        else
            Refuse(client, "invalid token");
        return true;
    }
    if (message.name == "pair") {
        client.kind = Optional<std::string>(body, "kind");
        const auto paired = client.IsAuthenticated() ? std::nullopt : registry_.Redeem(body["code"].get_ref<const std::string&>(), body["device"].get_ref<const std::string&>(), client.kind);
        if (!paired) {
            Refuse(client, "invalid pairing code");
            return true;
        }
        client.name = paired->first.name;
        // The token is sent once, here. Only its hash is kept.
        Send(client, {"paired", {{"device", paired->first.id}, {"token", paired->second}}});
        Admit(client, {paired->first.id});
        return true;
    }
    return false;
}

void Server::Admit(Client& client, DeviceRegistry::Identity identity) {
    client.identity = std::move(identity);
    // A device is as its newest connection says.
    if (client.IsDevice())
        for (auto& [id, other] : clients_)
            if (&other != &client && other.IsDevice() && other.identity->device == client.identity->device) other.isSuperseded = true;
    client.connection->LimitMessages(Connection::kLargestMessage);
    Send(client, {"welcome", {{"version", kProtocolVersion}, {"host", ComputerName()}, {"release", channel::kVersion}, {"revision", Revision()}}});
    if (client.IsDevice()) Send(client, Message::Of("pushState", push_.StateOf(*client.identity->device)));
    Send(client, Message::Of("sessions", Infos()));
    TellUntold(client);
    Send(client, Message::Of("failures", failures_));
    Send(client, Message::Of("folders", folders_));
    Send(client, Message::Of("tabLayout", tabs_));
    Send(client, Message::Of("keepAwake", awake_.IsOn()));
    Send(client, Message::Of("keepAwakeOptions", awake_.Options()));
    Send(client, Message::Of("macInUse", isInUse_));
    if (const auto usage = accounts_.List(); !usage.empty()) Send(client, Message::Of("accountUsage", usage));
    // What was seen on another device while this one was away, as far as its agent still says it.
    std::erase_if(noticesSeen_, [this](const auto& one) {
        const Session* session = FindSession(one.first);
        return !session || session->info.state != one.second;
    });
    for (const auto& [id, state] : noticesSeen_) Send(client, {"noticeSeen", {{"session", id}, {"state", state}}});
    Send(client, ShellMessage());
    if (login_) Send(client, Message::Of("startAtLogin", login_->IsOn()));
    if (client.IsAdmin())
        Send(client, DevicesMessage());
    else
        BroadcastDevices();
}

Message Server::DevicesMessage() const {
    std::set<std::string> connected;
    for (const auto& [id, client] : clients_)
        if (client.IsDevice()) connected.insert(*client.identity->device);
    return Message::Of("devices", registry_.Devices(connected));
}

void Server::BroadcastDevices() {
    // This PC's business only.
    const Message message = DevicesMessage();
    for (auto& [id, client] : clients_)
        if (client.IsAdmin()) Send(client, message);
}

void Server::Revoke(const std::string& device) {
    if (!registry_.Revoke(device)) return;
    push_.Unregister(device);
    notices_.Forget(device);
    std::vector<ClientId> gone;
    for (const auto& [id, client] : clients_)
        if (client.IsDevice() && client.identity->device == device) gone.push_back(id);
    for (const ClientId id : gone) Drop(id);
    BroadcastDevices();
}

}
