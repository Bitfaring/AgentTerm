#pragma once
#include <windows.h>

#include <map>
#include <optional>
#include <string>
#include <vector>

#include "Protocol.h"

namespace agentterm {

/// Variables, whose names Windows compares whatever their case.
struct IgnoringCase {
    bool operator()(const std::wstring& a, const std::wstring& b) const { return _wcsicmp(a.c_str(), b.c_str()) < 0; }
};
using Environment = std::map<std::wstring, std::wstring, IgnoringCase>;

/// The user's environment as it is now, not as it was when the host started: a program installed
/// since is found.
Environment UserEnvironment();
/// What a session's program gets.
Environment SessionEnvironment();
std::wstring EnvironmentBlock(const Environment& environment);

/// Where a program is: its name looked for in PATH with the endings of PATHEXT, or a path as given.
std::optional<std::wstring> FindProgram(const std::wstring& name, const Environment& environment);

/// The agents AgentTerm starts, with where each is on this PC.
std::vector<AgentInfo> FindAgents();
/// "claude" of "claude --resume …"; nothing for a command that is no agent's.
std::optional<std::string> AgentOfCommand(const std::optional<std::string>& command);
/// Whether a program's file is an agent's: "claude.exe".
std::optional<std::string> AgentOfProgram(const std::wstring& file);

/// PowerShell 7 where there is one, or Windows' own.
std::string DefaultShell();
/// The shells there are to pick from, the default first.
std::vector<std::string> AvailableShells();
/// "PowerShell", "Git Bash", "WSL".
std::string ShellName(const std::string& program);
bool IsProgram(const std::string& path);

/// The command line of a shell, or of a command: an agent's program is started by itself, another
/// command by PowerShell, for which it is written.
std::wstring ShellCommandLine(const std::string& shell);
std::wstring CommandLineFor(const std::string& command, const Environment& environment);

/// What runs in a session, of the programs its own program started.
struct Descendants {
    /// Any that is no part of the shell.
    bool hasProgram = false;
    std::optional<std::string> agent;
};
/// Whether the agent that started this program serves many sessions, as Codex's shared server does
/// (`codex app-server`): it has the environment of the session that started it, which is then not
/// the one it works for.
bool IsStartedBySharedServer();
/// The same of a command line.
bool IsSharedServer(const std::wstring& commandLine);

/// Looked up once for all sessions, by the number of each one's program.
std::map<DWORD, Descendants> LookAtDescendants(const std::vector<DWORD>& programs);

}
