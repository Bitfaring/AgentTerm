#include <algorithm>

#include "AgentAnswer.h"
#include "AgentHooks.h"
#include "Files.h"
#include "Log.h"
#include "Server.h"
#include "StatusLine.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace {

constexpr auto kBetweenSteps = std::chrono::milliseconds(150), kReadAgain = std::chrono::milliseconds(20);

std::string FileName(SessionId id) { return "session-" + std::to_string(id) + ".json"; }

/// How long after its first message an agent whose hooks said nothing is said to have none.
double LinkGrace() {
    const auto own = Variable("AGENTTERM_GRACE_SECONDS");
    return own ? std::atof(own->c_str()) : 20;
}

}

// ---- What the hooks say

std::filesystem::path Server::UsageFile(SessionId id) const { return StateDirectory() / "usage" / FileName(id); }
/// Apart from the usage: the status line writes that several times a second, and the watch of the
/// hooks' folder is not to wake for it.
std::filesystem::path Server::EventsFile(SessionId id) const { return StateDirectory() / "usage" / "events" / FileName(id); }

void Server::ForgetFiles(SessionId id) {
    std::error_code ignored;
    for (const auto& file : {UsageFile(id), status_line::FailureFile(UsageFile(id)), EventsFile(id)}) {
        std::filesystem::remove(file, ignored);
        // And what a hook that was ended in the middle of it left: its name with the hook's number.
        const std::wstring part = file.filename().wstring() + L".";
        std::vector<std::filesystem::path> left;
        for (const auto& entry : std::filesystem::directory_iterator(file.parent_path(), ignored))
            if (entry.path().filename().wstring().starts_with(part)) left.push_back(entry.path());
        for (const auto& one : left) std::filesystem::remove(one, ignored);
    }
}

void Server::WatchEvents() {
    eventsWatch_ = std::make_unique<FolderWatch>(EventsFile(0).parent_path(), [this] { loop_.Post([this] { ReadEventsSoon(); }); });
}

void Server::ReadEventsSoon() {
    // A file put in its place is told of three times.
    constexpr auto kGather = std::chrono::milliseconds(20);
    if (std::exchange(isReadingSoon_, true)) return;
    loop_.After(kGather, [this] {
        isReadingSoon_ = false;
        ReadEvents();
    });
}

void Server::ReadEvents() {
    bool isChanged = false, isMissed = false;
    for (auto& [id, session] : sessions_) {
        auto text = ReadText(EventsFile(id));
        // Being put in its place at this moment: nothing would tell of it again.
        if (const DWORD error = text ? ERROR_SUCCESS : GetLastError(); error != ERROR_SUCCESS && error != ERROR_FILE_NOT_FOUND) isMissed = true;
        if (!text || text == session->lastEvent) continue;
        const auto record = ParseJson(*text);
        session->lastEvent = std::move(*text);
        if (!record || !record->is_object()) continue;
        std::string agent, event;
        double at = 0;
        try {
            record->at("agent").get_to(agent);
            record->at("event").get_to(event);
            record->at("at").get_to(at);
        } catch (const std::exception&) {
            continue;
        }
        // Its hooks are heard; in a shell, the agent typed in it.
        if (HooksHeard(*session, agent)) isChanged = true;
        const Json input = record->value("input", Json::object());
        // Antigravity's own list says so only later.
        if (agent == "agy" && session->info.AgentId() == agent && input.is_object() && input.value("conversationId", Json()).is_string())
            session->info.conversationId = input["conversationId"].get<std::string>();
        hooks::Change change = agent == "claude" ? session->claudeTurn.ChangeOf(event, input, session->info.state, at) : hooks::ChangeOf(agent, event, input, at);
        if (!change.isNew) continue;
        SessionInfo& info = session->info;
        // Still working is working since it began.
        if (change.state && change.state->kind == AgentState::Kind::Working && info.state && info.state->kind == AgentState::Kind::Working) change.state->since = info.state->since;
        const auto note = hooks::Note(info.agent, false);
        if (change.state == info.state && note == info.stateNote) continue;
        // Done anew: unseen until a device shows it. Any other state takes that back.
        if (!change.state || change.state->kind != AgentState::Kind::Done) info.unseen.reset();
        else if (change.state != info.state) info.unseen = true;
        info.state = std::move(change.state);
        info.stateNote = note;
        isChanged = true;
    }
    if (isMissed) loop_.After(kReadAgain, [this] { ReadEvents(); });
    if (isChanged) BroadcastSessions();
}

bool Server::HooksHeard(Session& session, const std::string& agent) {
    SessionInfo& info = session.info;
    if (!info.agent && !info.typedAgent) {
        if (!AgentOfCommand(agent)) return false;
        TypedAgentFound(session, agent);
    }
    if (info.link && info.link->hooks == true) return false;
    info.link = AgentLink{true};
    return true;
}

void Server::TypedAgentFound(Session& session, const std::string& agent) {
    session.info.typedAgent = agent;
    session.info.link = AgentLink{};
    session.firstPrompt = {};
    session.firstPromptAt.reset();
}

void Server::TypedAgentEnded(Session& session) {
    // A shell again, with nothing of the agent's.
    SessionInfo& info = session.info;
    info.typedAgent.reset();
    info.link.reset();
    info.state.reset();
    info.unseen.reset();
    info.summary.reset();
    info.usage.reset();
    info.conversationId.reset();
}

bool Server::LookAtLinks() {
    bool isChanged = false;
    for (auto& [id, session] : sessions_) {
        auto& link = session->info.link;
        if (!link || link->hooks || !session->firstPromptAt || Now() - *session->firstPromptAt < LinkGrace()) continue;
        link->hooks = false;
        isChanged = true;
    }
    return isChanged;
}

void Server::Typed(Session& session, ByteView input) {
    SessionInfo& info = session.info;
    if (info.link && !info.link->hooks && !session.firstPromptAt && session.firstPrompt.Submits(input)) session.firstPromptAt = Now();
    // It may have stopped the turn, and not every agent says so.
    if (info.state && info.state->kind == AgentState::Kind::Working && hooks::MayStopATurn(input)) StateIsNotKnown(session);
}

void Server::StateIsNotKnown(Session& session) {
    session.info.state.reset();
    session.info.unseen.reset();
    BroadcastSessions();
}

void Server::LookAtStatusLines() {
    for (auto& [id, session] : sessions_) {
        if (session->info.AgentId() != "claude") continue;
        const auto said = ReadText(status_line::FailureFile(UsageFile(id)));
        if (said && !session->isUsageFailureSaid) Report(PartFailure::Make("statusLine", session->info.DisplayName(), "Its usage band keeps the figures it had. " + Trim(*said)));
        session->isUsageFailureSaid = said.has_value();
    }
}

void Server::LookAtRecords() {
    if (isReadingRecords_) return;
    std::vector<AgentRecords::Running> running;
    for (const auto& [id, session] : sessions_)
        if (session->info.agent) running.push_back({id, *session->info.agent, session->info.cwd, session->info.createdAt, session->info.conversationId, UsageFile(id)});
    if (running.empty()) return;
    isReadingRecords_ = true;
    work_.Post([this, running] {
        if (!records_) records_ = std::make_unique<AgentRecords>(AgentFolders::OfUser());
        std::map<SessionId, AgentRecords::Found> found;
        try {
            found = records_->Look(running);
        } catch (const std::exception& error) {
            // A folder that goes while it is read; looked at again soon.
            Log(std::string("the agents' records could not be read: ") + error.what());
        }
        loop_.Post([this, found = std::move(found)] {
            isReadingRecords_ = false;
            bool isChanged = false;
            for (const auto& [id, one] : found) {
                Session* session = FindSession(id);
                if (!session) continue;
                SessionInfo& info = session->info;
                const auto before = std::tuple(info.summary, info.conversationId, info.usage);
                if (one.title) {
                    info.summary = one.title;
                    session->isNamedByRecord = true;
                }
                if (one.conversation) info.conversationId = one.conversation;
                // A look that found nothing keeps what was known.
                if (one.usage) {
                    const SessionUsage known = info.usage.value_or(SessionUsage{});
                    info.usage = one.usage;
                    if (!info.usage->contextTokens) info.usage->contextTokens = known.contextTokens;
                    if (!info.usage->contextWindow) info.usage->contextWindow = known.contextWindow;
                    if (!info.usage->effort) info.usage->effort = known.effort;
                }
                if (before != std::tuple(info.summary, info.conversationId, info.usage)) isChanged = true;
            }
            if (isChanged) BroadcastSessions();
        });
    });
}

std::set<std::string> Server::AgentsRunning() const {
    std::set<std::string> agents;
    for (const auto& [id, session] : sessions_)
        if (const std::string agent = session->info.AgentId(); !agent.empty()) agents.insert(agent);
    return agents;
}

// ---- Answering

void Server::Answer(Client& client, SessionId id, const AgentState& state, const std::string& text) {
    constexpr const char* kMovedOn = "The agent has moved on since: the reply was not sent.";
    Session* session = FindSession(id);
    // Only while the agent still asks what the reply answers: one that comes later is not typed into
    // what it asks next.
    if (!session || session->info.state != state) return SendError(client, kMovedOn);
    const std::string named = session->info.AgentId();
    const auto agent = named.empty() ? std::nullopt : std::optional(named);
    const auto choice = permission::Picked(text, state);
    // What its screen shows, and whether its program takes a paste, is known where the screen is kept.
    session->WithMirror([this, client = client.id, id, state, text, agent, choice](ScreenMirror& mirror) {
        const bool isShown = !choice || answer::IsShown(state.question, agent, mirror.Text());
        const auto steps = answer::Steps(agent, state, text, mirror.TakesPaste());
        loop_.Post([this, client, id, state, isShown, steps, choice] {
            Session* session = FindSession(id);
            Client* asker = Find(client);
            if (!session || session->info.state != state || !isShown) {
                if (asker) SendError(*asker, isShown ? kMovedOn : permission::kNotShown);
                return;
            }
            TellHandled(notices_.Handle(id, state, "answered", Now()));
            for (size_t index = 0; index < steps.size(); ++index)
                loop_.After(kBetweenSteps * index, [this, id, step = steps[index]] {
                    if (Session* session = FindSession(id)) session->pty->Write(AsBytes(step));
                });
            // A refusal stops the turn, which not every agent says.
            if (choice == permission::kDeny) StateIsNotKnown(*session);
        });
    });
}

// ---- Setting them up

void Server::TellAgentSetup(std::optional<ClientId> to) {
    setupAsked_.push_back(to);
    if (setupAsked_.size() > 1) return;
    setups_.Post([this] {
        if (!setup_) setup_ = std::make_unique<AgentSetup>(stopping_.Get());
        AgentSetupReport report = setup_->Report();
        loop_.Post([this, report = std::move(report)]() mutable {
            report.busy.assign(settingUp_.begin(), settingUp_.end());
            setupReport_ = std::move(report);
            const auto asked = std::exchange(setupAsked_, {});
            if (std::find(asked.begin(), asked.end(), std::nullopt) != asked.end()) return Broadcast(Message::Of("agentSetup", *setupReport_));
            for (const auto& to : asked)
                if (Client* client = Find(*to)) Send(*client, Message::Of("agentSetup", *setupReport_));
        });
    });
}

void Server::RunAgentSetup(const std::optional<std::string>& agent, bool isRemoving) {
    std::vector<std::string> agents;
    if (agent) {
        agents.push_back(*agent);
    } else {
        for (const char* one : {"claude", "codex", "copilot", "agy"}) {
            const auto& known = setupReport_ ? setupReport_->agents : std::vector<AgentSetupState>{};
            const auto found = std::find_if(known.begin(), known.end(), [&](const AgentSetupState& state) { return state.agent == one; });
            if (found == known.end() || found->isInstalled) agents.push_back(one);
        }
    }
    settingUp_.insert(agents.begin(), agents.end());
    if (setupReport_) {
        setupReport_->busy.assign(settingUp_.begin(), settingUp_.end());
        Broadcast(Message::Of("agentSetup", *setupReport_));
    }
    setups_.Post([this, agents, isRemoving] {
        if (!setup_) setup_ = std::make_unique<AgentSetup>(stopping_.Get());
        for (const std::string& one : agents) {
            if (WaitForSingleObject(stopping_.Get(), 0) == WAIT_OBJECT_0) return;
            if (isRemoving) setup_->Remove(one);
            else setup_->Install(one);
        }
        loop_.Post([this, agents] {
            for (const std::string& one : agents) settingUp_.erase(one);
            TellAgentSetup(std::nullopt);
        });
    });
}

}
