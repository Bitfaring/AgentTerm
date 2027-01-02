#include <algorithm>

#include "FileReader.h"
#include "Files.h"
#include "ProcessTree.h"
#include "Server.h"
#include "Text.h"

// Pictures a device gives an agent, files it reads, and the web servers of this PC it looks at. The
// `id` of what is asked is the client's own, given back to it.

namespace agentterm {

constexpr int kMostFilesAtOnce = 4;
constexpr size_t kMostFilesUnsent = 2 * MostOf(ReadableKind::Picture);

void Server::SavePicture(Client& client, const Json& id, SessionId session, const std::string& data) {
    const auto picture = FromBase64(data);
    if (!picture) return SendError(client, "malformed message");
    const Pictures::Kept kept = FindSession(session) ? pictures_.Keep(session, *picture) : Pictures::Kept{std::nullopt, "no such session"};
    Message message{"pictureSaved", {{"id", id}}};
    SetOptional(message.body, "path", kept.path);
    SetOptional(message.body, "problem", kept.problem);
    Send(client, message);
}

void Server::ReadFile(Client& client, const Json& id, SessionId session, const std::string& path) {
    const Session* found = FindSession(session);
    if (!found) return Send(client, {"fileRead", {{"id", id}, {"file", FileRead{path, std::nullopt, std::nullopt, "no such session"}}}});
    // Each is megabytes that wait here while a slow network takes them.
    if (client.files_being_read >= kMostFilesAtOnce || client.unsent >= kMostFilesUnsent)
        return Send(client, {"fileRead", {{"id", id}, {"file", FileRead{path, std::nullopt, std::nullopt, file_words::kTooManyAtOnce}}}});
    ++client.files_being_read;
    asked_.Post([this, client = client.id, id, path, program = found->pty->ProcessId(), cwd = found->info.cwd] {
        std::vector<std::string> folders = {cwd};
        if (const auto front = FolderInFront(program)) folders.insert(folders.begin(), *front);
        Message message{"fileRead", {{"id", id}, {"file", ReadComputerFile(path, folders, home_)}}};
        loop_.Post([this, client, message = std::move(message)] {
            Client* asker = Find(client);
            if (!asker) return;
            --asker->filesBeingRead;
            Send(*asker, message);
        });
    });
}

void Server::OpenWeb(Client& client, const Json& id, double port) {
    const auto answer = [id](const std::vector<int>& ports, const std::optional<std::string>& problem) {
        Message message{"web", {{"id", id}, {"ports", ports}}};
        SetOptional(message.body, "problem", problem);
        return message;
    };
    if (const auto problem = RefusalOf(port, port_)) return Send(client, answer({}, problem));
    std::vector<DWORD> programs;
    for (const auto& [number, session] : sessions_) programs.push_back(session->pty->ProcessId());
    asked_.Post([this, client = client.id, answer, programs, port = uint16_t(port), own = port_] {
        std::vector<int> ports;
        std::optional<std::string> problem;
        // Reached first as the page's own connections are.
        if (AnswersOn(port)) {
            for (const int other : ListeningPorts(WithDescendants(AllPrograms(), programs)))
                if (other != port && other != own && other >= 1024 && ports.size() < web_tunnel::kMostPorts) ports.push_back(other);
        } else {
            problem = web_words::NothingListens(port, ComputerName());
        }
        loop_.Post([this, client, message = answer(ports, problem)] {
            if (Client* asker = Find(client)) Send(*asker, message);
        });
    });
}

std::shared_ptr<WebTunnels> Server::TunnelsOf(ClientId id) {
    // Dropped clients close theirs, and then none of these is asked any more.
    return std::make_shared<WebTunnels>(loop_.Box(),
        WebTunnels::Way{
            .say =
                [this, id](const Message& message) {
                    if (Client* client = Find(id)) Send(*client, message);
                },
            .send =
                [this, id](const DataFrame& frame) {
                    if (Client* client = Find(id)) Send(*client, frame);
                },
            .unsent =
                [this, id] {
                    const Client* client = Find(id);
                    return client ? client->unsent : 0;
                },
        });
}

}
