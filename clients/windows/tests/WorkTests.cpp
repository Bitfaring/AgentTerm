#include <windows.h>

#include <filesystem>
#include <fstream>

#include "AgentHooks.h"
#include "AgentWork.h"
#include "AwakeKeeper.h"
#include "ClaudeTurn.h"
#include "Files.h"
#include "HookEvents.h"
#include "NoticeCenter.h"
#include "Programs.h"
#include "Protocol.h"
#include "PushCenter.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;

// What an agent is at while it works, and why its turn ended early: the cases of
// clients/Tests/AgentTermHostTests/Agents/AgentWorkTests.swift, recorded with Claude Code 2.1.358, Codex
// 0.180.0 and Copilot CLI 1.0.129.

namespace {

using Told = std::pair<std::string, std::string>;
using Words = std::vector<std::string>;

/// What is told after each event, in words: empty for nothing.
Words WordsOf(const std::string& agent, const std::vector<Told>& events, const AgentState& state = AgentState::Working(1)) {
    hooks::AgentWork work;
    Words all;
    for (const auto& [event, json] : events) {
        work.Take(agent, event, Json::parse(json));
        const auto activity = work.ActivityIn(state);
        all.push_back(activity ? activity->Words() : std::string());
    }
    return all;
}

Told Uses(const char* tool) { return {"PreToolUse", R"({"tool_name":")" + std::string(tool) + R"("})"}; }
Told CopilotUses(const char* tool) { return {"preToolUse", R"({"toolName":")" + std::string(tool) + R"("})"}; }

hooks::Change Change(const char* agent, const char* event, const char* input = "{}") { return hooks::ChangeOf(agent, event, Json::parse(input), 5); }

SessionInfo SessionIn(const AgentState& state) {
    SessionInfo info;
    info.id = 1, info.title = "one", info.cwd = "C:/", info.agent = "claude", info.state = state;
    return info;
}

/// A folder of the test's own, gone with it.
struct Folder {
    std::filesystem::path path = std::filesystem::temp_directory_path() / ("agentterm-work-" + std::to_string(GetCurrentProcessId()));
    Folder() { std::filesystem::remove_all(path), std::filesystem::create_directories(path); }
    ~Folder() {
        std::error_code ignored;
        std::filesystem::remove_all(path, ignored);
    }
    size_t Count() const { return size_t(std::distance(std::filesystem::directory_iterator(path), std::filesystem::directory_iterator())); }
};

/// A file held open as another program does, which shares it only so far.
OwnedHandle Hold(const std::filesystem::path& file, DWORD shared) {
    // What looks for viruses may have a new file open for a moment.
    for (int attempt = 0;; ++attempt) {
        OwnedHandle held(CreateFileW(file.c_str(), GENERIC_READ, shared, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
        if (held || attempt == 100) return held;
        Sleep(20);
    }
}

/// The names of the events, in the order they are read.
Words EventsIn(const hooks::HookEvents::Taken& taken) {
    Words names;
    for (const auto& [id, text] : taken.events) names.push_back(std::to_string(id) + " " + Json::parse(text)["event"].get<std::string>());
    return names;
}

}

// WORK-1
TEST(WhatEachAgentIsAt) {
    CHECK((WordsOf("claude", {{"UserPromptSubmit", "{}"}, Uses("Bash"), {"PostToolUse", R"({"tool_name":"Bash"})"}, Uses("Read"), {"PostToolUse", R"({"tool_name":"Read"})"}, Uses("Edit"), Uses("Grep"), Uses("WebFetch"),
                                 {"PostToolUseFailure", R"({"tool_name":"WebFetch"})"}, Uses("mcp__db__query")}) ==
        Words{"", "running a command", "", "reading files", "reading files", "editing files", "searching", "using the web", "", ""}));
    CHECK((WordsOf("codex", {Uses("Bash"), Uses("apply_patch"), Uses("collaborationwait_agent")}) == Words{"running a command", "editing files", ""}));
    CHECK((WordsOf("copilot", {CopilotUses("bash"), CopilotUses("view"), CopilotUses("edit"), CopilotUses("grep"), CopilotUses("powershell")}) == Words{"running a command", "reading files", "editing files", "searching", "running a command"}));
    // In another form than it was, and where it does not work.
    CHECK((WordsOf("claude", {Uses("Bash"), {"PreToolUse", R"({"tool_name":7})"}, {"Stop", "[]"}}) == Words{"running a command", "", ""}));
    CHECK((WordsOf("claude", {Uses("Bash")}, AgentState::Permission({"ls", {}})) == Words{""}));
    CHECK(Change("claude", "PostToolUseFailure").state == AgentState::Working(5));
    CHECK(!Change("claude", "PostToolUseFailure", R"({"is_interrupt":true})").isNew);
}

// WORK-2
TEST(SubagentsAreCounted) {
    const std::string one = R"("agent_id":"a1","agent_type":"general-purpose")", two = R"("agent_id":"a2","agent_type":"Explore")";
    CHECK((WordsOf("claude", {Uses("Agent"), {"SubagentStart", "{" + one + "}"}, {"SubagentStart", "{" + two + "}"}, {"PreToolUse", "{" + one + R"(,"tool_name":"Bash"})"}, Uses("Read"),
                                 {"PreToolUse", R"({"agent_id":"helper","agent_type":"","tool_name":"Bash"})"}, {"SubagentStop", R"({"agent_id":"helper","agent_type":""})"}, {"SubagentStop", "{" + one + "}"}, {"Stop", R"({"background_tasks":[{"id":"a2","type":"subagent"}]})"}, {"SubagentStop", "{" + two + "}"}}) ==
        Words{"", "1 subagent", "2 subagents", "2 subagents", "reading files · 2 subagents", "reading files · 2 subagents", "reading files · 2 subagents", "reading files · 1 subagent", "1 subagent", ""}));
    const std::string copilot = R"("agentId":"c1","agentType":"general-purpose")";
    CHECK((WordsOf("copilot", {{"subagentStart", "{" + copilot + "}"}, {"userPromptSubmitted", "{" + copilot + R"(,"prompt":"x"})"}, {"agentStop", "{" + copilot + "}"}, {"subagentStop", "{" + copilot + "}"}, {"postToolUse", R"({"toolName":"task"})"}}) ==
        Words{"1 subagent", "1 subagent", "1 subagent", "", ""}));
    // A subagent's end is not the turn's.
    CHECK(!Change("copilot", "agentStop", R"({"agentId":"c1"})").isNew);
    CHECK(Change("copilot", "agentStop").state == AgentState::Done(std::nullopt));
}

// WORK-3
TEST(CompactingIsSaid) {
    const char* const manual = R"({"trigger":"manual"})";
    const char* const itself = R"({"trigger":"auto"})";
    for (const char* agent : {"claude", "codex"}) {
        CHECK((WordsOf(agent, {{"PreCompact", manual}, {"PostCompact", manual}}, AgentState::Done("Hi.")) == Words{"compacting", ""}));
        CHECK(!Change(agent, "PreCompact", manual).isNew && !Change(agent, "PostCompact", manual).isNew);
        CHECK(Change(agent, "PreCompact", itself).state == AgentState::Working(5));
    }
    // Copilot CLI does not say when it has.
    CHECK((WordsOf("copilot", {{"preCompact", manual}}, AgentState::Done(std::nullopt)) == Words{""}));
    CHECK((WordsOf("copilot", {{"preCompact", itself}, CopilotUses("view")}) == Words{"compacting", "reading files"}));

    SessionInfo session = SessionIn(AgentState::Done("Hi."));
    session.activity = AgentActivity{AgentActivity::kCompacting, std::nullopt};
    CHECK_EQUAL(session.Help(), "Compacting");
    CHECK(session.Mark() == AgentMark::Working);
    session.state = AgentState::Permission({"ls", {}});
    CHECK_EQUAL(session.Help(), "Waiting for permission: ls");
    CHECK(session.Mark() == AgentMark::Permission);
}

// WORK-3: no hook says that Escape ended it. What goes on beside it does so still.
TEST(EscapeEndsTheMarkOfCompacting) {
    hooks::AgentWork work;
    work.Take("claude", "SubagentStart", Json{{"agent_id", "a1"}, {"agent_type", "Explore"}});
    CHECK(!work.StopCompacting());
    work.Take("claude", "PreCompact", Json{{"trigger", "manual"}});
    CHECK(work.ActivityIn(AgentState::Done("Hi.")).has_value());
    CHECK(work.StopCompacting() && !work.StopCompacting());
    CHECK(!work.ActivityIn(AgentState::Done("Hi.")));
    CHECK((work.ActivityIn(AgentState::Working(5)) == AgentActivity{std::nullopt, 1}));
}

// WORK-3
TEST(AnAgentThatCompactsIsBusy) {
    SessionInfo session;
    session.agent = "claude";
    session.state = AgentState::Done("Hi.");
    KeepAwakeOptions working;
    working.onlyWhileWorking = true;
    CHECK(!session.IsBusy() && !AwakeKeeper::IsNeeded({session}, working) && AwakeKeeper::IsNeeded({session}, {}));
    session.activity = AgentActivity{AgentActivity::kCompacting, std::nullopt};
    CHECK(session.IsBusy() && AwakeKeeper::IsNeeded({session}, working));
    session.activity.reset();
    session.state = AgentState::Working(5);
    CHECK(session.IsBusy() && AwakeKeeper::IsNeeded({session}, working));
    CHECK(!AwakeKeeper::IsNeeded({}, {}));
}

// WORK-4
TEST(ATurnThatEndedEarlySaysWhy) {
    for (const auto& [error, why] : std::vector<std::pair<std::string, std::string>>{{"rate_limit", "limit"}, {"billing_error", "limit"}, {"authentication_failed", "signIn"}, {"server_error", "error"}, {"something_new", "error"}})
        CHECK(Change("claude", "StopFailure", (R"({"error":")" + error + R"(","last_assistant_message":"API Error"})").c_str()).state == AgentState::Done("API Error", why));
    const AgentState interrupted = AgentState::Done(std::nullopt, agent_stop::kInterrupted), limit = AgentState::Done("API Error", agent_stop::kLimit);
    for (const char* agent : {"claude", "codex"}) CHECK(Change(agent, "Interrupt").state == interrupted);

    AgentNotice notice{.id = 1, .session = 1, .name = "one", .folder = "C:/", .state = limit};
    CHECK_EQUAL(notice.Why(), "stopped: limit reached");
    CHECK(notice.TakesReply());
    notice.state = AgentState::Done("x", agent_stop::kSignIn);
    CHECK(!notice.TakesReply());
    CHECK_EQUAL(notice.Why(), "stopped: sign-in needed");
    notice.state.stopped = "one to come";
    CHECK_EQUAL(notice.Why(), "stopped by an error");
    CHECK_EQUAL(limit.Help(), "Stopped: limit reached: API Error");
    CHECK_EQUAL(interrupted.Help(), "Interrupted");
    CHECK(limit.Mark() == AgentMark::Stopped && interrupted.Mark() == AgentMark::Interrupted && AgentState::Done("x").Mark() == AgentMark::Done);
    // Not read aloud as what it said.
    CHECK(limit.Answer().empty() && AgentState::Done("x").Answer() == "x");

    // An earlier app knows it as done, and its answer names it so.
    CHECK(limit.IsNamedBy(AgentState::Done("API Error")) && limit.IsNamedBy(limit) && !limit.IsNamedBy(AgentState::Done("x")));
    CHECK(!AgentState::Done("API Error").IsNamedBy(limit));
    CHECK_EQUAL(Dump(Json(limit)), R"({"done":{"said":"API Error","stopped":"limit"}})");
    CHECK(Json(limit).get<AgentState>() == limit);
    // docs/contract/bytes.json
    CHECK_EQUAL(push_notice::Digest(limit), "df3093be7eae173b6025e21e3d1ca482");
    CHECK_EQUAL(push_notice::Digest(limit), push_notice::Digest(AgentState::Done("API Error")));
    CHECK(push_notice::Of({.id = 1, .session = 1, .name = "one", .folder = "C:/", .state = limit})["state"]["done"]["stopped"] == "limit");
}

TEST(WhoStoppedATurnIsNotToldOfIt) {
    const Folder folder;
    NoticeCenter notices(folder.path / "notices.json");
    CHECK(notices.Look({SessionIn(AgentState::Done(std::nullopt, agent_stop::kInterrupted))}, 1).made.empty());
    CHECK_EQUAL(notices.Look({SessionIn(AgentState::Done("API Error", agent_stop::kLimit))}, 2).made.size(), 1u);

    // In the Live Activity an agent that ended early failed.
    SessionInfo stopped = SessionIn(AgentState::Done("API Error", agent_stop::kLimit)), done = SessionIn(AgentState::Done("ok"));
    stopped.unseen = done.unseen = true;
    const auto status = AgentsStatus::Of({stopped, done}, {});
    CHECK(status.failed == 1 && status.done == 1 && status.doneNames.size() == 1);
    stopped.unseen.reset();
    CHECK_EQUAL(AgentsStatus::Of({stopped}, {}).failed, 0);
}

TEST(WhatAnAgentIsAtIsWrittenAsSwiftReadsIt) {
    SessionInfo session = SessionIn(AgentState::Working(1));
    CHECK(!Json(session).contains("activity"));
    session.activity = AgentActivity{AgentActivity::kCommand, 2};
    CHECK_EQUAL(Dump(Json(session)["activity"]), R"({"kind":"command","subagents":2})");
    CHECK(Json(session).get<SessionInfo>() == session);
    CHECK(session.Help().starts_with("Running a command · 2 subagents\nWorking since "));
    CHECK(session.Mark() == AgentMark::Working);
    // One to come says nothing here; its subagents still do.
    CHECK_EQUAL((AgentActivity{"dreaming", 1}.Words()), "1 subagent");
    session.activity = AgentActivity{"dreaming", std::nullopt};
    CHECK(session.Help().starts_with("Working since "));
}

TEST(NothingWaitsAfterAnEnd) {
    hooks::ClaudeTurn turn;
    const auto working = AgentState::Working(1);
    const auto asked = turn.ChangeOf("PermissionRequest", Json::parse(R"({"agent_id":"a1","tool_name":"Bash","tool_input":{"command":"ls"}})"), working, 1);
    CHECK(asked.state && asked.state->IsWaiting());
    CHECK(turn.ChangeOf("Interrupt", Json::object(), asked.state, 1).state == AgentState::Done(std::nullopt, agent_stop::kInterrupted));
    // Not by the prompt, which would clear it itself.
    CHECK(turn.ChangeOf("PostToolUse", Json::object(), asked.state, 2).state == AgentState::Working(2));
    // A tool that failed has no `PostToolUse`: it was allowed all the same.
    const auto own = turn.ChangeOf("PermissionRequest", Json::parse(R"({"tool_name":"Bash","tool_input":{"command":"ls"}})"), working, 1);
    CHECK(turn.ChangeOf("PostToolUseFailure", Json::parse(R"({"tool_name":"Bash"})"), own.state, 3).state == AgentState::Working(3));
}

// WORK-5, for the files
TEST(EveryEventIsAFileOfItsOwn) {
    const Folder folder;
    hooks::HookEvents events(folder.path);
    // Saved in another order than they began, as when two hooks run at once.
    for (const auto& [event, at] : std::vector<std::pair<std::string, double>>{{"PostToolUse", 1000.002}, {"PreToolUse", 999.9}, {"Stop", 1000.1}}) CHECK(hooks::Save("{}", "claude", event, events.FileOf(3), at));
    CHECK(hooks::Save(R"({"a":1})", "codex", "Stop", events.FileOf(12), 1));
    CHECK_EQUAL(folder.Count(), 4u);
    // One that is still being written, and what is none of a hook's.
    for (const char* other : {"session-3.events.000000001000050-7.7", "session-3.events", "session-x.events.1-1", "session-.events.1-1", "session-3.json", "session-99999999999.events.1-1"}) CHECK(WriteText(folder.path / other, "{}"));
    const auto taken = events.TakeAll();
    CHECK(!taken.isMissed);
    CHECK((EventsIn(taken) == Words{"12 Stop", "3 PreToolUse", "3 PostToolUse", "3 Stop"}));
    if (taken.events.empty()) return;
    const Json first = Json::parse(taken.events.front().second);
    CHECK(first["agent"] == "codex" && first["at"] == 1.0 && first["input"]["a"] == 1);
    // Each once, and none is left.
    CHECK(events.TakeAll().events.empty());
    CHECK_EQUAL(folder.Count(), 6u);
}

TEST(AnEventThatCannotBeReadYetIsNotLost) {
    const Folder folder;
    hooks::HookEvents events(folder.path);
    CHECK(hooks::Save("{}", "claude", "PreToolUse", events.FileOf(3), 1));
    const auto first = std::filesystem::directory_iterator(folder.path)->path();
    CHECK(hooks::Save("{}", "claude", "Stop", events.FileOf(3), 2));
    CHECK(hooks::Save("{}", "claude", "Stop", events.FileOf(4), 2));
    {
        // Another program has it open, and lets nobody else.
        const OwnedHandle held = Hold(first, 0);
        CHECK(held);
        const auto taken = events.TakeAll();
        // What came after it waits for it; another session's does not.
        CHECK(taken.isMissed && (EventsIn(taken) == Words{"4 Stop"}));
    }
    CHECK((EventsIn(events.TakeAll()) == Words{"3 PreToolUse", "3 Stop"}));
    // Read, and not to be deleted yet: not read again.
    CHECK(hooks::Save("{}", "claude", "Stop", events.FileOf(3), 3));
    {
        const OwnedHandle held = Hold(std::filesystem::directory_iterator(folder.path)->path(), FILE_SHARE_READ);
        CHECK(held);
        CHECK_EQUAL(events.TakeAll().events.size(), 1u);
        CHECK_EQUAL(folder.Count(), 1u);
        CHECK(events.TakeAll().events.empty());
    }
    CHECK(events.TakeAll().events.empty());
    CHECK_EQUAL(folder.Count(), 0u);
}

/// A host from before 2.0 that runs on after an update reads the latest event in the very file it named.
TEST(AnEarlierHostFindsTheLatestEvent) {
    const Folder folder;
    const auto file = folder.path / "session-3.json";
    for (const char* event : {"PreToolUse", "Stop"}) CHECK(hooks::Save("{}", "claude", event, file, 1));
    CHECK_EQUAL(folder.Count(), 1u);
    CHECK_EQUAL(Json::parse(ReadText(file).value_or("{}")).value("event", ""), "Stop");
}
