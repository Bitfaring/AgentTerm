#include "PairingLink.h"

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <mutex>
#include <optional>

#include "Files.h"
#include "Pairing.h"
#include "Programs.h"
#include "Protocol.h"
#include "WebSocket.h"

namespace agentterm {

namespace {

constexpr int kNotUnderstood = 2;
constexpr auto kPatience = std::chrono::seconds(6);

/// What the host said so far, which comes on the connection's thread.
struct Answers {
    std::mutex mutex;
    std::condition_variable came;
    std::optional<std::string> code, problem;
    std::optional<std::vector<RemoteWayState>> ways;
};

void Take(Answers& answers, const Bytes& data) {
    const auto message = Message::Decode({reinterpret_cast<const char*>(data.data()), data.size()});
    if (!message) return;
    const std::scoped_lock lock(answers.mutex);
    if (message->name == "pairingCode") answers.code = message->body.at("code").get<std::string>();
    else if (message->name == "remoteWays") answers.ways = message->body.at("_0").get<std::vector<RemoteWayState>>();
    else if (message->name == "error") answers.problem = message->body.at("_0").get<std::string>();
    answers.came.notify_all();
}

int Fail(const std::string& reason, int status = 1) {
    fprintf(stderr, "pairing-link: %s\n", reason.c_str());
    return status;
}

}

int PrintPairingLink(const std::vector<std::string>& words) {
    std::optional<std::string> host;
    std::optional<RemoteWay> only;
    PairingInfo info;
    info.name = ComputerName();
    for (size_t index = 0; index < words.size(); index += 2) {
        const std::string& word = words[index];
        const std::string value = index + 1 < words.size() ? words[index + 1] : std::string();
        if (word != "--way" && word != "--host" && word != "--name") return Fail("unknown option " + word, kNotUnderstood);
        if (value.empty()) return Fail(word + " needs a value", kNotUnderstood);
        if (word == "--host") host = value;
        else if (word == "--name") info.name = value;
        else if (value == "local") only = RemoteWay::Local;
        else if (value == "tailscale") only = RemoteWay::Tailscale;
        else return Fail("--way needs local or tailscale", kNotUnderstood);
    }

    info.port = LocalPort();
    std::string problem;
    const auto connection = Connection::Connect("127.0.0.1", info.port, kPatience, problem);
    if (!connection) return Fail("AgentTerm does not run on this PC, or not on port " + std::to_string(info.port) + ". Open it first.");
    const auto answers = std::make_shared<Answers>();
    connection->Start({
        .message = [answers, link = std::weak_ptr(connection)](Opcode, Bytes data) {
            try {
                Take(*answers, data);
            } catch (const Json::exception&) {
                // Of another release: what is needed then does not come, which is said below.
            }
            if (const auto open = link.lock()) open->Handled(data.size());
        },
        .sent = [](size_t) {},
        .heard = [] {},
        .closed = [answers](std::string) {
            const std::scoped_lock lock(answers->mutex);
            if (!answers->problem) answers->problem = "the host closed the connection";
            answers->came.notify_all();
        },
    });
    const auto say = [&](const Message& message) {
        const std::string text = message.Encoded();
        connection->Send(Opcode::Text, {reinterpret_cast<const uint8_t*>(text.data()), text.size()});
    };
    say({"hello", {{"token", LocalToken()}, {"client", "agenttermd-cli"}}});
    say({"checkRemoteWays"});
    say({"createPairingCode"});

    std::unique_lock lock(answers->mutex);
    answers->came.wait_for(lock, kPatience, [&] { return answers->problem || (answers->code && (answers->ways || host)); });
    const auto code = answers->code;
    const auto ways = answers->ways;
    const auto said = answers->problem;
    lock.unlock();
    connection->Close();
    if (!code) return Fail(said.value_or("the host did not answer"));

    if (host) info.routes.push_back({only.value_or(RemoteWay::Tailscale), *host});
    else if (ways)
        for (const RemoteWayState& way : *ways)
            if (way.on && way.readiness == "ready" && way.host && (!only || way.way == *only)) info.routes.push_back({way.way, *way.host});
    if (info.routes.empty()) return Fail("no way to this PC is ready. Pair Device in the window says what is missing, or name an address with --host.");
    info.code = *code;
    puts(info.Link().c_str());
    return 0;
}

}
