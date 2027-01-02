#include "AgentHooks.h"

#include <algorithm>
#include <cstdio>
#include <map>

#include "AgentAnswer.h"

namespace agentterm::hooks {

namespace {

/// What an agent tells may take another form in its next release: read without a word when it does.
std::string TextIn(const Json& json, const char* key) {
    if (!json.is_object()) return {};
    const auto found = json.find(key);
    return found != json.end() && found->is_string() ? found->get<std::string>() : std::string();
}

const Json& PartIn(const Json& json, const char* key) {
    static const Json kNothing = Json::object();
    if (!json.is_object()) return kNothing;
    const auto found = json.find(key);
    return found == json.end() ? kNothing : *found;
}

Change To(std::optional<AgentState> state) { return {true, std::move(state)}; }

std::optional<std::string> SaidIn(const Json& input) {
    const std::string said = TextIn(input, "last_assistant_message");
    return said.empty() ? std::nullopt : std::optional(said);
}

/// What a tool wants to do, in a line: the command it runs, the file it changes, else its name.
std::string Described(const std::string& tool, const Json& input) {
    for (const char* key : {"command", "file_path", "path", "url"})
        if (std::string value = TextIn(input, key); !value.empty()) return value;
    return tool.empty() ? "a tool" : tool;
}

/// What Claude Code or Codex asks leave for. Only a shell command can be allowed away from the
/// session: of anything else (an edit, another server's tool) the hook does not say all it would do.
AgentQuestion Permission(const std::string& tool, const Json& input, const std::string& reason = {}) {
    if (const std::string command = TextIn(input, "command"); !command.empty() && (tool == "Bash" || tool == "PowerShell")) return permission::Question(command, reason);
    return {reason.empty() ? Described(tool, input) : reason, {}};
}

/// The values of a list; none of what is no list.
const Json& ListIn(const Json& json, const char* key) {
    static const Json kNone = Json::array();
    const Json& list = PartIn(json, key);
    return list.is_array() ? list : kNone;
}

std::vector<std::string> TextsIn(const Json& json, const char* key) {
    std::vector<std::string> texts;
    for (const Json& one : ListIn(json, key))
        if (one.is_string()) texts.push_back(one.get<std::string>());
    return texts;
}

/// Each with its place, when they are several.
std::vector<AgentQuestion> Numbered(std::vector<AgentQuestion> questions) {
    if (questions.size() > 1)
        for (size_t index = 0; index < questions.size(); ++index) questions[index].number = int(index) + 1, questions[index].of = int(questions.size());
    return questions;
}

std::vector<AgentQuestion> ClaudeQuestions(const Json& input) {
    std::vector<AgentQuestion> questions;
    for (const Json& one : ListIn(input, "questions")) {
        AgentQuestion question{TextIn(one, "question"), {}};
        if (question.text.empty()) continue;
        std::vector<std::string> details;
        for (const Json& option : ListIn(one, "options")) {
            if (!PartIn(option, "label").is_string()) continue;
            question.choices.push_back(TextIn(option, "label"));
            details.push_back(TextIn(option, "description"));
        }
        if (PartIn(one, "multiSelect") == true) question.several = true;
        if (std::any_of(details.begin(), details.end(), [](const std::string& detail) { return !detail.empty(); })) question.details = std::move(details);
        questions.push_back(std::move(question));
    }
    return Numbered(std::move(questions));
}

std::vector<AgentQuestion> AntigravityQuestions(const Json& input) {
    const Json& call = PartIn(input, "toolCall");
    if (TextIn(call, "name") != "ask_question") return {};
    std::vector<AgentQuestion> questions;
    for (const Json& one : ListIn(PartIn(call, "args"), "questions")) {
        AgentQuestion question{TextIn(one, "question"), TextsIn(one, "options")};
        if (question.text.empty()) continue;
        if (PartIn(one, "is_multi_select") == true) question.several = true;
        questions.push_back(std::move(question));
    }
    return Numbered(std::move(questions));
}

/// The choices of a field of Copilot CLI's form, as they are shown.
std::vector<std::string> LabelsOf(const Json& field) {
    for (const char* key : {"oneOf", "anyOf"}) {
        if (!PartIn(field, key).is_array()) continue;
        std::vector<std::string> labels;
        for (const Json& one : ListIn(field, key))
            if (const Json& label = PartIn(one, one.contains("title") ? "title" : "const"); label.is_string()) labels.push_back(label.get<std::string>());
        return labels;
    }
    return TextsIn(field, "enum");
}

/// Copilot CLI asks with a form: a message, and a field for each question.
std::vector<AgentQuestion> CopilotQuestions(const Json& input) {
    const Json& asked = PartIn(input, "toolArgs");
    const Json& fields = PartIn(PartIn(asked, "requestedSchema"), "properties");
    const std::string message = TextIn(asked, "message");
    // In the order the form was written, then any it does not name.
    std::vector<std::string> names;
    const auto add = [&](const std::string& name) {
        if (PartIn(fields, name.c_str()).is_object() && fields.contains(name) && std::find(names.begin(), names.end(), name) == names.end()) names.push_back(name);
    };
    for (const std::string& name : TextsIn(input, kFormOrder)) add(name);
    if (fields.is_object())
        for (const auto& [name, field] : fields.items()) add(name);
    std::vector<AgentQuestion> questions;
    for (const std::string& name : names) {
        const Json& field = fields[name];
        const std::string type = TextIn(field, "type");
        AgentQuestion question{message, {}};
        if (names.size() > 1 || message.empty()) question.text = PartIn(field, "title").is_string() ? TextIn(field, "title") : name;
        if (type == "array") question.choices = LabelsOf(PartIn(field, "items")), question.several = true;
        else if (type == "boolean") question.choices = {"Yes", "No"};
        else question.choices = LabelsOf(field);
        questions.push_back(std::move(question));
    }
    if (questions.empty()) questions.push_back({message, {}});
    return Numbered(std::move(questions));
}

/// The names of the questions of Copilot CLI's form in the order they were written, which `Json` does
/// not keep.
std::vector<std::string> FormOrder(std::string_view input) {
    using Ordered = nlohmann::ordered_json;
    const Ordered told = Ordered::parse(input, nullptr, false);
    const Ordered* part = &told;
    for (const char* key : {"toolArgs", "requestedSchema", "properties"}) {
        if (!part->is_object() || !part->contains(key)) return {};
        part = &(*part)[key];
    }
    std::vector<std::string> names;
    if (part->is_object())
        for (const auto& [name, field] : part->items()) names.push_back(name);
    return names;
}

/// By itself, in the middle of a turn. Asked to, an agent is done still.
Change Compacting(const Json& input, double at) { return TextIn(input, "trigger") == "auto" ? To(AgentState::Working(at)) : Change{}; }

/// Why Claude Code's turn failed, by the errors its documentation lists.
std::string ClaudeStop(const std::string& error) {
    if (error == "rate_limit" || error == "billing_error") return agent_stop::kLimit;
    if (error == "authentication_failed" || error == "oauth_org_not_allowed" || error == "account_on_hold" || error == "cloud_credential_error") return agent_stop::kSignIn;
    return agent_stop::kError;
}

Change Claude(const std::string& event, const Json& input, double at) {
    const std::string tool = TextIn(input, "tool_name");
    const Json& toolInput = PartIn(input, "tool_input");
    if (event == "UserPromptSubmit" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PreToolUse" || event == "PermissionRequest") {
        if (tool == "AskUserQuestion")
            if (const auto questions = ClaudeQuestions(toolInput); !questions.empty()) return To(AgentState::Asking(questions.front()));
        if (event == "PreToolUse") return To(AgentState::Working(at));
        return To(AgentState::Permission(Permission(tool, toolInput)));
    }
    // What `PostToolUse` is for a tool that failed; or the user stopped it, which `Interrupt` says.
    if (event == "PostToolUseFailure") return PartIn(input, "is_interrupt") == true ? Change{} : To(AgentState::Working(at));
    if (event == "Notification" && TextIn(input, "notification_type") == "elicitation_dialog") return To(AgentState::Asking({TextIn(input, "message"), {}}));
    if (event == "Stop") return To(AgentState::Done(SaidIn(input)));
    if (event == "StopFailure") return To(AgentState::Done(SaidIn(input), ClaudeStop(TextIn(input, "error"))));
    if (event == "Interrupt") return To(AgentState::Done(std::nullopt, agent_stop::kInterrupted));
    if (event == "PreCompact") return Compacting(input, at);
    return {};
}

Change Codex(const std::string& event, const Json& input, double at) {
    if (event == "UserPromptSubmit" || event == "PreToolUse" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PermissionRequest") {
        const Json& toolInput = PartIn(input, "tool_input");
        return To(AgentState::Permission(Permission(TextIn(input, "tool_name"), toolInput, TextIn(toolInput, "description"))));
    }
    if (event == "Stop") return To(AgentState::Done(SaidIn(input)));
    if (event == "Interrupt") return To(AgentState::Done(std::nullopt, agent_stop::kInterrupted));
    if (event == "PreCompact") return Compacting(input, at);
    return {};
}

/// Copilot CLI does not say what it said at the end, nor all it would do when it asks leave.
Change Copilot(const std::string& event, const Json& input, double at) {
    const std::string tool = TextIn(input, "toolName");
    if (event == "preToolUse" && tool == "ask_user") return To(AgentState::Asking(CopilotQuestions(input).front()));
    if (event == "userPromptSubmitted" || event == "preToolUse" || event == "postToolUse" || event == "postToolUseFailure") return To(AgentState::Working(at));
    if (event == "permissionRequest") return To(AgentState::Permission({Described(tool, PartIn(input, "toolInput")), {}}));
    // A subagent of its own says so too, while the turn goes on.
    if (event == "agentStop") return input.is_object() && input.contains("agentId") ? Change{} : To(AgentState::Done(std::nullopt));
    if (event == "preCompact") return Compacting(input, at);
    return {};
}

/// Antigravity says nothing when it waits for permission: its question comes after `PreToolUse`,
/// with nothing in between. So while a tool runs, its state is not known.
Change Antigravity(const std::string& event, const Json& input, double at) {
    if (event == "PreInvocation" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PreToolUse") {
        const auto questions = AntigravityQuestions(input);
        if (questions.empty()) return To(std::nullopt);
        return To(AgentState::Asking(questions.front()));
    }
    // Background work of its own may still run.
    if (event == "Stop" && PartIn(input, "fullyIdle") != false) return To(AgentState::Done(std::nullopt));
    return {};
}

}

const std::vector<std::string>& Events(const std::string& agent) {
    static const std::map<std::string, std::vector<std::string>> kEvents = {
        {"claude", {"SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "PostToolUseFailure", "Notification", "Stop", "StopFailure", "Interrupt", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"}},
        {"codex", {"SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "Interrupt", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"}},
        {"copilot", {"sessionStart", "userPromptSubmitted", "preToolUse", "permissionRequest", "postToolUse", "postToolUseFailure", "agentStop", "subagentStart", "subagentStop", "preCompact"}},
        {"agy", {"SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"}},
    };
    static const std::vector<std::string> kNone;
    const auto found = kEvents.find(agent);
    return found == kEvents.end() ? kNone : found->second;
}

std::string Record(std::string_view input, const std::string& agent, const std::string& event, double at) {
    Json told = {{"agent", agent}, {"event", event}, {"at", at}, {"input", ParseJson(input).value_or(Json::object())}};
    if (agent == "copilot" && event == "preToolUse") told[kFormOrder] = FormOrder(input);
    return Dump(told);
}

Change ChangeOf(const std::string& agent, const std::string& event, const Json& input, double at) {
    if (agent == "claude") return Claude(event, input, at);
    if (agent == "codex") return Codex(event, input, at);
    if (agent == "copilot") return Copilot(event, input, at);
    if (agent == "agy") return Antigravity(event, input, at);
    return {};
}

std::vector<AgentQuestion> Questions(const std::string& agent, const std::string& event, const Json& input) {
    if (agent == "claude" && (event == "PreToolUse" || event == "PermissionRequest") && TextIn(input, "tool_name") == "AskUserQuestion") return ClaudeQuestions(PartIn(input, "tool_input"));
    if (agent == "copilot" && event == "preToolUse" && TextIn(input, "toolName") == "ask_user") return CopilotQuestions(input);
    if (agent == "agy" && event == "PreToolUse") return AntigravityQuestions(input);
    return {};
}

std::optional<std::string> Note(const std::optional<std::string>& agent, bool isBeforeAnyEvent) {
    if (agent == "agy") return "Antigravity does not say when it waits for permission. While it runs a tool, its state is not shown.";
    if (agent == "codex" && isBeforeAnyEvent)
        return "Codex shows its state once AgentTerm's hooks run. If it asks to review hooks, choose “Trust all and continue”; without them its state is not known.";
    return std::nullopt;
}

std::string Reply(const std::string& agent, const std::string& event) {
    if (agent != "agy") return {};
    return event == "PreToolUse" ? R"({"decision":"allow"})" : "{}";
}

namespace {

/// A key as a console of Windows has it: `Vk;Sc;Uc;Kd;Cs;Rc`, between "ESC [" and "_".
struct KeyRecord {
    int key = 0, place = 0, character = 0, isDown = 0, held = 0;
    static constexpr int kShift = 0x10;

    static std::optional<KeyRecord> Of(const std::string& text) {
        KeyRecord record;
        if (std::sscanf(text.c_str(), "%d;%d;%d;%d;%d", &record.key, &record.place, &record.character, &record.isDown, &record.held) != 5) return std::nullopt;
        return record;
    }
};

}

bool MayStopATurn(ByteView input) {
    if (input.size() > 3 && input[0] == 0x1B && input[1] == '[' && input.back() == '_') {
        const auto record = KeyRecord::Of(std::string(input.begin() + 2, input.end() - 1));
        return record && record->isDown && (record->character == 0x1B || record->character == 0x03);
    }
    return (input.size() == 1 && input[0] == 0x1B) || std::find(input.begin(), input.end(), uint8_t(0x03)) != input.end();
}

bool FirstPrompt::Submits(ByteView input) {
    for (const uint8_t byte : input) {
        if (sequence_) {
            if (byte >= 0x40 && byte <= 0x7E) {
                if (byte == '~' && *sequence_ == "200") isPasting_ = true;
                if (byte == '~' && *sequence_ == "201") isPasting_ = false;
                // Return as a console of Windows has it: pressed, and without Shift.
                if (const auto record = byte == '_' ? KeyRecord::Of(*sequence_) : std::nullopt; record && record->isDown) {
                    if (record->key == '\r' && !(record->held & KeyRecord::kShift) && !isPasting_ && characters_ > 0) return true;
                    if (record->character == 0x03 || record->character == 0x15) characters_ = 0;
                    if (record->key == '\b') characters_ = std::max(0, characters_ - 1);
                }
                sequence_.reset();
            } else if (sequence_->size() < 32) {
                *sequence_ += char(byte);
            }
        } else if (isEscaped_) {
            isEscaped_ = false;
            if (byte == '[' || byte == 'O') sequence_.emplace();
        } else if (byte == 0x1B) {
            isEscaped_ = true;
        } else if (byte == '\r' || byte == '\n') {
            if (!isPasting_ && characters_ > 0) return true;
        } else if (byte == 0x03 || byte == 0x15) {
            characters_ = 0;
        } else if (byte == 0x08 || byte == 0x7F) {
            characters_ = std::max(0, characters_ - 1);
        } else if ((byte >= 0x20 && byte <= 0x7E) || (byte >= 0xC2 && byte <= 0xF4)) {
            ++characters_;
        }
    }
    return false;
}

}
