#include "StatusLine.h"

#include <windows.h>

#include "AgentFolders.h"
#include "Files.h"
#include "Json.h"
#include "Programs.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm::status_line {

namespace fs = std::filesystem;

namespace {

/// Set for a relay that another relay runs: it then runs no relay itself. The one name every build
/// reads: it is what stops two builds' relays running each other.
constexpr const char* kRelayedVariable = "AGENTTERM_STATUS_LINE_RELAYED";
/// One that hangs must not hang Claude Code's.
constexpr auto kPatience = std::chrono::seconds(5);

std::optional<std::string> TextIn(const Json& json, const char* key) {
    if (!json.is_object()) return std::nullopt;
    const auto found = json.find(key);
    return found != json.end() && found->is_string() && !found->get_ref<const std::string&>().empty() ? std::optional(found->get<std::string>()) : std::nullopt;
}

std::optional<double> NumberIn(const Json& json, const char* key) {
    if (!json.is_object()) return std::nullopt;
    const auto found = json.find(key);
    return found != json.end() && found->is_number() ? std::optional(found->get<double>()) : std::nullopt;
}

Json PartIn(const Json& json, const char* key) { return json.is_object() && json.contains(key) ? json[key] : Json::object(); }

/// The status line the user set up, looked for where Claude Code looks: the project's settings
/// first, then their own.
std::optional<std::string> UsersCommand(const std::optional<std::string>& project) {
    std::vector<fs::path> files;
    if (project) files = {ToPath(*project) / ".claude/settings.local.json", ToPath(*project) / ".claude/settings.json"};
    files.push_back(AgentFolders::OfUser().claude / "settings.json");
    for (const fs::path& file : files) {
        const auto text = ReadText(file);
        const auto settings = text ? ParseJson(*text) : std::nullopt;
        if (!settings) continue;
        const auto command = TextIn(PartIn(*settings, "statusLine"), "command");
        // Never ourselves: that would run without end.
        if (command && !IsAgentTerms(*command)) return command;
    }
    return std::nullopt;
}

std::string RunAsClaudeDoes(const std::string& command, const std::string& input) {
    std::optional<Ran> ran;
    if (const auto bash = GitBash()) {
        ran = RunLine(*bash, CommandLine(*bash, {L"-c", ToWide(command)}), kPatience, input);
    } else {
        const std::wstring shell = ToPath(DefaultShell()).wstring();
        ran = RunLine(shell, CommandLine(shell, {L"-NoLogo", L"-NoProfile", L"-NonInteractive", L"-Command", ToWide(command)}), kPatience, input);
    }
    return ran ? ran->output : std::string();
}

}

fs::path PreviousFile() { return StateDirectory() / "claude" / "previous-status-line.json"; }

bool IsAgentTerms(const std::string& command) {
    const std::string trimmed = Trim(command);
    return trimmed.find("agenttermd") != std::string::npos && (trimmed.ends_with(" statusline") || trimmed.find(" statusline ") != std::string::npos);
}

fs::path FailureFile(const fs::path& file) { return file.native() + L".failed"; }

std::optional<std::wstring> GitBash() {
    const auto exists = [](const fs::path& file) {
        std::error_code ignored;
        return fs::is_regular_file(file, ignored);
    };
    if (const auto given = Variable("CLAUDE_CODE_GIT_BASH_PATH"); given && exists(ToPath(*given))) return ToPath(*given).wstring();
    // Not a bash.exe of PATH: Windows' own is WSL's.
    if (const auto git = FindProgram(L"git", UserEnvironment()))
        for (const fs::path& root : {fs::path(*git).parent_path().parent_path(), fs::path(*git).parent_path().parent_path().parent_path()})
            if (exists(root / "bin" / "bash.exe")) return (root / "bin" / "bash.exe").wstring();
    return std::nullopt;
}

std::string Relay(const std::string& input, const std::optional<fs::path>& file) {
    const auto told = ParseJson(input);
    if (told && file) {
        std::error_code ignored;
        if (WriteText(*file, input))
            fs::remove(FailureFile(*file), ignored);
        else
            // For the host, which reports it: nobody sees what a status line says when it fails.
            WriteText(FailureFile(*file), "Windows did not let it be written (error " + std::to_string(GetLastError()) + ").");
    }
    const Json object = told.value_or(Json::object());
    auto project = TextIn(PartIn(object, "workspace"), "project_dir");
    if (!project) project = TextIn(object, "cwd");
    const auto kept = ReadText(PreviousFile());
    auto command = kept ? TextIn(ParseJson(*kept).value_or(Json::object()), "command") : std::nullopt;
    // Another build's relay, which this one took the place of, is run once; a relay it runs runs only
    // the user's.
    if (command && IsAgentTerms(*command) && Variable(kRelayedVariable)) command.reset();
    if (!command) command = UsersCommand(project);
    if (!command) return {};
    if (IsAgentTerms(*command)) SetEnvironmentVariableA(kRelayedVariable, "1");
    return RunAsClaudeDoes(*command, input);
}

std::optional<SessionUsage> UsageIn(const std::string& input) {
    const auto told = ParseJson(input);
    if (!told || !told->is_object()) return std::nullopt;
    SessionUsage usage;
    const Json model = PartIn(*told, "model");
    usage.model = TextIn(model, "display_name");
    if (!usage.model) usage.model = TextIn(model, "id");
    usage.effort = TextIn(PartIn(*told, "effort"), "level");
    const Json context = PartIn(*told, "context_window");
    if (const auto window = NumberIn(context, "context_window_size")) usage.contextWindow = int64_t(*window);
    double sent = 0;
    for (const char* key : {"input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"}) sent += NumberIn(PartIn(context, "current_usage"), key).value_or(0);
    if (sent > 0) usage.contextTokens = int64_t(sent);
    else if (const auto percent = NumberIn(context, "used_percentage"); percent && usage.contextWindow) usage.contextTokens = int64_t(*percent / 100 * double(*usage.contextWindow));
    const Json limits = PartIn(*told, "rate_limits");
    for (const auto& [key, minutes] : {std::pair{"five_hour", 300}, std::pair{"seven_day", 10080}}) {
        const Json limit = PartIn(limits, key);
        if (const auto used = NumberIn(limit, "used_percentage")) usage.limits.push_back({minutes, *used, NumberIn(limit, "resets_at")});
    }
    if (usage.IsEmpty()) return std::nullopt;
    return usage;
}

}
