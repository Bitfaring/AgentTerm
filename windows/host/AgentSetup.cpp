#include "AgentSetup.h"

#include <algorithm>
#include <set>
#include <stdexcept>

#include "AgentHooks.h"
#include "Channel.h"
#include "Files.h"
#include "StatusLine.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace fs = std::filesystem;

namespace {

/// The user's own settings keep the order they are in.
using Settings = nlohmann::ordered_json;

constexpr const char* kSharedServer = "daemon_auto_start";
constexpr auto kPatience = std::chrono::seconds(120);
/// Seconds a hook may take before its agent goes on without it.
constexpr int kHookTimeout = 10;

constexpr const char* kCodexNote =
    "Codex keeps hooks only in its config.toml, where each is added under a comment that says it is AgentTerm's, and asks to review them the next time it starts: trust them there.";
constexpr const char* kCopilotNote = "Copilot CLI reads hooks from files of their own: AgentTerm's is one of them, in its hooks folder.";
constexpr const char* kSharedServerNote =
    "Codex runs its sessions through one background server they share, where AgentTerm cannot tell one session from another. Install turns that off for all of Codex, with `codex features disable daemon_auto_start`, and stops the server when it runs, with `codex app-server daemon stop`: Codex sessions started through it before then may stop. Remove turns it on again.";
constexpr const char* kSharedServerRunning = "Codex's shared background server is still running, and Codex goes on using it. Install stops it, with `codex app-server daemon stop`.";
constexpr const char* kAntigravityNote = "Antigravity reads hooks from one file, where AgentTerm's are an entry with its name.";

fs::path SharedServerWasOn() { return StateDirectory() / "codex" / "shared-server-was-on"; }

/// A configuration file's text, or nothing when there is none. One that is there and cannot be read
/// is not taken for none: it would be written over.
std::optional<std::string> TextOf(const fs::path& file) {
    std::error_code ignored;
    if (!fs::exists(file, ignored)) return std::nullopt;
    auto text = ReadText(file);
    if (!text) throw std::runtime_error(FromPath(file) + " could not be read, so it was not changed.");
    return text;
}

void Write(const fs::path& file, const std::string& text) {
    if (!WriteThroughLinks(file, text)) throw std::runtime_error(FromPath(file) + " could not be written.");
}

Settings Parsed(const std::string& text) {
    if (Trim(text).empty()) return Settings::object();
    Settings settings = Settings::parse(text, nullptr, false);
    if (settings.is_discarded() || !settings.is_object()) throw std::runtime_error("Claude Code's settings.json is not plain JSON, so it was not changed.");
    if (settings.contains("hooks")) {
        const Settings& hooks = settings["hooks"];
        if (!hooks.is_object() || std::any_of(hooks.begin(), hooks.end(), [](const Settings& groups) { return !groups.is_array(); }))
            throw std::runtime_error("The hooks in Claude Code's settings.json are not in a form AgentTerm knows, so it was not changed.");
    }
    return settings;
}

std::string Written(const Settings& settings) { return settings.dump(2, ' ', false, Settings::error_handler_t::replace) + "\n"; }

/// One of this build's hooks: by its last argument, wherever the build's program is now.
bool IsOurs(const Settings& hook) {
    if (!hook.is_object()) return false;
    const auto args = hook.find("args");
    return args != hook.end() && args->is_array() && args->size() == 4 && (*args)[0] == "hook" && (*args)[1] == "claude" && (*args)[3] == std::string(channel::kSetupName);
}

Settings ClaudeHook(const std::string& tool, const std::string& event) {
    return {{"type", "command"}, {"command", tool}, {"args", {"hook", "claude", event, std::string(channel::kSetupName)}}, {"timeout", kHookTimeout}};
}

void TakeOut(Settings& settings) {
    if (!settings.contains("hooks")) return;
    Settings& hooks = settings["hooks"];
    std::vector<std::string> emptied;
    for (auto event = hooks.begin(); event != hooks.end(); ++event) {
        bool isEmptied = false;
        Settings left = Settings::array();
        for (Settings& group : event.value()) {
            if (group.is_object() && group.contains("hooks") && group["hooks"].is_array()) {
                Settings others = Settings::array();
                for (const Settings& hook : group["hooks"])
                    if (!IsOurs(hook)) others.push_back(hook);
                if (others.size() != group["hooks"].size()) {
                    isEmptied = true;
                    if (others.empty()) continue;
                    group["hooks"] = others;
                }
            }
            left.push_back(group);
        }
        if (isEmptied) event.value() = left;
        if (isEmptied && left.empty()) emptied.push_back(event.key());
    }
    for (const std::string& event : emptied) hooks.erase(event);
    if (!emptied.empty() && hooks.empty()) settings.erase("hooks");
}

void PutIn(Settings& settings, const std::string& tool) {
    TakeOut(settings);
    for (const std::string& event : hooks::Events("claude")) settings["hooks"][event].push_back({{"hooks", Settings::array({ClaudeHook(tool, event)})}});
}

bool Has(const Settings& settings, const std::string& tool) {
    return std::all_of(hooks::Events("claude").begin(), hooks::Events("claude").end(), [&](const std::string& event) {
        if (!settings.contains("hooks") || !settings["hooks"].contains(event)) return false;
        const Settings& groups = settings["hooks"][event];
        return std::any_of(groups.begin(), groups.end(), [&](const Settings& group) {
            if (!group.is_object() || !group.contains("hooks") || !group["hooks"].is_array()) return false;
            return std::find(group["hooks"].begin(), group["hooks"].end(), ClaudeHook(tool, event)) != group["hooks"].end();
        });
    });
}

std::string StatusLineOf(const Settings& settings) {
    const auto line = settings.find("statusLine");
    if (line == settings.end() || !line->is_object() || !line->contains("command") || !(*line)["command"].is_string()) return {};
    return (*line)["command"];
}

// ---- Codex's config.toml

std::string CodexMark(std::string_view name) { return "# AgentTerm's hook (" + std::string(name) + "),"; }

std::string CodexTable(const std::string& event) { return "[[hooks." + event + "]]"; }
std::string CodexCommand(const std::string& tool, const std::string& event) { return "hooks = [{ type = \"command\", command = \"" + tool + " hook codex " + event + "\" }]"; }

/// The two lines of a hook AgentTerm wrote, whichever build's program it runs.
bool IsCodexHook(const std::string& table, const std::string& command) {
    if (!table.starts_with("[[hooks.") || !table.ends_with("]]")) return false;
    const std::string event = table.substr(8, table.size() - 10);
    return !event.empty() && command.starts_with("hooks = [{ type = \"command\", command = \"") && command.ends_with(" hook codex " + event + "\" }]");
}

std::string LineEnd(const std::string& text) { return text.find("\r\n") != std::string::npos ? "\r\n" : "\n"; }

std::vector<std::string> Lines(const std::string& text) {
    std::vector<std::string> lines;
    for (size_t at = 0;;) {
        const size_t end = text.find('\n', at);
        std::string line = text.substr(at, end == std::string::npos ? std::string::npos : end - at);
        if (line.ends_with('\r')) line.pop_back();
        lines.push_back(std::move(line));
        if (end == std::string::npos) return lines;
        at = end + 1;
    }
}

}

std::string AgentSetup::WithClaudeHooks(const std::string& text, const std::string& tool) {
    Settings settings = Parsed(text);
    PutIn(settings, tool);
    return Written(settings);
}

std::string AgentSetup::WithoutClaudeHooks(const std::string& text) {
    Settings settings = Parsed(text);
    TakeOut(settings);
    return Written(settings);
}

bool AgentSetup::HasClaudeHooks(const std::string& text, const std::string& tool) { return Has(Parsed(text), tool); }

std::string AgentSetup::WithoutCodexHooks(const std::string& text) {
    const std::string mark = CodexMark(channel::kSetupName), end = LineEnd(text);
    const auto lines = Lines(text);
    std::string rest;
    bool isAfterHook = false;
    for (size_t index = 0; index < lines.size(); ++index) {
        // Each by its own three lines, wherever Codex has them now: it writes its own between them.
        if (index + 2 < lines.size() && lines[index].starts_with(mark) && IsCodexHook(lines[index + 1], lines[index + 2])) {
            index += 2;
            isAfterHook = true;
            continue;
        }
        // The empty line that set them apart goes with them.
        if (isAfterHook && lines[index].empty() && (rest.empty() || rest.ends_with(end + end))) continue;
        isAfterHook = false;
        rest += lines[index];
        if (index + 1 < lines.size()) rest += end;
    }
    if (rest == text) return text;
    while (rest.ends_with(end + end)) rest.resize(rest.size() - end.size());
    return rest == end ? std::string() : rest;
}

std::string AgentSetup::WithCodexHooks(const std::string& text, const std::string& tool) {
    const std::string end = LineEnd(text);
    std::string with = WithoutCodexHooks(text);
    if (!with.empty()) with += with.ends_with(end) ? end : end + end;
    for (const std::string& event : hooks::Events("codex"))
        with += CodexMark(channel::kSetupName) + " added by `" + tool + " setup codex`; `--remove` takes it out." + end + CodexTable(event) + end + CodexCommand(tool, event) + end;
    return with;
}

bool AgentSetup::HasCodexHooks(const std::string& text, const std::string& tool) {
    const auto lines = Lines(text);
    return std::all_of(hooks::Events("codex").begin(), hooks::Events("codex").end(), [&](const std::string& event) {
        for (size_t index = 1; index < lines.size(); ++index)
            if (lines[index - 1] == CodexTable(event) && lines[index] == CodexCommand(tool, event)) return true;
        return false;
    });
}

std::optional<bool> AgentSetup::Feature(const std::string& name, const std::string& output) {
    for (const std::string& line : Lines(output)) {
        std::vector<std::string> words;
        for (std::string& word : Split(ReplaceAll(line, "\t", " "), ' '))
            if (!word.empty()) words.push_back(std::move(word));
        if (words.size() < 2 || words.front() != name) continue;
        if (words.back() == "true") return true;
        if (words.back() == "false") return false;
    }
    return std::nullopt;
}

std::optional<std::string> AgentSetup::PlainPath(const fs::path& file) {
    const auto isPlain = [](const std::string& path) {
        return std::all_of(path.begin(), path.end(), [](char sign) { return isalnum(uint8_t(sign)) || std::string_view("/:._-~").find(sign) != std::string_view::npos; });
    };
    if (std::string path = FromPath(file); isPlain(path)) return path;
    wchar_t folder[MAX_PATH * 4];
    const DWORD length = GetShortPathNameW(file.parent_path().c_str(), folder, DWORD(std::size(folder)));
    if (length == 0 || length >= std::size(folder)) return std::nullopt;
    // The file's own name stays: by it a command is known to be AgentTerm's.
    std::string path = FromPath(fs::path(folder) / file.filename());
    return isPlain(path) ? std::optional(std::move(path)) : std::nullopt;
}

// ---- Asked and done

AgentSetup::AgentSetup(HANDLE stopping) : stopping_(stopping), folders_(AgentFolders::OfUser()), tool_(ProgramDirectory() / "agenttermd-cli.exe") {
    // Codex itself is to read what is written here, not the user's when this is a test's.
    if (Variable("AGENTTERM_HOME")) {
        std::error_code ignored;
        fs::create_directories(folders_.codex, ignored);
    }
    if (folders_.codex != ToPath(HomeDirectory()) / ".codex" || Variable("AGENTTERM_HOME")) SetEnvironmentVariableW(L"CODEX_HOME", folders_.codex.c_str());
}

std::optional<std::wstring> AgentSetup::Find(const std::string& agent) const { return FindProgram(ToWide(agent), UserEnvironment()); }

std::optional<std::string> AgentSetup::Problem(const std::string& agent) const {
    const auto found = problems_.find(agent);
    return found == problems_.end() ? std::nullopt : std::optional(found->second);
}

std::optional<Ran> AgentSetup::Ask(const std::wstring& program, const std::vector<std::wstring>& arguments) const {
    wchar_t folder[MAX_PATH];
    const std::wstring shell = std::wstring(folder, GetSystemDirectoryW(folder, MAX_PATH)) + L"\\cmd.exe";
    // By cmd, as npm's agents are scripts; with what goes wrong in what it says. The outer quotes are
    // cmd's own, taken off by /s.
    std::wstring line = Quoted(shell) + L" /d /s /c \"\"" + program + L"\"";
    for (const std::wstring& argument : arguments) line += L" " + argument;
    return RunLine(shell, line + L" 2>&1\"", kPatience, std::nullopt, stopping_);
}

void AgentSetup::Do(const std::wstring& program, const std::vector<std::wstring>& arguments) const {
    std::string what = ToUtf8(fs::path(program).stem().wstring());
    for (const std::wstring& argument : arguments) what += " " + ToUtf8(argument);
    const auto ran = Ask(program, arguments);
    if (!ran) throw std::runtime_error("`" + what + "` could not be run.");
    if (ran->status == 0) return;
    const std::string said = Trim(ran->output);
    throw std::runtime_error("`" + what + "` failed" + (said.empty() ? "." : ": " + said));
}

std::string AgentSetup::ToolFor(const std::string& agent) const {
    std::error_code ignored;
    if (!fs::exists(tool_, ignored)) throw std::runtime_error(FromPath(tool_) + " is missing: install AgentTerm again.");
    if (agent != "codex") return FromPath(tool_);
    const auto plain = PlainPath(tool_);
    if (!plain) throw std::runtime_error("Codex cannot run a hook from " + FromPath(tool_.parent_path()) + ", whose path has a space or another sign its shell takes for its own. Move AgentTerm to a folder without one, then install again.");
    return *plain;
}

std::string AgentSetup::StatusLineCommand() const {
    if (const auto plain = PlainPath(tool_)) return *plain + " statusline";
    // Claude Code runs it in Git Bash, or in PowerShell without one, where a quoted program needs its &.
    return (status_line::GitBash() ? "\"" : "& \"") + FromPath(tool_) + "\" statusline";
}

AgentSetupReport AgentSetup::Report() {
    AgentSetupReport report;
    for (const AgentInfo& agent : FindAgents()) report.agents.push_back(StateOf(agent));
    return report;
}

AgentSetupState AgentSetup::StateOf(const AgentInfo& agent) {
    AgentSetupState state{.agent = agent.id, .name = agent.name, .isInstalled = agent.path.has_value(), .problem = Problem(agent.id)};
    const auto plain = PlainPath(tool_);
    const std::string own = (plain ? *plain : "& \"" + FromPath(tool_) + "\"") + " setup " + agent.id;
    const std::string title = agent.id == "claude" ? "Its hooks and the status line:" : "Its hooks:";
    state.steps = {{title, own}};
    state.removeSteps = {{title, own + " --remove"}};
    if (agent.id == "codex") state.note = kCodexNote;
    if (agent.id == "copilot") state.note = kCopilotNote;
    if (agent.id == "agy") state.note = kAntigravityNote;
    if (!agent.path) return state;
    try {
        if (agent.id == "claude") {
            const Settings settings = Parsed(TextOf(folders_.claude / "settings.json").value_or(""));
            state.hooks = Has(settings, FromPath(tool_));
            const std::string line = StatusLineOf(settings);
            // Another build's runs the one it took the place of, this build's maybe: not known.
            if (line == StatusLineCommand() || !status_line::IsAgentTerms(line)) state.statusLine = line == StatusLineCommand();
            if (settings.value("disableAllHooks", Settings()) == true && !state.problem) state.problem = "Claude Code's hooks are all turned off, by `disableAllHooks` in its settings.json.";
            return state;
        }
        if (agent.id == "copilot") {
            state.hooks = TextOf(CopilotFile()) == CopilotHooks(FromPath(tool_));
            return state;
        }
        if (agent.id == "agy") {
            state.hooks = HasAntigravityHooks(TextOf(AntigravityFile()).value_or(""), FromPath(tool_));
            return state;
        }
        state.hooks = plain && HasCodexHooks(TextOf(folders_.codex / "config.toml").value_or(""), *plain);
    } catch (const std::exception& error) {
        if (!state.problem) state.problem = error.what();
        return state;
    }
    // The server its sessions share, in a Codex that has one: out of the way once Codex does not
    // start it by itself and it does not run. Running, it is used whatever the setting says.
    const std::wstring program = ToPath(*agent.path).wstring();
    const auto listed = Ask(program, {L"features", L"list"});
    const auto startsItself = listed ? Feature(kSharedServer, listed->output) : std::nullopt;
    if (!startsItself) return state;
    const bool isRunning = SharedServerRuns(program);
    state.sharedServerOff = !*startsItself && !isRunning;
    if (!*startsItself && isRunning && !state.problem) state.problem = kSharedServerRunning;
    state.note = std::string(kCodexNote) + " " + kSharedServerNote;
    state.steps.insert(state.steps.begin(), {"Its shared server off, with Codex's own command:", std::string("codex features disable ") + kSharedServer});
    if (isRunning) state.steps.insert(state.steps.begin() + 1, {"Its shared server stopped, with Codex's own command:", "codex app-server daemon stop"});
    state.removeSteps.insert(state.removeSteps.begin(), {"Its shared server on again, with Codex's own command:", std::string("codex features enable ") + kSharedServer});
    return state;
}

void AgentSetup::Install(const std::string& agent, Part part) {
    problems_.erase(agent);
    try {
        const auto program = Find(agent);
        if (!program) throw std::runtime_error("It is not installed on this PC.");
        if (agent == "claude") {
            AddClaude();
        } else if (agent == "codex") {
            // Codex's own command: Install runs it, AgentTerm's own command leaves it to the user.
            if (part == Part::All) TurnSharedServerOff(*program);
            AddCodex(*program);
        } else if (agent == "copilot") {
            Write(CopilotFile(), CopilotHooks(ToolFor(agent)));
        } else {
            Write(AntigravityFile(), WithAntigravityHooks(TextOf(AntigravityFile()).value_or(""), ToolFor(agent)));
        }
    } catch (const std::exception& error) {
        problems_[agent] = error.what();
    }
}

void AgentSetup::Remove(const std::string& agent, Part part) {
    problems_.erase(agent);
    try {
        if (agent == "claude") {
            RemoveClaude();
        } else if (agent == "codex") {
            RemoveCodex();
            if (const auto program = Find(agent); program && part == Part::All) TurnSharedServerOnAgain(*program);
        } else if (agent == "copilot") {
            std::error_code error;
            fs::remove(CopilotFile(), error);
            if (error) throw std::runtime_error(FromPath(CopilotFile()) + " could not be deleted.");
        } else if (agent == "agy") {
            const auto text = TextOf(AntigravityFile());
            if (!text) return;
            const std::string rest = WithoutAntigravityHooks(*text);
            std::error_code ignored;
            if (rest.empty()) fs::remove(AntigravityFile(), ignored);
            else if (rest != *text) Write(AntigravityFile(), rest);
        }
    } catch (const std::exception& error) {
        problems_[agent] = error.what();
    }
}

// ---- Claude Code

void AgentSetup::AddClaude() const {
    const fs::path file = folders_.claude / "settings.json";
    Settings settings = Parsed(TextOf(file).value_or(""));
    PutIn(settings, ToolFor("claude"));
    // What it takes the place of, to run after its own; another build's never over the user's own,
    // kept before: set up again after the other build, each would keep the other's.
    if (const std::string current = StatusLineOf(settings); !current.empty() && current != StatusLineCommand()) {
        const auto kept = TextOf(status_line::PreviousFile());
        const Settings previous = kept ? Settings::parse(*kept, nullptr, false) : Settings();
        const std::string keptCommand = previous.is_object() ? StatusLineOf({{"statusLine", previous}}) : std::string();
        const bool keepsTheUsers = !keptCommand.empty() && !status_line::IsAgentTerms(keptCommand);
        if (!(status_line::IsAgentTerms(current) && keepsTheUsers)) Write(status_line::PreviousFile(), Written(settings["statusLine"]));
    }
    settings["statusLine"] = {{"type", "command"}, {"command", StatusLineCommand()}};
    Write(file, Written(settings));
}

void AgentSetup::RemoveClaude() const {
    const fs::path file = folders_.claude / "settings.json";
    const auto text = TextOf(file);
    if (!text) return;
    Settings settings = Parsed(*text);
    const Settings before = settings;
    TakeOut(settings);
    const bool isLineOurs = StatusLineOf(settings) == StatusLineCommand();
    if (isLineOurs) {
        const auto kept = TextOf(status_line::PreviousFile());
        Settings previous = kept ? Settings::parse(*kept, nullptr, false) : Settings();
        if (previous.is_object()) settings["statusLine"] = std::move(previous);
        else settings.erase("statusLine");
    }
    if (settings != before) Write(file, Written(settings));
    std::error_code ignored;
    if (isLineOurs) fs::remove(status_line::PreviousFile(), ignored);
}

// ---- Codex

void AgentSetup::AddCodex(const std::wstring& program) const {
    const fs::path file = folders_.codex / "config.toml";
    const auto before = TextOf(file);
    Write(file, WithCodexHooks(before.value_or(""), ToolFor("codex")));
    // Read by Codex as it reads its own, or put back as it was.
    const auto checked = Ask(program, {L"features", L"list"});
    if (!checked || checked->status == 0) return;
    std::error_code ignored;
    if (before) Write(file, *before);
    else fs::remove(file, ignored);
    throw std::runtime_error("Codex could not read its configuration with AgentTerm's hooks in it, so it was left as it was: " + Trim(checked->output));
}

void AgentSetup::RemoveCodex() const {
    const fs::path file = folders_.codex / "config.toml";
    const auto text = TextOf(file);
    if (!text) return;
    if (const std::string rest = WithoutCodexHooks(*text); rest != *text) Write(file, rest);
}

// ---- Copilot CLI

fs::path AgentSetup::CopilotFile() const { return folders_.copilot / "hooks" / (std::string(channel::kSetupName) + ".json"); }

std::string AgentSetup::CopilotHooks(const std::string& tool) {
    Settings events = Settings::object();
    // Copilot runs it in PowerShell, where nothing in single quotes but the quote itself is a sign.
    for (const std::string& event : hooks::Events("copilot"))
        events[event] = Settings::array({{{"type", "command"}, {"powershell", "& '" + ReplaceAll(tool, "'", "''") + "' hook copilot " + event}, {"timeoutSec", kHookTimeout}}});
    return Written({{"version", 1}, {"hooks", events}});
}

// ---- Antigravity

namespace {

Settings AntigravityHooksIn(const std::string& text) {
    Settings all = Trim(text).empty() ? Settings::object() : Settings::parse(text, nullptr, false);
    if (all.is_discarded() || !all.is_object()) throw std::runtime_error("Antigravity's hooks.json is not plain JSON, so it was not changed.");
    return all;
}

Settings AntigravityHooks(const std::string& tool) {
    Settings events = Settings::object();
    // Antigravity runs it with cmd, which keeps the quotes of a program alone.
    const std::string program = AgentSetup::PlainPath(ToPath(tool)).value_or("\"" + tool + "\"");
    for (const std::string& event : hooks::Events("agy")) {
        const Settings hook = {{"type", "command"}, {"command", program + " hook agy " + event}, {"timeout", kHookTimeout}};
        events[event] = event.ends_with("ToolUse") ? Settings::array({{{"matcher", "*"}, {"hooks", Settings::array({hook})}}}) : Settings::array({hook});
    }
    return events;
}

}

std::string AgentSetup::WithAntigravityHooks(const std::string& text, const std::string& tool) {
    Settings all = AntigravityHooksIn(text);
    all[std::string(channel::kSetupName)] = AntigravityHooks(tool);
    return Written(all);
}

/// Empty when nothing else is in it.
std::string AgentSetup::WithoutAntigravityHooks(const std::string& text) {
    Settings all = AntigravityHooksIn(text);
    if (all.erase(std::string(channel::kSetupName)) == 0) return text;
    return all.empty() ? "" : Written(all);
}

bool AgentSetup::HasAntigravityHooks(const std::string& text, const std::string& tool) {
    const Settings all = AntigravityHooksIn(text);
    const auto ours = all.find(std::string(channel::kSetupName));
    return ours != all.end() && *ours == AntigravityHooks(tool);
}

// ---- Codex's shared server

bool AgentSetup::SharedServerRuns(const std::wstring& program) const {
    const auto said = Ask(program, {L"app-server", L"daemon", L"version"});
    if (!said) return false;
    for (const std::string& line : Lines(said->output)) {
        const size_t start = line.find('{');
        const auto json = start == std::string::npos ? std::nullopt : ParseJson(line.substr(start));
        if (json && json->is_object() && json->contains("status")) return (*json)["status"] == "running";
    }
    return false;
}

void AgentSetup::TurnSharedServerOff(const std::wstring& program) const {
    const auto listed = Ask(program, {L"features", L"list"});
    // A Codex that has none is asked nothing of it.
    const auto startsItself = listed ? Feature(kSharedServer, listed->output) : std::nullopt;
    if (!startsItself) return;
    if (*startsItself) {
        Do(program, {L"features", L"disable", ToWide(kSharedServer)});
        // For Remove to turn it on again: one the user had off is left off.
        Write(SharedServerWasOn(), "");
    }
    if (SharedServerRuns(program)) Do(program, {L"app-server", L"daemon", L"stop"});
}

void AgentSetup::TurnSharedServerOnAgain(const std::wstring& program) const {
    std::error_code ignored;
    if (!fs::exists(SharedServerWasOn(), ignored)) return;
    // The other build needs it off as much, while it is set up in Codex.
    if (TextOf(folders_.codex / "config.toml").value_or("").find(CodexMark(channel::kOtherSetupName)) != std::string::npos) return;
    const auto listed = Ask(program, {L"features", L"list"});
    if (listed && Feature(kSharedServer, listed->output) == false) Do(program, {L"features", L"enable", ToWide(kSharedServer)});
    fs::remove(SharedServerWasOn(), ignored);
}

}
