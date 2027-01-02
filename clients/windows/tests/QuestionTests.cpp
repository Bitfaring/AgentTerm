#include <filesystem>

#include "AgentAnswer.h"
#include "AgentHooks.h"
#include "Files.h"
#include "PushCenter.h"
#include "QuestionForm.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;

// The questions an agent asks in one call, with the cases and the screens of
// clients/Tests/AgentTermHostTests/Agents/SeveralQuestionsTests.swift, recorded with Claude Code 2.1.358,
// Antigravity CLI 1.6.7 and Copilot CLI 1.0.129.

namespace {

using Steps = std::vector<std::string>;
using Shown = AskedQuestions::Shown;

const AgentQuestion kColor{"Which color?", {"Red", "Green", "Blue"}, 1, 3}, kToppings{"Which toppings?", {"Ham", "Corn", "Olive"}, 2, 3, true}, kSize{"Which size?", {"Small", "Large"}, 3, 3};

std::vector<AgentQuestion> QuestionsIn(const char* agent, const char* event, const char* input) { return hooks::Questions(agent, event, Json::parse(input)); }

const std::string kClaudeColor = R"(❯ Call the AskUserQuestion tool: (1) 'Which color?' (2) 'Which toppings?'
────────────────────────────────────────────────────────────
  Ask  Color   Toppings   Size   Submit

  Which color?

  ❯ 1. Red
       Red
    2. Green
       Green
    3. Blue
       Blue
    4. Type something else

  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel)";
const std::string kClaudeToppings = R"(────────────────────────────────────────────────────────────
  Ask  Color ✔   Toppings   Size   Submit

  Which toppings?

    1. [✔] Ham
           Ham topping
    2. [ ] Corn
           Corn topping
  ❯ 3. [ ] Olive
           Olive topping
    4. [ ] Type something else
       Next

  ↑/↓ to navigate · space to toggle · esc to cancel)";
const std::string kClaudeSubmit = R"(────────────────────────────────────────────────────────────
  Ask  Color ✔   Toppings ✔   Size ✔   Submit

  Color:     Purple
  Size:      Small

  ❯ 1. Submit answers
    2. Cancel

  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel)";
const std::string kAntigravityToppings = R"(? Which color?
? Which toppings?
? Which size?
Question
Question 2/3: Which toppings?
> 1. [x] Ham
  2. [ ] Corn
  3. [ ] Olive
  4. Write-in...
  ↑/↓ navigate · ← back · → next · space toggle · enter submit · esc skip)";
const std::string kCopilotSize = R"( Copilot needs information.
 Please answer these questions:
  Which color?   Which toppings?  [Which size?]
 Which size?:
 Choose one
   Small
 ❯ Large
   Other (type your answer)
 ↑/↓ select · enter accept · shift+tab prev · ctrl+d decline · esc cancel)";

}

TEST(EveryQuestionOfACallIsTold) {
    const std::vector<AgentQuestion> all{kColor, kToppings, kSize};
    CHECK(QuestionsIn("claude", "PreToolUse",
              R"({"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color?","header":"Color","options":[{"label":"Red"},{"label":"Green"},{"label":"Blue"}],"multiSelect":false},{"question":"Which toppings?","header":"Toppings","options":[{"label":"Ham"},{"label":"Corn"},{"label":"Olive"}],"multiSelect":true},{"question":"Which size?","header":"Size","options":[{"label":"Small"},{"label":"Large"}],"multiSelect":false}]}})") == all);
    CHECK(QuestionsIn("agy", "PreToolUse",
              R"({"toolCall":{"args":{"questions":[{"is_multi_select":false,"options":["Red","Green","Blue"],"question":"Which color?"},{"is_multi_select":true,"options":["Ham","Corn","Olive"],"question":"Which toppings?"},{"is_multi_select":false,"options":["Small","Large"],"question":"Which size?"}]},"name":"ask_question"}})") == all);
    // What is said of the choices, where something is.
    AgentQuestion detailed{"Why?", {"A", "B"}};
    detailed.details = {"First", ""};
    CHECK(QuestionsIn("claude", "PreToolUse", R"({"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Why?","options":[{"label":"A","description":"First"},{"label":"B"}]}]}})") == std::vector{detailed});
    // One asked alone is as it was, for apps that know no numbers.
    const char* alone = R"({"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Why?","options":[{"label":"A"}],"multiSelect":false}]}})";
    CHECK(QuestionsIn("claude", "PreToolUse", alone) == (std::vector{AgentQuestion{"Why?", {"A"}}}));
    CHECK(QuestionsIn("claude", "PostToolUse", alone).empty());
    // Told in another form than it was seen in.
    for (const char* other : {"[]", "{}", R"({"tool_name":"AskUserQuestion","tool_input":{"questions":[7,{"question":""}]}})"}) CHECK(QuestionsIn("claude", "PreToolUse", other).empty());
}

TEST(CopilotsFormIsToldInItsOrder) {
    const std::string form =
        R"({"toolArgs":{"message":"Please answer:","requestedSchema":{"properties":{"color":{"type":"string","title":"Which color?","enum":["Red","Green","Blue"]},"toppings":{"type":"array","title":"Which toppings?","items":{"type":"string","enum":["Ham","Corn","Olive"]}},"size":{"type":"string","title":"Which size?","enum":["Small","Large"]}}}},"toolName":"ask_user"})";
    const auto file = std::filesystem::temp_directory_path() / "agentterm-question-order.json";
    CHECK(hooks::Save(form, "copilot", "preToolUse", file));
    const auto record = ParseJson(ReadText(file).value_or(""));
    std::filesystem::remove(file);
    CHECK((record && (*record)["order"] == Json({"color", "toppings", "size"})));
    if (!record) return;
    Json input = (*record)["input"];
    input[hooks::kFormOrder] = (*record)["order"];
    CHECK(hooks::Questions("copilot", "preToolUse", input) == (std::vector{kColor, kToppings, kSize}));

    CHECK(QuestionsIn("copilot", "preToolUse", R"({"toolArgs":{"message":"m","requestedSchema":{"properties":{"is_hot":{"type":"boolean","title":"Is it hot?"},"note":{"type":"string","title":"Any note?"}}}},"toolName":"ask_user"})") ==
        (std::vector<AgentQuestion>{{"Is it hot?", {"Yes", "No"}, 1, 2}, {"Any note?", {}, 2, 2}}));
    CHECK(QuestionsIn("copilot", "preToolUse", R"({"toolArgs":{"message":"Which one?","requestedSchema":{"properties":{"one":{"enum":["A","B"]}}}},"toolName":"ask_user"})") == (std::vector{AgentQuestion{"Which one?", {"A", "B"}}}));
    // Choices with names of their own.
    CHECK(QuestionsIn("copilot", "preToolUse", R"({"toolArgs":{"message":"Which?","requestedSchema":{"properties":{"one":{"oneOf":[{"const":"a","title":"A"},{"const":"b"}]}}}},"toolName":"ask_user"})") == (std::vector{AgentQuestion{"Which?", {"A", "b"}}}));
}

TEST(TheFormIsReadOffTheTerminal) {
    CHECK(QuestionForm::Read(kColor, "claude", kClaudeColor) == (QuestionForm{{}, 0, 3}));
    CHECK(QuestionForm::Read(kToppings, "claude", kClaudeToppings) == (QuestionForm{{0}, 2, 3}));
    CHECK(QuestionForm::Read(kToppings, "agy", kAntigravityToppings) == (QuestionForm{{0}, 0, 3}));
    // It marks what its agent proposes.
    CHECK(QuestionForm::Read(kSize, "copilot", kCopilotSize) == (QuestionForm{{}, 1, 2}));
    CHECK(!QuestionForm::Read(kToppings, "claude", kClaudeColor) && !QuestionForm::Read(kColor, "claude", kClaudeToppings) && !QuestionForm::Read(kSize, "claude", kClaudeSubmit));
    CHECK(!QuestionForm::Read(kColor, "agy", kAntigravityToppings) && !QuestionForm::Read(kColor, "copilot", kCopilotSize));
    CHECK(!QuestionForm::Read(kColor, "codex", kClaudeColor) && !QuestionForm::Read(kColor, "claude", "") && !QuestionForm::Read(kColor, std::nullopt, kClaudeColor));

    const AgentQuestion longer{"Which of these colors do you want me to use for the buttons of the settings screen?", {"Red as in the old design of 2019", "Green"}, 1, 3};
    CHECK(QuestionForm::Read(longer, "claude", R"(────────────────────────────────────────────
  Ask  Color   Toppings   Size   Submit

  │ Which of these colors do you want me
  │ to use for the buttons of the settings
  │ screen?

  ❯ 1. Red as in the old design of
       2019
       Use the red color from the previous
       design
    2. Green
       Use green for the settings buttons
    3. Type something else

  enter to select · esc to cancel)") == (QuestionForm{{}, 0, 2}));
}

TEST(WhichOfTheQuestionsIsShown) {
    AskedQuestions asked{{kColor, kToppings, kSize}};
    CHECK(asked.ShownOn(kClaudeColor, "claude") == (Shown{Shown::Kind::Question, 0}));
    CHECK(asked.ShownOn(kClaudeToppings, "claude") == (Shown{Shown::Kind::Question, 1}));
    CHECK(asked.ShownOn(kClaudeSubmit, "claude") == Shown{Shown::Kind::Submit});
    CHECK(asked.ShownOn("❯ ", "claude") == Shown{});
    CHECK(asked.ShownOn(kCopilotSize, "copilot") == (Shown{Shown::Kind::Question, 2}));
    // All answered, in the terminal or from a device; or one passed over.
    CHECK(asked.IsComplete(kClaudeSubmit));
    const std::string passedOver = ReplaceAll(kClaudeSubmit, "Toppings ✔", "Toppings");
    CHECK(!asked.IsComplete(passedOver));
    CHECK(!asked.IsComplete("❯ "));
    // Headers of a narrow terminal, in two rows.
    CHECK(asked.IsComplete(ReplaceAll(kClaudeSubmit, "Toppings ✔   ", "Toppings ✔\n  ")));
    asked.answered = {0, 1, 2};
    CHECK(asked.IsComplete(passedOver));
    // Two with the same words: the one it is at stays.
    asked = {{kColor, kColor}, 1};
    CHECK(asked.ShownOn(kClaudeColor, "claude") == (Shown{Shown::Kind::Question, 1}));
    const AgentQuestion note{"Any note?", {}, 2, 2};
    CHECK(QuestionForm::IsShown(note, "copilot", " Copilot needs information.\n  Is it hot?  [Any note?]\n Any note?\n ❯\n enter accept"));
    CHECK(!QuestionForm::IsShown(note, "copilot", " Copilot needs information.\n [Is it hot?]  Any note?\n Is it hot?:\n ❯ Yes"));
}

TEST(AnAnswerIsTypedFromWhatTheFormShows) {
    const std::string up = "\x1b[A", down = "\x1b[B";
    const auto steps = [](const AgentQuestion& question, const char* agent, const std::string& screen, const char* text, const std::vector<std::string>& picked = {}) {
        return answer::Steps(agent, AgentState::Asking(question), text, false, picked, screen);
    };
    CHECK((steps(kColor, "claude", kClaudeColor, "Blue") == Steps{down + down, "\r"}));
    CHECK((steps(kColor, "claude", kClaudeColor, "Purple") == Steps{down + down + down, "Purple", "\r"}));
    CHECK((steps(kSize, "copilot", kCopilotSize, "Small") == Steps{up, "\r"}));
    CHECK((steps(kSize, "copilot", kCopilotSize, "Large") == Steps{"\r"}));
    // Several: what is ticked and not wanted is unticked; then "Next".
    CHECK((steps(kToppings, "claude", kClaudeToppings, "", {"Corn", "Olive"}) == Steps{up + up, "\r", down, "\r", down, "\r", down + down, "\r"}));
    CHECK((steps(kToppings, "claude", kClaudeToppings, "Basil", {"Ham"}) == Steps{down, "Basil", down, "\r"}));
    // One choice, as an earlier app or a reply sends it.
    CHECK((steps(kToppings, "claude", kClaudeToppings, "ham") == Steps{down + down, "\r"}));
    CHECK((steps(kToppings, "agy", kAntigravityToppings, "", {"Ham", "Olive"}) == Steps{down + down, " ", "\r"}));
    CHECK((steps(kToppings, "agy", kAntigravityToppings, "Basil", {"Ham"}) == Steps{down + down + down, "\r", "Basil", "\r"}));
    // Return alone takes the marked one.
    CHECK(!steps(kColor, "claude", kClaudeColor, " "));
    CHECK(!steps(kToppings, "claude", kClaudeToppings, ""));
    CHECK(!steps({"Which color?", kColor.choices}, "claude", "", ""));
    // Words of the user's own written there before: still that question, but words are not added to them.
    const std::string written = ReplaceAll(kClaudeColor, "Type something else", "Teal");
    CHECK(QuestionForm::Read(kColor, "claude", written) == (QuestionForm{{}, 0, 3, true}));
    CHECK((steps(kColor, "claude", written, "Green") == Steps{down, "\r"}));
    CHECK(!steps(kColor, "claude", written, "Purple"));
    CHECK(!steps(kToppings, "claude", ReplaceAll(kClaudeToppings, "[ ] Type something else", "[✔] Basil"), "", {"Ham"}));
    for (const char* agent : {"claude", "agy", "copilot"}) {
        // Another question is shown.
        CHECK(!steps(kToppings, agent, kClaudeColor, "Ham"));
        CHECK(!steps({"Any note?", {}, 2, 2}, agent, kClaudeColor, "x"));
    }
}

TEST(TheQuestionsAreKeptWhileOneWaits) {
    const std::vector<AgentQuestion> all{kColor, kToppings, kSize};
    std::optional<AskedQuestions> asked;
    CHECK(AskedQuestions::Keep(asked, AgentState::Asking(kColor), all) == AgentState::Asking(kColor));
    CHECK(asked && asked->index == 0 && !asked->IsAtLast());
    if (!asked) return;
    asked->index = 1;
    // Told twice, before and while it asks: the place in them stays.
    CHECK(AskedQuestions::Keep(asked, AgentState::Asking(kColor), all) == AgentState::Asking(kToppings));
    // And over a permission of a subagent's, after which Claude Code's turn says the first again.
    const auto permission = AgentState::Permission(permission::Question("ls"));
    CHECK(AskedQuestions::Keep(asked, permission, {}) == permission);
    CHECK(AskedQuestions::Keep(asked, AgentState::Asking(kColor), {}) == AgentState::Asking(kToppings));
    // Others take their place; one alone is not kept, nor are they once the agent goes on.
    CHECK(AskedQuestions::Keep(asked, AgentState::Asking(kSize), {kSize, kColor}) == AgentState::Asking(kSize));
    CHECK(asked && asked->index == 0);
    CHECK(AskedQuestions::Keep(asked, AgentState::Asking({"Why?", {}}), {{"Why?", {}}}) == AgentState::Asking({"Why?", {}}) && !asked);
    AskedQuestions::Keep(asked, AgentState::Asking(kColor), all);
    CHECK(AskedQuestions::Keep(asked, AgentState::Working(5), {}) == AgentState::Working(5) && !asked);
}

TEST(AQuestionSaysWhichItIs) {
    CHECK_EQUAL(kColor.Heading(), "Question 1 of 3");
    CHECK_EQUAL(kToppings.Heading(), "Question 2 of 3 · Takes several answers");
    CHECK_EQUAL((AgentQuestion{"Why?", {}}.Headed()), "Why?");
    AgentNotice notice{1, 2, "one", "C:/", AgentState::Asking(kColor)};
    CHECK_EQUAL(notice.Words(), "Question 1 of 3\nWhich color?");
    CHECK_EQUAL(notice.Full(), "Question 1 of 3\nWhich color?\nRed · Green · Blue");
    CHECK_EQUAL(notice.Choices().size(), 3u);
    // A button would answer it with one.
    notice.state = AgentState::Asking(kToppings);
    CHECK(notice.Choices().empty() && notice.TakesReply());
}

TEST(AnEarlierAppsAnswerIsTaken) {
    const auto asked = AgentState::Asking(kColor), plain = AgentState::Asking({kColor.text, kColor.choices});
    CHECK(asked.IsNamedBy(asked) && asked.IsNamedBy(plain) && !plain.IsNamedBy(asked));
    CHECK(!asked.IsNamedBy(AgentState::Asking({kColor.text, kColor.choices, 2, 3})));
    CHECK(!asked.IsNamedBy(AgentState::Permission({kColor.text, kColor.choices})));
}

TEST(SeveralQuestionsAreWrittenAsSwiftReadsThem) {
    AgentQuestion toppings = kToppings;
    toppings.details = {"Smoked", "", "Black ones"};
    const auto state = AgentState::Asking(toppings);
    CHECK_EQUAL(Dump(Json(state)), R"({"waitingForAnswer":{"_0":{"choices":["Ham","Corn","Olive"],"details":["Smoked","","Black ones"],"number":2,"of":3,"several":true,"text":"Which toppings?"}}})");
    CHECK(Json(state).get<AgentState>() == state);
    // docs/contract/bytes.json: the same as an app from before 2.0 makes of it.
    CHECK_EQUAL(push_notice::Digest(state), "c14d86884b692dc453659ef49f943c33");
    CHECK_EQUAL(push_notice::Digest(state), push_notice::Digest(state.Plain()));
    const Json pushed = push_notice::Of({.id = 1, .session = 1, .name = "one", .folder = "C:/", .state = state})["state"]["waitingForAnswer"]["_0"];
    CHECK(pushed["number"] == 2 && pushed["of"] == 3 && pushed["several"] == true && !pushed.contains("details"));
}
