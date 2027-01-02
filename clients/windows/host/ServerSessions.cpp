#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Server.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace {

constexpr int kScreenLines = 10'000;
constexpr size_t kRecentOutput = 256 * 1024;
/// How much of a replay goes in one message: well under what a message may hold, and small enough
/// that live output is not kept waiting.
constexpr size_t kReplayPiece = 256 * 1024 - DataFrame::kHeaderSize;
constexpr size_t kMostUnsent = 8 * 1024 * 1024;
constexpr auto kKillAfter = std::chrono::seconds(3);
constexpr auto kPromptDelay = std::chrono::milliseconds(300);
/// How soon the programs are looked at after a line was typed, which may start one, and after
/// output: every program of the PC is listed for it.
constexpr auto kLookAfterReturn = std::chrono::milliseconds(700), kLookAfterOutput = std::chrono::milliseconds(2000);

/// Whether output has any text in it, and not only what a terminal is told at its start.
bool HasText(ByteView output) {
    enum { Ground, Escape, Control, String } state = Ground;
    for (const uint8_t byte : output) {
        switch (state) {
        case Ground:
            if (byte == 0x1B)
                state = Escape;
            else if (byte > 0x20 && byte != 0x7F)
                return true;
            break;
        case Escape: state = byte == '[' ? Control : byte == ']' || byte == 'P' ? String : Ground; break;
        case Control:
            if (byte >= 0x40 && byte <= 0x7E) state = Ground;
            break;
        case String:
            if (byte == 0x07 || byte == '\\') state = Ground;
            break;
        }
    }
    return false;
}

/// What a session is about, of the title its agent gave the window: "✳ Fix the login" without its
/// mark, which turns while the agent works. Nothing for one that says no more than the agent's name.
std::optional<std::string> SummaryOf(const std::string& title, const std::string& agent) {
    std::wstring wide = ToWide(title);
    size_t start = 0;
    while (start < wide.size() && !iswalnum(wide[start])) ++start;
    std::string text = Prefix(Trim(ToUtf8(wide.substr(start))), 80);
    if (text.empty() || SameIgnoringCase(text, agent) || text.find(":\\") != std::string::npos || text.ends_with(".exe")) return std::nullopt;
    for (const AgentInfo& known : {AgentInfo{"claude", "Claude Code", {}}, AgentInfo{"claude", "Claude", {}}, AgentInfo{"codex", "Codex", {}}, AgentInfo{"agy", "Antigravity", {}}, AgentInfo{"copilot", "GitHub Copilot", {}}, AgentInfo{"copilot", "Copilot CLI", {}}})
        if (SameIgnoringCase(text, known.name)) return std::nullopt;
    return text;
}

/// Why a program ended, when Windows ended it for what it did.
std::optional<std::string> Crash(int32_t status) {
    const uint32_t code = uint32_t(status);
    // Windows' own errors, and a breakpoint. A program that ends itself with -1 is no crash.
    const bool isError = (code >= 0xC0000000 && code < 0xD0000000) || code == 0x80000003;
    // Nor are Control C, and a program its closing terminal kept from starting.
    if (!isError || code == 0xC000013A || code == 0xC0000142) return std::nullopt;
    char text[64];
    snprintf(text, sizeof text, "It crashed (0x%08X).", code);
    return text;
}

}

std::vector<SessionInfo> Server::Infos() const {
    std::vector<SessionInfo> infos;
    for (const auto& [id, session] : sessions_) infos.push_back(session->info);
    return infos;
}

Session* Server::FindSession(SessionId id) {
    const auto found = sessions_.find(id);
    return found == sessions_.end() ? nullptr : found->second.get();
}

void Server::BroadcastSessions() {
    awake_.Update();
    UpdateMarker();
    Broadcast(Message::Of("sessions", Infos()));
    UpdateNotices();
    activity_.Update();
}

void Server::Create(Client& client, const CreateRequest& request) {
    std::string cwd = request.cwd ? NormalizedPath(*request.cwd) : home_;
    if (!IsFolder(cwd)) cwd = home_;
    // Written as the folder it is one of, by which the apps group the sessions.
    for (const std::string& folder : folders_)
        if (SameIgnoringCase(folder, cwd)) cwd = folder;
    const std::string command = Trim(request.command.value_or(""));
    const bool isShell = command.empty();
    const std::string shell = shell_.program && IsProgram(*shell_.program) ? *shell_.program : DefaultShell();
    Environment environment = SessionEnvironment();
    // Where its agent's hooks and status line write, and of the one of this number before nothing.
    ForgetFiles(nextSession_);
    environment[ToWide(channel::kEventsVariable)] = hookEvents_.FileOf(nextSession_).wstring();
    environment[ToWide(channel::kUsageVariable)] = UsageFile(nextSession_).wstring();

    SessionInfo info;
    info.id = nextSession_;
    info.cwd = cwd;
    info.size = request.size.Clamped();
    info.createdAt = Now();
    info.agent = AgentOfCommand(request.command);
    info.title = request.title ? *request.title : isShell ? ShellName(shell) : command.substr(0, command.find_first_of(" \t"));
    if (info.agent) {
        info.link = AgentLink{};
        info.conversationId = AgentRecords::ResumedIn(request.command);
        info.stateNote = hooks::Note(info.agent, true);
    } else {
        info.running = !isShell;
    }

    auto session = std::make_unique<Session>(info, kScreenLines, kRecentOutput);
    session->isShell = isShell;
    if (request.typed && !request.typed->empty()) session->typed = request.typed;
    if (isShell && !Trim(shell_.startup).empty()) session->startup = shell_.startup;
    const SessionId id = info.id;
    Session* raw = session.get();
    session->titled = [this, id](const std::string& title) { loop_.Post([this, id, title] { Titled(id, title); }); };

    std::string problem;
    session->pty = Pty::Start({isShell ? ShellCommandLine(shell) : CommandLineFor(command, environment), ToPath(cwd).wstring(), EnvironmentBlock(environment), info.size}, problem);
    if (!session->pty) {
        Log("a session could not be started");
        return SendError(client, problem, request.requestId);
    }
    session->pty->Listen({.output =
                              [this, id, raw](Bytes output) {
                                  raw->Arrived(output.size());
                                  loop_.Post([this, id, output = std::move(output)] { Record(id, output); });
                              },
        .exited = [this, id](int32_t status) { loop_.Post([this, id, status] { Exited(id, status); }); }});
    ++nextSession_;
    sessions_[id] = std::move(session);
    // The creator learns of its session with its request.
    Attach(client, *raw, request.size, std::nullopt, std::nullopt, request.requestId);
    BroadcastSessions();
    accounts_.Refresh(AgentsRunning());
}

void Server::Attach(Client& client, Session& session, TermSize size, std::optional<int64_t> have, std::optional<int> history, std::optional<int64_t> request) {
    const SessionId id = session.info.id;
    client.attached.insert(id);
    client.behind.erase(id);
    // Watching is not using: this only sets the size if nobody else is attached.
    if (session.arbiter.Update(client.id, size)) {
        session.info.size = session.arbiter.CurrentSize();
        session.pty->Resize(session.info.size);
        session.WithMirror([size = session.info.size](ScreenMirror& mirror) { mirror.Resize(size); });
    }
    Message message = Message::Of("attached", session.info);
    SetOptional(message.body, "request", request);
    Send(client, message);
    if (have && *have >= 0 && *have <= session.written && session.written - *have <= int64_t(session.recent.Count())) {
        // It was here before, a phone after its network changed: only what came since is sent, not a
        // screen it would only draw again.
        client.awaitingScreen.erase(id);
        return SendReplay(client, session, session.recent.Suffix(size_t(session.written - *have)), *have, std::nullopt);
    }
    SendScreen(client, session, history);
}

void Server::SendScreen(Client& client, Session& session, std::optional<int> history) {
    const uint64_t attachment = ++attachments_;
    const SessionId id = session.info.id;
    client.awaitingScreen[id] = {attachment, {}};
    // To the client it is output like any other, and it counts on from the end of it as it would
    // after the session's own.
    session.WithMirror([this, client = client.id, id, attachment, history, written = session.written](ScreenMirror& mirror) {
        Bytes replay = mirror.Snapshot(history);
        const int above = mirror.LinesAbove();
        loop_.Post([this, client, id, attachment, above, written, replay = std::move(replay)] {
            Client* waiting = Find(client);
            Session* session = FindSession(id);
            if (!waiting || !session) return;
            const auto found = waiting->awaitingScreen.find(id);
            if (found == waiting->awaitingScreen.end() || found->second.attachment != attachment) return;
            const auto output = std::move(found->second.output);
            waiting->awaitingScreen.erase(found);
            SendReplay(*waiting, *session, replay, written - int64_t(replay.size()), above);
            for (const DataFrame& frame : output) Send(*waiting, frame);
        });
    });
}

void Server::SendReplay(Client& client, Session& session, ByteView replay, int64_t from, std::optional<int> above) {
    const SessionId id = session.info.id;
    Message start{"replaying", {{"session", id}, {"from", from}}};
    SetOptional(start.body, "above", above);
    Send(client, start);
    for (size_t at = 0; at < replay.size(); at += kReplayPiece) {
        const ByteView piece = replay.subspan(at, std::min(kReplayPiece, replay.size() - at));
        Send(client, DataFrame{DataFrame::Kind::Output, id, Bytes(piece.begin(), piece.end())});
    }
    // The client answers no question in what came until here: the program had its answer.
    Send(client, {"replayed", {{"session", id}}});
    AnnounceSize(session);
}

void Server::Record(SessionId id, const Bytes& output) {
    Session* session = FindSession(id);
    if (!session) return;
    TypeWhenReady(*session, output);
    session->Mirror(output);
    const int64_t before = session->written;
    session->recent.Add(output);
    session->written += int64_t(output.size());
    LookAtProgramsWithin(kLookAfterOutput);
    if (session->asked) LookAtQuestionsSoon(*session);
    const DataFrame frame{DataFrame::Kind::Output, id, output};
    for (const ClientId one : session->arbiter.Clients()) {
        Client* client = Find(one);
        if (!client || client->behind.contains(id)) continue;
        if (const auto waiting = client->awaitingScreen.find(id); waiting != client->awaitingScreen.end())
            waiting->second.output.push_back(frame);
        else if (client->unsent > kMostUnsent)
            // It does not read: caught up from here once it does again.
            client->behind[id] = before;
        else
            Send(*client, frame);
    }
}

void Server::TypeWhenReady(Session& session, const Bytes& output) {
    if (session.hasText || !HasText(output)) return;
    session.hasText = true;
    const auto type = [this, id = session.info.id](std::chrono::milliseconds delay, std::string text) {
        loop_.After(delay, [this, id, text = std::move(text)] {
            if (Session* session = FindSession(id)) session->pty->Write(AsBytes(text));
        });
    };
    auto delay = kPromptDelay;
    if (const auto startup = std::exchange(session.startup, std::nullopt)) {
        // A line at a time with Return, as a person types them; what is to be typed after waits a
        // little longer.
        type(delay, ReplaceAll(ReplaceAll(*startup, "\r\n", "\r"), "\n", "\r") + "\r");
        delay *= 2;
    }
    if (const auto typed = std::exchange(session.typed, std::nullopt)) type(delay, ReplaceAll(ReplaceAll(*typed, "\r", ""), "\n", ""));
}

void Server::ApplySize(Session& session) {
    session.info.size = session.arbiter.CurrentSize();
    session.pty->Resize(session.info.size);
    session.WithMirror([size = session.info.size](ScreenMirror& mirror) { mirror.Resize(size); });
    AnnounceSize(session);
}

SizeDriver Server::DriverOf(const Client& client) const {
    if (client.IsAdmin() && client.name == channel::kAppName) return {ComputerName(), std::nullopt};
    return {client.name.empty() ? "another device" : client.name, client.kind};
}

void Server::Arbitrated(Session& session, std::optional<ClientId> before, bool isResized) {
    if (isResized) return ApplySize(session);
    if (const auto driver = session.arbiter.Driver(); driver && driver != before) AnnounceSize(session);
}

void Server::AnnounceSize(Session& session) {
    const auto driver = session.arbiter.Driver();
    const Client* by = driver ? Find(*driver) : nullptr;
    for (const ClientId one : session.arbiter.Clients()) {
        Client* client = Find(one);
        if (!client) continue;
        const bool isDriver = client == by;
        Message message{"resized", {{"session", session.info.id}, {"size", session.info.size}, {"driver", isDriver}}};
        if (by && !isDriver) message.body["by"] = DriverOf(*by);
        Send(*client, message);
    }
}

void Server::Titled(SessionId id, const std::string& title) {
    Session* session = FindSession(id);
    if (!session) return;
    const auto agent = session->info.agent ? session->info.agent : session->info.typedAgent;
    const auto summary = agent ? SummaryOf(title, *agent) : std::nullopt;
    // An agent that clears its title is still about what it was.
    // What its own record of the conversation calls it is better than its window.
    if (!summary || summary == session->info.summary || session->isNamedByRecord) return;
    session->info.summary = summary;
    BroadcastSessions();
}

void Server::End(Session& session) {
    session.isEndAsked = true;
    session.pty->HangUp();
    // A program may take no notice of its terminal closing.
    loop_.After(kKillAfter, [this, id = session.info.id] {
        if (Session* session = FindSession(id)) session->pty->Kill();
    });
}

void Server::Exited(SessionId id, int32_t status) {
    auto node = sessions_.extract(id);
    if (node.empty()) return;
    Session& session = *node.mapped();
    ForgetFiles(id);
    pictures_.Remove(id);
    if (const auto reason = Crash(status); reason && !session.isEndAsked) {
        PartFailure failure = PartFailure::Make("session", session.info.DisplayName(), *reason);
        failure.ended = {{session.info.DisplayName(), session.info.cwd, session.info.agent}};
        Report(failure);
    }
    for (const ClientId one : session.arbiter.Clients()) {
        Client* client = Find(one);
        if (!client) continue;
        // The last of its output may still wait for the screen, which will not come any more.
        if (const auto waiting = client->awaitingScreen.extract(id); !waiting.empty())
            for (const DataFrame& frame : waiting.mapped().output) Send(*client, frame);
        client->attached.erase(id);
        client->behind.erase(id);
        Send(*client, {"exited", {{"session", id}, {"status", status}}});
    }
    BroadcastSessions();
}

void Server::LookAtProgramsWithin(std::chrono::milliseconds delay) {
    const auto due = Loop::Clock::now() + delay;
    if (lookDue_ && *lookDue_ <= due) return;
    lookDue_ = due;
    loop_.After(delay, [this, due] {
        // One that is to be sooner took its place.
        if (lookDue_ != due) return;
        lookDue_.reset();
        // After the one that is under way, which may have begun too early.
        if (isLookingAtPrograms_) return LookAtProgramsWithin(kLookAfterReturn);
        LookAtPrograms();
    });
}

void Server::LookAtPrograms() {
    std::vector<DWORD> programs;
    for (const auto& [id, session] : sessions_)
        if (!session->info.agent) programs.push_back(session->pty->ProcessId());
    isLookingAtPrograms_ = true;
    // Off the loop: with thousands of programs on the PC a look takes some milliseconds.
    work_.Post([this, programs] {
        const auto found = LookAtDescendants(programs);
        loop_.Post([this, found] {
            isLookingAtPrograms_ = false;
            bool isChanged = false;
            for (auto& [id, session] : sessions_) {
                const auto one = found.find(session->pty->ProcessId());
                if (session->info.agent || one == found.end()) continue;
                SessionInfo& info = session->info;
                const bool isRunning = !session->isShell || one->second.hasProgram;
                auto agent = one->second.agent;
                // One that is no program of its own name, a script of Node's, says who it is by its hooks.
                if (!agent && isRunning && info.link && info.link->hooks == true) agent = info.typedAgent;
                if (info.running == isRunning && info.typedAgent == agent) continue;
                info.running = isRunning;
                if (info.typedAgent != agent) TypedAgentEnded(*session);
                if (agent && info.typedAgent != agent) TypedAgentFound(*session, *agent);
                isChanged = true;
            }
            if (LookAtLinks()) isChanged = true;
            if (isChanged) BroadcastSessions();
        });
    });
}

void Server::LookAfterTyping(ByteView input) {
    if (std::find(input.begin(), input.end(), uint8_t('\r')) != input.end()) LookAtProgramsWithin(kLookAfterReturn);
}

}
