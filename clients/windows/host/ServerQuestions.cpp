#include "AgentAnswer.h"
#include "Server.h"

// Answering an agent, and following which of the questions it asked together its terminal shows. As
// clients/Sources/AgentTermHost/Server/HostServer+Questions.swift.

namespace agentterm {

namespace {

/// Between a step typed into an agent and the next.
constexpr auto kBetweenSteps = std::chrono::milliseconds(150);
/// How long what a terminal shows is given to settle before it is read.
constexpr auto kQuestionsSettle = std::chrono::milliseconds(250);
/// How long after one look for an agent's form the next is.
constexpr auto kBetweenLooks = std::chrono::milliseconds(300);
/// How long after its last key a question may still be told as the one that is asked.
constexpr auto kAnswerSettles = std::chrono::seconds(1);

std::optional<std::string> AgentOf(const SessionInfo& info) {
    const std::string agent = info.AgentId();
    return agent.empty() ? std::nullopt : std::optional(agent);
}

/// An answer to this question is being typed: a second one, from another device or a second touch,
/// would go into what the agent asks next.
bool IsTaking(const Session& session, const AgentState& state) { return session.taken && session.taken->state == state && Now() < session.taken->until; }

}

void Server::Answer(Client& client, SessionId id, const AgentState& named, const std::string& text, const std::vector<std::string>& picked, int looks) {
    constexpr const char* kMovedOn = "The agent has moved on since: the reply was not sent.";
    Session* session = FindSession(id);
    // Only while the agent still asks what the reply answers: one that comes later is not typed into
    // what it asks next.
    if (!session || !session->info.state || !session->info.state->IsNamedBy(named) || IsTaking(*session, *session->info.state)) return SendError(client, kMovedOn);
    const AgentState state = *session->info.state;
    const auto agent = AgentOf(session->info);
    const auto choice = permission::Picked(text, state);
    // What its screen shows, and whether its program takes a paste, is known where the screen is kept,
    // after what it wrote before.
    session->WithMirror([this, client = client.id, id, state, text, picked, looks, agent, choice](ScreenMirror& mirror) {
        const std::string screen = mirror.Text();
        const bool isShown = !choice || answer::IsShown(state.question, agent, screen);
        const auto steps = isShown ? answer::Steps(agent, state, text, mirror.TakesPaste(), picked, screen) : std::nullopt;
        loop_.Post([this, client, id, state, text, picked, looks, steps, choice] {
            Session* session = FindSession(id);
            Client* asker = Find(client);
            if (!session || session->info.state != state || (steps && IsTaking(*session, state))) {
                if (asker) SendError(*asker, kMovedOn);
                return;
            }
            if (!steps) {
                if (!asker) return;
                if (choice || looks <= 1) return SendError(*asker, permission::kNotShown);
                return loop_.After(kBetweenLooks, [this, client, id, state, text, picked, looks] {
                    if (Client* asker = Find(client)) Answer(*asker, id, state, text, picked, looks - 1);
                });
            }
            TellHandled(notices_.Handle(id, state, "answered", Now()));
            // A permission of a subagent's may be answered while they wait.
            if (state.kind == AgentState::Kind::Asking) {
                session->taken = Session::Taken{state, Now() + std::chrono::duration<double>(kBetweenSteps * int(steps->size()) + kAnswerSettles).count()};
                if (auto& asked = session->asked) {
                    asked->answered.insert(asked->index);
                    asked->isToBeSubmitted = asked->IsAtLast();
                }
            }
            for (size_t index = 0; index < steps->size(); ++index)
                loop_.After(kBetweenSteps * index, [this, id, step = (*steps)[index]] {
                    if (Session* session = FindSession(id)) session->pty->Write(AsBytes(step));
                });
            // A refusal stops the turn, which not every agent says.
            if (choice == permission::kDeny) StateIsNotKnown(*session);
        });
    });
}

void Server::LookAtQuestionsSoon(Session& session) {
    if (std::exchange(session.isLookingAtQuestions, true)) return;
    loop_.After(kQuestionsSettle, [this, id = session.info.id] {
        Session* session = FindSession(id);
        if (!session) return;
        // Before the screen is read: what the session writes after that asks for another look.
        session->isLookingAtQuestions = false;
        session->WithMirror([this, id](ScreenMirror& mirror) {
            loop_.Post([this, id, screen = mirror.Text()] {
                if (Session* session = FindSession(id)) QuestionShown(*session, screen);
            });
        });
    });
}

void Server::QuestionShown(Session& session, const std::string& screen) {
    auto& asked = session.asked;
    // Something else of it may wait before them: a subagent's permission.
    if (!asked || session.info.state != AgentState::Asking(asked->Current())) return;
    const auto shown = asked->ShownOn(screen, AgentOf(session.info));
    if (shown.kind == AskedQuestions::Shown::Kind::Submit) {
        // Not with one that was passed over in the terminal: the user ends it there.
        if (!asked->isToBeSubmitted || !asked->IsComplete(screen)) return;
        asked->isToBeSubmitted = false;
        session.pty->Write(AsBytes("\r"));
    } else if (shown.kind == AskedQuestions::Shown::Kind::Question && shown.index != asked->index) {
        asked->index = shown.index;
        asked->isToBeSubmitted = false;
        session.info.state = AgentState::Asking(asked->Current());
        BroadcastSessions();
    }
}

}
