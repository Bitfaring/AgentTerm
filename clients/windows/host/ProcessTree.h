#pragma once
#include <windows.h>

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace agentterm {

struct RunningProgram {
    DWORD parent = 0;
    /// "node.exe".
    std::wstring file;
};
/// Every program of the PC, by its number.
using ProcessTree = std::map<DWORD, RunningProgram>;
ProcessTree AllPrograms();

/// What Windows puts between a terminal and its program.
bool IsConsoleHost(const std::wstring& file);

/// Those programs, and all they started.
std::set<DWORD> WithDescendants(const ProcessTree& all, const std::vector<DWORD>& programs);

/// The program in front of a terminal whose own program is `program`: what was started last in its
/// shell, or the shell at its prompt. Windows does not say it, as a Unix terminal does. `started`
/// tells when a program was, and nothing of one that is gone.
DWORD ProgramInFront(const ProcessTree& all, DWORD program, const std::function<std::optional<uint64_t>(DWORD)>& started);
/// The folder that one is in now, as a path it writes is often relative to it. PowerShell does not
/// go to the folder it shows at its prompt, but starts its programs there.
std::optional<std::string> FolderInFront(DWORD program);

/// The TCP ports that these programs listen on.
std::set<int> ListeningPorts(const std::set<DWORD>& programs);

}
