#include <windows.h>

#include <filesystem>
#include <fstream>

#include "AgentAnswer.h"
#include "AgentHooks.h"
#include "ClaudeTurn.h"
#include "AgentRecords.h"
#include "AgentSetup.h"
#include "Channel.h"
#include "Files.h"
#include "PushCenter.h"
#include "StatusLine.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;

namespace {

const std::string kTool = "C:/Apps/AgentTerm/agenttermd-cli.exe";

std::optional<AgentState> StateAfter(const char* agent, const char* event, const char* input) {
    const auto change = hooks::ChangeOf(agent, event, Json::parse(input), 5);
    CHECK(change.isNew);
    return change.state;
}

std::string ClaudeScreen(const std::string& command, const std::string& below = " ❯ 1. Yes\n   2. Yes, and switch to auto mode\n   3. No\n\n tab to amend · esc to cancel\n") {
    return "● Bash(…)\n╌╌╌╌╌╌╌╌╌╌\n " + command + "\n╌╌╌╌╌╌╌╌╌╌\n\n Do you want to proceed?\n" + below;
}

}

TEST(HooksSayWhatAnAgentDoes) {
    CHECK(StateAfter("claude", "UserPromptSubmit", "{}") == AgentState::Working(5));
    CHECK(StateAfter("claude", "PermissionRequest", R"({"tool_name":"Bash","tool_input":{"command":"npm test"}})") == AgentState::Permission({"npm test", {"Allow", "Deny"}}));
    // Of an edit the hook does not say all it would do: opened to be allowed.
    CHECK(StateAfter("claude", "PermissionRequest", R"({"tool_name":"Edit","tool_input":{"file_path":"C:\\a.txt"}})") == AgentState::Permission({"C:\\a.txt", {}}));
    CHECK(StateAfter("claude", "PreToolUse", R"({"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?","options":[{"label":"A"},{"label":"B"}]}]}})") == AgentState::Asking({"Which?", {"A", "B"}}));
    CHECK(StateAfter("claude", "Notification", R"({"notification_type":"elicitation_dialog","message":"Name?"})") == AgentState::Asking({"Name?", {}}));
    CHECK(!hooks::ChangeOf("claude", "Notification", Json::parse(R"({"notification_type":"idle_prompt"})"), 5).isNew);
    CHECK(StateAfter("claude", "Stop", R"({"last_assistant_message":"All pass."})") == AgentState::Done("All pass."));
    CHECK(StateAfter("codex", "PermissionRequest", R"({"tool_name":"Bash","tool_input":{"command":"git push","description":"Send it"}})") == AgentState::Permission({"Send it\n$ git push", {"Allow", "Deny"}}));
    CHECK(StateAfter("codex", "Interrupt", "{}") == AgentState::Done(std::nullopt, agent_stop::kInterrupted));
    CHECK(StateAfter("copilot", "permissionRequest", R"({"toolName":"powershell","toolInput":{"command":"npm test"}})") == AgentState::Permission({"npm test", {}}));
    CHECK(StateAfter("copilot", "preToolUse", R"({"toolName":"powershell"})") == AgentState::Working(5));
    CHECK(StateAfter("copilot", "preToolUse", R"({"toolName":"ask_user","toolArgs":{"message":"Which?","requestedSchema":{"properties":{"a":{"enum":["A","B"]}}}}})") == AgentState::Asking({"Which?", {"A", "B"}}));
    CHECK(StateAfter("copilot", "agentStop", "{}") == AgentState::Done(std::nullopt));
    CHECK(!StateAfter("agy", "PreToolUse", R"({"toolCall":{"name":"run_command"}})"));
    CHECK(StateAfter("agy", "PreToolUse", R"({"toolCall":{"name":"ask_question","args":{"questions":[{"question":"Which?","options":["A","B"]}]}}})") == AgentState::Asking({"Which?", {"A", "B"}}));
    CHECK(StateAfter("agy", "Stop", R"({"fullyIdle":true})") == AgentState::Done(std::nullopt));
    CHECK(!hooks::ChangeOf("agy", "Stop", Json::parse(R"({"fullyIdle":false})"), 5).isNew);
    CHECK_EQUAL(hooks::Reply("agy", "PreToolUse"), R"({"decision":"allow"})");
    CHECK(hooks::Reply("agy", "Stop") == "{}" && hooks::Reply("claude", "PreToolUse").empty());
    // In another form than it was: nothing is said rather than nothing goes on.
    CHECK(StateAfter("claude", "Stop", R"({"last_assistant_message":7})") == AgentState::Done(std::nullopt));
    CHECK(StateAfter("claude", "PermissionRequest", "[]") == AgentState::Permission({"a tool", {}}));
    CHECK(!hooks::ChangeOf("claude", "SessionStart", Json::object(), 5).isNew);
}

TEST(AFirstPromptIsSeen) {
    hooks::FirstPrompt typed;
    CHECK(!typed.Submits(AsBytes("\r")) && !typed.Submits(AsBytes("ab\x7f\x7f\r")) && !typed.Submits(AsBytes("\x1b[A\x1b[B")));
    CHECK(typed.Submits(AsBytes("hi\r")));
    hooks::FirstPrompt pasted;
    CHECK(!pasted.Submits(AsBytes("\x1b[200~two\rlines\x1b[201~")));
    CHECK(pasted.Submits(AsBytes("\r")));
    CHECK(hooks::MayStopATurn(AsBytes("\x1b")) && hooks::MayStopATurn(AsBytes("\x03")) && !hooks::MayStopATurn(AsBytes("\x1b[A")));
    // The same keys as this app sends them to a console of Windows.
    hooks::FirstPrompt recorded;
    CHECK(!recorded.Submits(AsBytes("hi\x1b[13;28;13;1;16;1_")) && !recorded.Submits(AsBytes("\x1b[13;28;13;0;0;1_")));
    CHECK(recorded.Submits(AsBytes("\x1b[13;28;13;1;0;1_")));
    CHECK(hooks::MayStopATurn(AsBytes("\x1b[27;1;27;1;0;1_")) && hooks::MayStopATurn(AsBytes("\x1b[67;46;3;1;8;1_")) && !hooks::MayStopATurn(AsBytes("\x1b[27;1;27;0;0;1_")));
}

TEST(OnlyWhatIsReadWholeIsAllowedFromAway) {
    CHECK_EQUAL(permission::Question(std::string(301, 'a')).choices.size(), 0u);
    CHECK_EQUAL(permission::Question("echo 1\n2\n3\n4\n5\n6\n7\n8").choices.size(), 2u);
    CHECK_EQUAL(permission::Question("echo 1\n2\n3\n4\n5\n6\n7\n8\n9").choices.size(), 0u);
    // One that reads other than it runs.
    CHECK_EQUAL(permission::Question("echo a\xE2\x80\xAE" "b").choices.size(), 0u);
    CHECK_EQUAL(permission::Question("echo tiếng Việt").choices.size(), 2u);
    CHECK_EQUAL(permission::CommandOf(permission::Question("rm x", "It is\nold")), "rm x");
}

TEST(AnAnswerIsTypedAsTheAgentTakesIt) {
    const auto asking = AgentState::Asking({"Which?", {"Red", "Blue"}});
    using Steps = std::vector<std::string>;
    CHECK((answer::Steps("claude", asking, "Red", false) == Steps{"\r"}));
    CHECK((answer::Steps("claude", asking, " blue ", false) == Steps{"\x1b[B", "\r"}));
    CHECK((answer::Steps("claude", asking, "Green", false) == Steps{"\x1b[B\x1b[B", "Green", "\r"}));
    CHECK((answer::Steps("codex", asking, "Blue", false) == Steps{"Blue", "\r"}));
    CHECK((answer::Steps("claude", AgentState::Done("x"), "a\nb", true) == Steps{"\x1b[200~a\rb\x1b[201~", "\r"}));
    CHECK((answer::Steps("claude", AgentState::Done("x"), "a\x1b[31mb", true) == Steps{"a[31mb", "\r"}));
    const auto permission = AgentState::Permission(permission::Question("ls"));
    CHECK((answer::Steps("codex", permission, "Allow", false) == Steps{"\r"}));
    CHECK((answer::Steps("codex", permission, "Deny", false) == Steps{"\x1b"}));
}

TEST(APermissionIsGivenOnlyToWhatIsOnScreen) {
    const auto asked = permission::Question("npm run build -- --long");
    CHECK(answer::IsShown(asked, "claude", ClaudeScreen("npm run build -- --long")));
    CHECK(answer::IsShown(asked, "claude", ClaudeScreen("npm run build\n -- --long")));
    CHECK(!answer::IsShown(asked, "claude", ClaudeScreen("npm run other")));
    CHECK(!answer::IsShown(asked, "claude", ClaudeScreen("npm run build -- --long", "   1. Yes\n ❯ 2. No\n\n tab to amend · esc to cancel\n")));
    // An earlier one, still on the screen over a prompt.
    CHECK(!answer::IsShown(asked, "claude", ClaudeScreen("npm run build -- --long") + "\n> write here\n"));
    CHECK(!answer::IsShown(asked, "agy", ClaudeScreen("npm run build -- --long")));
    const auto codex = permission::Question("git push", "Send it");
    const std::string screen = "  Would you like to run the following command?\n\n  Reason: Send it\n\n  $ git push\n\n› 1. Yes, proceed (y)\n  2. No (esc)\n\n  Press enter to confirm or esc to cancel\n";
    CHECK(answer::IsShown(codex, "codex", screen));
    CHECK(!answer::IsShown(permission::Question("git pull"), "codex", screen));
}

TEST(ClaudesSettingsKeepWhatIsTheUsers) {
    const std::string users = "{\n  \"model\": \"opus\",\n  \"hooks\": {\n    \"Stop\": [\n      {\n        \"hooks\": [\n          {\n            \"type\": \"command\",\n            \"command\": \"notify.exe\"\n          }\n        ]\n      }\n    ]\n  },\n  \"env\": {\n    \"A\": \"é\"\n  }\n}\n";
    const std::string with = AgentSetup::WithClaudeHooks(users, kTool);
    CHECK(AgentSetup::HasClaudeHooks(with, kTool) && !AgentSetup::HasClaudeHooks(users, kTool));
    CHECK(!AgentSetup::HasClaudeHooks(with, "D:/other/agenttermd-cli.exe"));
    CHECK(with.find("notify.exe") != std::string::npos);
    // Put in twice is there once, and an older place of this build's is replaced.
    CHECK_EQUAL(AgentSetup::WithClaudeHooks(with, kTool), with);
    CHECK_EQUAL(AgentSetup::WithClaudeHooks(AgentSetup::WithClaudeHooks(users, "D:/old/agenttermd-cli.exe"), kTool), with);
    // Taken out leaves the file as it was, its order too.
    CHECK_EQUAL(AgentSetup::WithoutClaudeHooks(with), users);
    CHECK_EQUAL(AgentSetup::WithoutClaudeHooks(AgentSetup::WithClaudeHooks("", kTool)), "{}\n");
    // The other build's stay.
    const std::string both = ReplaceAll(with, "\"" + std::string(channel::kSetupName) + "\"", "\"" + std::string(channel::kOtherSetupName) + "\"");
    CHECK_EQUAL(AgentSetup::WithoutClaudeHooks(both), both);
    for (const char* other : {"{ // mine\n}", "[]", R"({"hooks":[]})", R"({"hooks":{"Stop":{}}})"}) {
        bool isRefused = false;
        try {
            AgentSetup::WithClaudeHooks(other, kTool);
        } catch (const std::runtime_error&) {
            isRefused = true;
        }
        CHECK(isRefused);
    }
}

TEST(CodexsConfigurationKeepsWhatIsTheUsers) {
    for (const std::string end : {"\n", "\r\n"}) {
        const std::string users = ReplaceAll("model = \"x\"\n\n[features]\na = true\n", "\n", end);
        const std::string with = AgentSetup::WithCodexHooks(users, kTool);
        CHECK(AgentSetup::HasCodexHooks(with, kTool) && !AgentSetup::HasCodexHooks(users, kTool));
        CHECK_EQUAL(AgentSetup::WithCodexHooks(with, kTool), with);
        CHECK_EQUAL(AgentSetup::WithoutCodexHooks(with), users);
        // What Codex wrote after them, or the user, stays.
        const std::string added = with + end + "[projects.'c:\\x']" + end + "trust_level = \"trusted\"" + end;
        CHECK_EQUAL(AgentSetup::WithoutCodexHooks(added), users + end + "[projects.'c:\\x']" + end + "trust_level = \"trusted\"" + end);
    }
    CHECK_EQUAL(AgentSetup::WithoutCodexHooks(AgentSetup::WithCodexHooks("", kTool)), "");
    CHECK(AgentSetup::Feature("daemon_auto_start", "WARNING: x\ndaemon_auto_start   stable   true\r\n") == true);
    CHECK(AgentSetup::Feature("daemon_auto_start", "daemon_auto_start_more stable true\n") == std::nullopt);
}

TEST(CopilotsHooksAreAFileOfTheirOwn) {
    const Json file = Json::parse(AgentSetup::CopilotHooks("C:/It's here/agenttermd-cli.exe"));
    CHECK_EQUAL(file["version"].get<int>(), 1);
    CHECK_EQUAL(file["hooks"].size(), 10u);
    CHECK_EQUAL(file["hooks"]["agentStop"][0]["powershell"].get<std::string>(), "& 'C:/It''s here/agenttermd-cli.exe' hook copilot agentStop");
}

TEST(AntigravitysHooksKeepWhatIsTheUsers) {
    const std::string users = "{\n  \"mine\": {\n    \"enabled\": false\n  }\n}\n";
    const std::string with = AgentSetup::WithAntigravityHooks(users, kTool);
    CHECK(AgentSetup::HasAntigravityHooks(with, kTool) && !AgentSetup::HasAntigravityHooks(users, kTool));
    CHECK_EQUAL(AgentSetup::WithAntigravityHooks(with, kTool), with);
    CHECK_EQUAL(AgentSetup::WithoutAntigravityHooks(with), users);
    CHECK_EQUAL(AgentSetup::WithoutAntigravityHooks(AgentSetup::WithAntigravityHooks("", kTool)), "");
    const Json ours = Json::parse(with)[std::string(channel::kSetupName)];
    CHECK_EQUAL(ours["Stop"][0]["command"].get<std::string>(), kTool + " hook agy Stop");
    CHECK_EQUAL(ours["PreToolUse"][0]["hooks"][0]["timeout"].get<int>(), 10);
    CHECK_EQUAL(antigravity_store::FoldersIn(R"(["file:///c%3A/a%20b", "https://a.b", "file:///D:/c"])").size(), size_t(2));
    CHECK_EQUAL(antigravity_store::FoldersIn(R"(["file:///c%3A/a%20b"])").front(), NormalizedPath("c:/a b"));
}

TEST(AHooksPathHasNoSpace) {
    CHECK(AgentSetup::PlainPath("C:\\Apps\\agenttermd-cli.exe") == "C:/Apps/agenttermd-cli.exe");
    // Windows' own has a short name on every PC.
    const auto plain = AgentSetup::PlainPath("C:\\Program Files\\agenttermd-cli.exe");
    CHECK(!plain || (plain->find(' ') == std::string::npos && plain->ends_with("/agenttermd-cli.exe")));
    CHECK(!AgentSetup::PlainPath("C:\\No such folder\\agenttermd-cli.exe"));
}

TEST(AStatusLineSaysTheUsage) {
    const auto usage = status_line::UsageIn(R"({"model":{"id":"claude-x","display_name":"X 1"},"effort":{"level":"high"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":10,"cache_read_input_tokens":990}},"rate_limits":{"five_hour":{"used_percentage":12.5,"resets_at":99}}})");
    CHECK(usage && usage->model == "X 1" && usage->effort == "high" && usage->contextTokens == 1000 && usage->contextWindow == 200000);
    CHECK(usage && usage->limits == std::vector<UsageLimit>({{300, 12.5, 99.0}}));
    CHECK(!status_line::UsageIn("not json") && !status_line::UsageIn("{}"));
    CHECK(status_line::IsAgentTerms("\"C:/a b/agenttermd-cli.exe\" statusline") && !status_line::IsAgentTerms("node statusline.js"));
}

TEST(ASessionHasItsOwnConversation) {
    using Running = AgentRecords::Running;
    const std::vector<AgentRecords::Conversation> all = {{"claude", "old", "Old", "C:/a", 50, {}}, {"claude", "one", "One", "C:/a", 101, {}}, {"claude", "two", "Two", "C:/a", 205, {}}, {"claude", "else", "Else", "C:/b", 102, {}}};
    const auto found = AgentRecords::Assign({Running{2, "claude", "C:/a", 200, {}, {}}, Running{1, "claude", "c:/A", 100, {}, {}}, Running{3, "claude", "C:/a", 300, "old", {}}, Running{4, "codex", "C:/a", 100, {}, {}}}, all);
    CHECK_EQUAL(found.size(), 3u);
    CHECK(found.at(1).id == "one" && found.at(2).id == "two" && found.at(3).id == "old");
    // One that was gone on with inside the agent: the one written last since the session began.
    const auto touched = AgentRecords::Assign({Running{1, "agy", "C:/a", 100, {}, {}}}, {{"agy", "before", "A", "C:/a", 10, {}, 90}, {"agy", "goneOn", "B", "C:/a", 20, {}, 150}, {"agy", "elsewhere", "C", "C:/b", 20, {}, 200}});
    CHECK(touched.size() == 1 && touched.at(1).id == "goneOn");
    CHECK(AgentRecords::ResumedIn("claude --resume abc-1") == "abc-1");
    CHECK(AgentRecords::ResumedIn("codex resume 7f") == "7f");
    CHECK(AgentRecords::ResumedIn("copilot --resume=ab-1") == "ab-1");
    CHECK(!AgentRecords::ResumedIn("claude --resume") && !AgentRecords::ResumedIn("claude --resume --model") && !AgentRecords::ResumedIn("vim x"));
    CHECK_EQUAL(AgentRecords::ClaudeProjectName("C:/Users/Me/Dự án/a.b"), "C--Users-Me-D---n-a-b");
}

TEST(AConversationsFileSaysItsUsage) {
    const auto claude = AgentRecords::UsageIn("claude",
        "cut off\"usage\"}\n{\"message\":{\"model\":\"m1\",\"usage\":{\"input_tokens\":5,\"cache_read_input_tokens\":95}}}\n{\"isSidechain\":true,\"message\":{\"model\":\"sub\",\"usage\":{\"input_tokens\":9}}}\n{\"message\":{\"model\":\"<synthetic>\",\"usage\":{\"input_tokens\":1}}}\n");
    CHECK(claude && claude->model == "m1" && claude->contextTokens == 100);
    const auto codex = AgentRecords::UsageIn("codex",
        "{\"payload\":{\"model\":\"g\",\"effort\":\"low\"},\"type\":\"turn_context\"}\n{\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"total_tokens\":70},\"model_context_window\":1000},\"rate_limits\":{\"primary\":{\"used_percent\":3,\"window_minutes\":300}}}}\n");
    const auto copilot = AgentRecords::UsageIn("copilot", "{\"type\":\"session.model_change\",\"data\":{\"newModel\":\"m2\",\"reasoningEffort\":\"low\"}}\n");
    CHECK(copilot && copilot->model == "m2" && copilot->effort == "low");
    CHECK(codex && codex->model == "g" && codex->effort == "low" && codex->contextTokens == 70 && codex->contextWindow == 1000 && codex->limits.size() == 1);
}

TEST(APushIsWhatTheIPhoneOpens) {
    // The same as clients/Tests/AgentTermProtocolTests/WindowsHostTests.swift has.
    CHECK_EQUAL(push_notice::Digest(AgentState::Done("Đã sửa a/b \"x\"\n")), "cfb40b5d58a00af923bf012e4d03d4ea");
    CHECK_EQUAL(push_notice::Digest(AgentState::Permission(permission::Question("rm -rf build/"))), "efaeea4c6ae0b557ac77f69579280dc3");
    Key32 key;
    key.fill(7);
    std::array<uint8_t, 12> nonce;
    nonce.fill(9);
    const Notice notice{.id = 12, .at = 1, .session = 3, .name = "Fix the build", .folder = "C:/Users/me/app", .state = AgentState::Done("Done.")};
    const std::string sealed = push_notice::Seal(push_notice::Of(notice), push_notice::Identifier("mac-1", 12), key, nonce);
    CHECK_EQUAL(sealed, "CQkJCQkJCQkJCQkJXKfi+9KUpBOCWOl73MX2rLHCENxZi9ihH95kivcdZVjp1NXvwDxLfRqRnzQCXZv0CDz7tHDhxyIBTS21JXMJ/QUQ5iyzFcCBq5SoANrLvo4/jaR4ziX+xl/MN+87pTdARx669ud/9nQO4+R8CZMpU8JpaAvpt/TKNuDr2ylnd8Lm+yhfR841nSoG/vRLhH+VJO8BWMox5C17WIGDtxR2M9V3yIOS5YWtnn0=");
    const auto opened = AesGcmOpen(key, *FromBase64(sealed), AsBytes("mac-1-12"));
    CHECK(opened && Json::parse(AsText(*opened))["name"] == "Fix the build");
    CHECK(!AesGcmOpen(key, *FromBase64(sealed), AsBytes("mac-1-13")));
}

TEST(APushIsShortEnough) {
    std::string words;
    for (int index = 0; index < 400; ++index) words += "日本語";
    const Json done = push_notice::Of({.id = 1, .session = 1, .name = words, .folder = words, .state = AgentState::Done(words)});
    CHECK(Dump(done).size() <= 2200);
    // What was cut is not to be allowed from there.
    std::string command;
    words.clear();
    for (int index = 0; index < 290; ++index) command += "😀", words += "😀";
    const Json asked = push_notice::Of({.id = 1, .session = 1, .name = words, .folder = words, .state = AgentState::Permission(permission::Question(command))});
    CHECK(Dump(asked).size() <= 2200 && asked["state"]["waitingForPermission"]["_0"]["choices"].empty());
}

namespace {

using Told = std::pair<std::string, std::string>;

/// A letter for each state a session goes through, from what Claude Code tells its hooks: Working,
/// Permission, Done.
std::string StatesOf(const std::vector<Told>& events) {
    hooks::ClaudeTurn turn;
    std::optional<AgentState> state;
    std::string all;
    for (const auto& [event, json] : events) {
        if (hooks::Change change = turn.ChangeOf(event, *ParseJson(json), state, 1); change.isNew) state = change.state;
        all += !state ? '-' : state->kind == AgentState::Kind::Working ? 'W' : state->kind == AgentState::Kind::Done ? 'D' : 'P';
    }
    return all;
}

Told Stop(const std::string& tasks) { return {"Stop", R"({"last_assistant_message":"ok","background_tasks":[)" + tasks + "]}"}; }
std::string By(const std::string& agent) { return agent.empty() ? "" : R"("agent_id":")" + agent + R"(",)"; }
Told Ask(const std::string& agent) { return {"PermissionRequest", "{" + By(agent) + R"("tool_name":"Bash","tool_input":{"command":"make test"}})"}; }
Told Used(const std::string& agent) { return {"PostToolUse", "{" + By(agent) + R"("tool_name":"Bash"})"}; }
Told Over(const std::string& agent) { return {"PostToolUse", R"({"tool_name":"Agent","tool_response":{"status":"completed","agentId":")" + agent + R"("}})"}; }

const Told kPrompt{"UserPromptSubmit", R"({"prompt":"next"})"}, kWoken{"UserPromptSubmit", R"({"prompt":"<task-notification>\n<task-id>a1</task-id>"})"};
const std::string kServer = R"({"id":"b1","type":"shell","status":"running","command":"npm run dev"})", kSubagent = R"({"id":"a1","type":"subagent","status":"running"})";

}

TEST(WhatIsLeftRunningKeepsNoLaterTurnFromBeingDone) {
    CHECK_EQUAL(StatesOf({kPrompt, Stop(kServer), kPrompt, Stop(kServer)}), "WWWD");
    // Its own prompt is not the user's.
    CHECK_EQUAL(StatesOf({kPrompt, Stop(kServer + "," + kSubagent), kWoken, Stop(kServer)}), "WWWW");
    CHECK_EQUAL(StatesOf({kPrompt, Stop(kSubagent), kPrompt, Stop(kSubagent), kWoken, Stop("")}), "WWWWWD");
    // A release that does not say what runs, and one that says it otherwise.
    CHECK_EQUAL(StatesOf({kPrompt, {"Stop", R"({"last_assistant_message":"ok"})"}}), "WD");
    CHECK_EQUAL(StatesOf({kPrompt, {"Stop", R"({"background_tasks":["b1",{"id":3}]})"}, {"Stop", "[]"}}), "WDD");
    // Interrupted, a turn ends without a `Stop`: what it started is known from its start.
    const Told started{"PostToolUse", R"({"tool_name":"Bash","tool_response":{"stdout":"","backgroundTaskId":"b1"}})"};
    CHECK_EQUAL(StatesOf({kPrompt, started, kPrompt, Stop(kServer)}), "WWWD");
    CHECK_EQUAL(StatesOf({kPrompt, started, Stop(kServer)}), "WWW");
}

TEST(AWaitIsOverByTheOneThatWaits) {
    CHECK_EQUAL(StatesOf({Ask("a1"), Used("a2"), Used(""), Used("a1")}), "PPPW");
    CHECK_EQUAL(StatesOf({Ask(""), Used("a2"), Used("")}), "PPW");
    // Refused, it ended without a tool.
    CHECK_EQUAL(StatesOf({Ask("a1"), Over("a2"), Over("a1")}), "PPW");
    // The turn ended while it waits.
    CHECK_EQUAL(StatesOf({Ask("a1"), Stop(kSubagent), Used("a1")}), "PPW");
    CHECK_EQUAL(StatesOf({Ask("a1"), kPrompt}), "PW");
    // Another that ran in the background ended, or the one that waits did.
    const Told other{"UserPromptSubmit", R"({"prompt":"<task-notification>\n<task-id>a2</task-id>\n<status>completed</status>"})"};
    CHECK_EQUAL(StatesOf({Ask("a1"), Stop(kSubagent), other, Stop(kSubagent), Used("a1")}), "PPPPW");
    CHECK_EQUAL(StatesOf({Ask("a1"), Stop(kSubagent), kWoken}), "PPW");
    // Two wait: over once both were answered, whichever is first.
    CHECK_EQUAL(StatesOf({Ask("a1"), Ask("a2"), Used("a2"), Used("a1")}), "PPPW");
    CHECK_EQUAL(StatesOf({Ask("a1"), Ask("a2"), Used("a1"), Used("a2")}), "PPPW");
}
