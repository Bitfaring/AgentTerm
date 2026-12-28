#include "AgentHooks.h"

#include <windows.h>

#include <cstdio>
#include <fstream>
#include <map>

#include "AgentAnswer.h"
#include "Protocol.h"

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

std::optional<AgentQuestion> ClaudeQuestion(const Json& input) {
    const Json& questions = PartIn(input, "questions");
    if (!questions.is_array() || questions.empty()) return std::nullopt;
    const Json& first = questions.front();
    AgentQuestion question{TextIn(first, "question"), {}};
    if (question.text.empty()) return std::nullopt;
    if (const Json& options = PartIn(first, "options"); options.is_array())
        for (const Json& option : options)
            if (std::string label = TextIn(option, "label"); !label.empty()) question.choices.push_back(std::move(label));
    return question;
}

Change Claude(const std::string& event, const Json& input, double at) {
    const std::string tool = TextIn(input, "tool_name");
    const Json& toolInput = PartIn(input, "tool_input");
    if (event == "UserPromptSubmit" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PreToolUse" || event == "PermissionRequest") {
        if (tool == "AskUserQuestion")
            if (auto question = ClaudeQuestion(toolInput)) return To(AgentState::Asking(std::move(*question)));
        if (event == "PreToolUse") return To(AgentState::Working(at));
        return To(AgentState::Permission(Permission(tool, toolInput)));
    }
    if (event == "Notification" && TextIn(input, "notification_type") == "elicitation_dialog") return To(AgentState::Asking({TextIn(input, "message"), {}}));
    if (event == "Stop") return To(AgentState::Done(SaidIn(input)));
    return {};
}

Change Codex(const std::string& event, const Json& input, double at) {
    if (event == "UserPromptSubmit" || event == "PreToolUse" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PermissionRequest") {
        const Json& toolInput = PartIn(input, "tool_input");
        return To(AgentState::Permission(Permission(TextIn(input, "tool_name"), toolInput, TextIn(toolInput, "description"))));
    }
    if (event == "Stop") return To(AgentState::Done(SaidIn(input)));
    // The user stopped the turn: what comes next is not known.
    if (event == "Interrupt") return To(std::nullopt);
    return {};
}

/// Copilot CLI does not say what it said at the end, nor all it would do when it asks leave.
Change Copilot(const std::string& event, const Json& input, double at) {
    const std::string tool = TextIn(input, "toolName");
    if (event == "preToolUse" && tool == "ask_user") {
        const Json& asked = PartIn(input, "toolArgs");
        AgentQuestion question{TextIn(asked, "message"), {}};
        if (const Json& properties = PartIn(PartIn(asked, "requestedSchema"), "properties"); properties.is_object())
            for (const Json& property : properties)
                if (const Json& choices = PartIn(property, "enum"); question.choices.empty() && choices.is_array())
                    for (const Json& choice : choices)
                        if (choice.is_string()) question.choices.push_back(choice.get<std::string>());
        return To(AgentState::Asking(std::move(question)));
    }
    if (event == "userPromptSubmitted" || event == "preToolUse" || event == "postToolUse" || event == "postToolUseFailure") return To(AgentState::Working(at));
    if (event == "permissionRequest") return To(AgentState::Permission({Described(tool, PartIn(input, "toolInput")), {}}));
    if (event == "agentStop") return To(AgentState::Done(std::nullopt));
    return {};
}

/// Antigravity says nothing when it waits for permission: its question comes after `PreToolUse`,
/// with nothing in between. So while a tool runs, its state is not known.
Change Antigravity(const std::string& event, const Json& input, double at) {
    if (event == "PreInvocation" || event == "PostToolUse") return To(AgentState::Working(at));
    if (event == "PreToolUse") {
        const Json& call = PartIn(input, "toolCall");
        const Json& questions = PartIn(PartIn(call, "args"), "questions");
        if (TextIn(call, "name") != "ask_question" || !questions.is_array() || questions.empty()) return To(std::nullopt);
        AgentQuestion question{TextIn(questions.front(), "question"), {}};
        if (question.text.empty()) return To(std::nullopt);
        if (const Json& options = PartIn(questions.front(), "options"); options.is_array())
            for (const Json& option : options)
                if (option.is_string()) question.choices.push_back(option.get<std::string>());
        return To(AgentState::Asking(std::move(question)));
    }
    // Background work of its own may still run.
    if (event == "Stop" && PartIn(input, "fullyIdle") != false) return To(AgentState::Done(std::nullopt));
    return {};
}

}

const std::vector<std::string>& Events(const std::string& agent) {
    static const std::map<std::string, std::vector<std::string>> kEvents = {
        {"claude", {"SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Notification", "Stop"}},
        {"codex", {"SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "Interrupt"}},
        {"copilot", {"sessionStart", "userPromptSubmitted", "preToolUse", "permissionRequest", "postToolUse", "postToolUseFailure", "agentStop"}},
        {"agy", {"SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"}},
    };
    static const std::vector<std::string> kNone;
    const auto found = kEvents.find(agent);
    return found == kEvents.end() ? kNone : found->second;
}

bool Save(std::string_view input, const std::string& agent, const std::string& event, const std::filesystem::path& file) {
    const std::string record = Dump({{"agent", agent}, {"event", event}, {"at", Now()}, {"input", ParseJson(input).value_or(Json::object())}});
    // An agent runs several hooks at once: each writes a file of its own, and puts it in place.
    const std::filesystem::path fresh = file.native() + L"." + std::to_wstring(GetCurrentProcessId());
    {
        std::ofstream out(fresh, std::ios::binary | std::ios::trunc);
        out.write(record.data(), std::streamsize(record.size()));
        out.close();
        if (!out) return false;
    }
    // While the host reads the one before, it cannot be replaced.
    for (int attempt = 0; attempt < 100; ++attempt) {
        if (MoveFileExW(fresh.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING)) return true;
        Sleep(5);
    }
    DeleteFileW(fresh.c_str());
    return false;
}

Change ChangeOf(const std::string& agent, const std::string& event, const Json& input, double at) {
    if (agent == "claude") return Claude(event, input, at);
    if (agent == "codex") return Codex(event, input, at);
    if (agent == "copilot") return Copilot(event, input, at);
    if (agent == "agy") return Antigravity(event, input, at);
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
