#pragma once
#include <filesystem>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "AgentFolders.h"
#include "Agents.h"
#include "Programs.h"
#include "Protocol.h"

namespace agentterm {

/// Puts AgentTerm's hooks in an agent's own configuration when the user asks, and takes them out.
/// As clients/Sources/AgentTermHost/Agents/AgentSetup.swift, but for Claude Code's: there is no plugin here, they
/// are in its `settings.json`, beside the user's own.
///
/// - Claude Code: `settings.json`, each hook with its program and arguments apart (`args`), so that
///   no shell takes its path apart, and the last argument saying whose it is; and its status line,
///   of which the user's own is kept and run after AgentTerm's (`status_line`).
/// - Codex: `config.toml`, each hook under a comment that says whose it is. Codex runs it with
///   `cmd /C "…"` and spoils any quote in it, so its path has to be one without a space. Its shared
///   server is turned off: with it, a session's hooks are not that session's.
/// - Copilot CLI: a file of AgentTerm's own in its `hooks` folder, which it reads beside any other's.
/// - Antigravity: an entry with this build's name in its `config/hooks.json`.
///
/// Each build has its own (`channel::kSetupName`) and takes out only its own. Used from one thread.
class AgentSetup {
public:
    /// What Install and Remove do; or without what the agent has a command of its own for, as
    /// `agenttermd-cli setup` does.
    enum class Part { All, Own };

    /// `stopping`: once set, no agent is waited for any more.
    explicit AgentSetup(HANDLE stopping = nullptr);
    AgentSetupReport Report();
    void Install(const std::string& agent, Part part = Part::All);
    void Remove(const std::string& agent, Part part = Part::All);
    /// Why the last of the two did not work.
    std::optional<std::string> Problem(const std::string& agent) const;

    // For the tests: what is written, of what was there.

    /// Codex's configuration with this build's hooks, run by `tool`, and without them.
    static std::string WithCodexHooks(const std::string& text, const std::string& tool);
    static std::string WithoutCodexHooks(const std::string& text);
    static bool HasCodexHooks(const std::string& text, const std::string& tool);
    /// Claude Code's settings the same, as text. Throws `std::runtime_error` in words for the user
    /// when they are not what can be added to.
    static std::string WithClaudeHooks(const std::string& settings, const std::string& tool);
    static std::string WithoutClaudeHooks(const std::string& settings);
    static bool HasClaudeHooks(const std::string& settings, const std::string& tool);
    /// The file Copilot CLI reads.
    static std::string CopilotHooks(const std::string& tool);
    /// Antigravity's hooks.json, which may hold others' too. Throws as for Claude Code's.
    static std::string WithAntigravityHooks(const std::string& text, const std::string& tool);
    static std::string WithoutAntigravityHooks(const std::string& text);
    static bool HasAntigravityHooks(const std::string& text, const std::string& tool);

    /// Whether a feature is on, in what `codex features list` printed; nothing when it has none.
    static std::optional<bool> Feature(const std::string& name, const std::string& output);
    /// A file's path with its folder's short names where it has a space or another sign a shell
    /// takes for its own. Nothing when Windows has none for it.
    static std::optional<std::string> PlainPath(const std::filesystem::path& file);

private:
    const HANDLE stopping_;
    std::optional<std::wstring> Find(const std::string& agent) const;
    AgentSetupState StateOf(const AgentInfo& agent);
    std::optional<Ran> Ask(const std::wstring& program, const std::vector<std::wstring>& arguments) const;
    void Do(const std::wstring& program, const std::vector<std::wstring>& arguments) const;
    void AddClaude() const;
    void RemoveClaude() const;
    void AddCodex(const std::wstring& program) const;
    void RemoveCodex() const;
    std::filesystem::path CopilotFile() const;
    std::filesystem::path AntigravityFile() const { return folders_.gemini / "config" / "hooks.json"; }
    void TurnSharedServerOff(const std::wstring& program) const;
    void TurnSharedServerOnAgain(const std::wstring& program) const;
    bool SharedServerRuns(const std::wstring& program) const;
    std::string StatusLineCommand() const;
    std::string ToolFor(const std::string& agent) const;

    const AgentFolders folders_;
    const std::filesystem::path tool_;
    std::map<std::string, std::string> problems_;
};

}
