#include "UserPrograms.h"

#include <shellapi.h>
#include <tlhelp32.h>
#include <userenv.h>

#include <algorithm>
#include <filesystem>

#include "Files.h"
#include "Programs.h"
#include "Text.h"

namespace agentterm {

namespace fs = std::filesystem;

namespace {

struct KnownAgent {
    const char* id;
    const char* name;
};
constexpr KnownAgent kAgents[] = {{"claude", "Claude Code"}, {"codex", "Codex"}, {"agy", "Antigravity"}, {"copilot", "Copilot CLI"}};

std::wstring Value(const Environment& environment, const wchar_t* name) {
    const auto found = environment.find(name);
    return found == environment.end() ? std::wstring() : found->second;
}

std::vector<std::wstring> SplitWide(const std::wstring& text, wchar_t separator) {
    std::vector<std::wstring> parts;
    size_t start = 0;
    while (start <= text.size()) {
        const size_t end = std::min(text.find(separator, start), text.size());
        if (end > start) parts.push_back(text.substr(start, end - start));
        start = end + 1;
    }
    return parts;
}

bool IsFile(const std::wstring& path) {
    const DWORD attributes = GetFileAttributesW(path.c_str());
    // A program from the Microsoft Store is a link of a kind of its own, which has attributes all the same.
    return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring RegistryText(HKEY root, const wchar_t* key, const wchar_t* name) {
    wchar_t value[1024];
    DWORD size = sizeof value;
    if (RegGetValueW(root, key, name, RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS) return {};
    return value;
}

std::wstring SystemFolder() {
    wchar_t path[MAX_PATH];
    return {path, GetSystemDirectoryW(path, MAX_PATH)};
}

std::wstring WindowsPowerShell() { return SystemFolder() + L"\\WindowsPowerShell\\v1.0\\powershell.exe"; }

std::wstring Stem(const std::string& program) { return ToWide(ToLower(ToUtf8(ToPath(program).stem().wstring()))); }

}

Environment UserEnvironment() {
    Environment environment;
    const auto read = [&](const wchar_t* block) {
        for (const wchar_t* entry = block; *entry; entry += wcslen(entry) + 1) {
            // "=C:=C:\…", the folder of each drive, is no variable.
            const wchar_t* equals = wcschr(entry + 1, L'=');
            if (equals && *entry != L'=') environment[std::wstring(entry, equals)] = equals + 1;
        }
    };
    wchar_t* own = GetEnvironmentStringsW();
    read(own);
    FreeEnvironmentStringsW(own);
    HANDLE token = nullptr;
    void* block = nullptr;
    // A test's host has what the test gave it.
    if (!Variable("AGENTTERM_HOME") && OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY | TOKEN_DUPLICATE, &token) && CreateEnvironmentBlock(&block, token, FALSE)) {
        read(static_cast<const wchar_t*>(block));
        DestroyEnvironmentBlock(block);
    }
    if (token) CloseHandle(token);
    return environment;
}

Environment SessionEnvironment() {
    Environment environment = UserEnvironment();
    // When the host was itself started from an agent's terminal, that agent's marks would make a new
    // one think it is nested. Only those are taken out, not settings the user may have made.
    for (const wchar_t* name : {L"CLAUDECODE", L"CLAUDE_CODE_ENTRYPOINT", L"CLAUDE_CODE_CHILD_SESSION", L"AGENTTERM_EVENTS", L"AGENTTERM_USAGE", L"AGENTTERM_DEV_EVENTS", L"AGENTTERM_DEV_USAGE", L"WT_SESSION", L"WT_PROFILE_ID"}) environment.erase(name);
    environment[L"TERM"] = L"xterm-256color";
    environment[L"COLORTERM"] = L"truecolor";
    environment[L"TERM_PROGRAM"] = L"AgentTerm";
    return environment;
}

std::wstring EnvironmentBlock(const Environment& environment) {
    std::wstring block;
    for (const auto& [name, value] : environment) {
        block += name + L"=" + value;
        block += L'\0';
    }
    block += L'\0';
    return block;
}

std::optional<std::wstring> FindProgram(const std::wstring& name, const Environment& environment) {
    if (name.find_first_of(L"\\/") != std::wstring::npos) return IsFile(name) ? std::optional(name) : std::nullopt;
    std::vector<std::wstring> folders = SplitWide(Value(environment, L"PATH"), L';');
    // Where the agents' own installers put them, should PATH not have it yet.
    folders.push_back(Value(environment, L"USERPROFILE") + L"\\.local\\bin");
    folders.push_back(Value(environment, L"APPDATA") + L"\\npm");
    std::vector<std::wstring> endings = SplitWide(Value(environment, L"PATHEXT"), L';');
    if (endings.empty()) endings = {L".EXE", L".CMD", L".BAT"};
    if (fs::path(name).has_extension()) endings.insert(endings.begin(), L"");
    for (std::wstring folder : folders) {
        std::erase(folder, L'"');
        for (const std::wstring& ending : endings) {
            const std::wstring path = (fs::path(folder) / (name + ending)).wstring();
            if (IsFile(path)) return path;
        }
    }
    return std::nullopt;
}

std::vector<AgentInfo> FindAgents() {
    const Environment environment = UserEnvironment();
    std::vector<AgentInfo> agents;
    for (const KnownAgent& known : kAgents) {
        AgentInfo agent{known.id, known.name, std::nullopt};
        if (const auto path = FindProgram(ToWide(known.id), environment)) agent.path = FromPath(*path);
        agents.push_back(std::move(agent));
    }
    return agents;
}

static std::optional<std::string> KnownId(const std::string& name) {
    for (const KnownAgent& known : kAgents)
        if (SameIgnoringCase(name, known.id)) return known.id;
    return std::nullopt;
}

std::optional<std::string> AgentOfCommand(const std::optional<std::string>& command) {
    if (!command) return std::nullopt;
    const std::string trimmed = Trim(*command);
    return KnownId(FromPath(ToPath(trimmed.substr(0, trimmed.find_first_of(" \t"))).stem()));
}

std::optional<std::string> AgentOfProgram(const std::wstring& file) {
    return KnownId(ToUtf8(fs::path(file).stem().wstring()));
}

std::string DefaultShell() {
    const auto found = FindProgram(L"pwsh", UserEnvironment());
    return FromPath(found ? *found : WindowsPowerShell());
}

std::vector<std::string> AvailableShells() {
    std::vector<std::wstring> shells;
    if (const auto found = FindProgram(L"pwsh", UserEnvironment())) shells.push_back(*found);
    shells.push_back(WindowsPowerShell());
    shells.push_back(SystemFolder() + L"\\cmd.exe");
    for (const HKEY root : {HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE}) {
        const std::wstring git = RegistryText(root, L"SOFTWARE\\GitForWindows", L"InstallPath");
        if (!git.empty()) {
            shells.push_back(git + L"\\bin\\bash.exe");
            break;
        }
    }
    // wsl.exe is on every Windows, without a Linux to start in it.
    if (!RegistryText(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Lxss", L"DefaultDistribution").empty()) shells.push_back(SystemFolder() + L"\\wsl.exe");
    std::vector<std::string> found;
    for (const std::wstring& shell : shells)
        if (IsFile(shell)) found.push_back(FromPath(shell));
    return found;
}

std::string ShellName(const std::string& program) {
    const std::wstring stem = Stem(program);
    if (stem == L"pwsh" || stem == L"powershell") return "PowerShell";
    if (stem == L"cmd") return "Command Prompt";
    if (stem == L"bash") return "Git Bash";
    if (stem == L"wsl") return "WSL";
    return ToUtf8(ToPath(program).stem().wstring());
}

bool IsProgram(const std::string& path) {
    const std::wstring file = ToPath(path).wstring();
    return IsFile(file) && _wcsicmp(fs::path(file).extension().c_str(), L".exe") == 0;
}

std::wstring ShellCommandLine(const std::string& shell) {
    const std::wstring stem = Stem(shell), program = ToPath(shell).wstring();
    if (stem == L"pwsh" || stem == L"powershell") return CommandLine(program, {L"-NoLogo"});
    if (stem == L"bash") return CommandLine(program, {L"--login", L"-i"});
    return CommandLine(program, {});
}

std::wstring CommandLineFor(const std::string& command, const Environment& environment) {
    const std::wstring trimmed = ToWide(Trim(command));
    const size_t space = trimmed.find_first_of(L" \t");
    const std::wstring first = trimmed.substr(0, space), rest = space == std::wstring::npos ? L"" : trimmed.substr(space);
    if (AgentOfCommand(command)) {
        if (const auto program = FindProgram(first, environment)) {
            const std::wstring ending = fs::path(*program).extension().wstring();
            if (_wcsicmp(ending.c_str(), L".exe") == 0) return Quoted(*program) + rest;
            // npm's are scripts. The outer quotes are cmd's own, taken off by /s.
            return Quoted(SystemFolder() + L"\\cmd.exe") + L" /d /s /c \"\"" + *program + L"\"" + rest + L"\"";
        }
    }
    return CommandLine(ToPath(DefaultShell()).wstring(), {L"-NoLogo", L"-Command", trimmed});
}

namespace {

struct Running {
    DWORD parent;
    std::wstring file;
};

std::map<DWORD, Running> AllPrograms() {
    std::map<DWORD, Running> all;
    const OwnedHandle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    if (!snapshot) return all;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    for (BOOL more = Process32FirstW(snapshot.Get(), &entry); more; more = Process32NextW(snapshot.Get(), &entry)) all[entry.th32ProcessID] = {entry.th32ParentProcessID, entry.szExeFile};
    return all;
}

/// How a program was started. Windows has it since 8.1, in no header.
std::wstring CommandLineOf(DWORD program) {
    constexpr ULONG kCommandLine = 60;
    struct Text {
        USHORT length, room;
        wchar_t* characters;
    };
    using Query = LONG(WINAPI*)(HANDLE, ULONG, void*, ULONG, ULONG*);
    static const auto query = reinterpret_cast<Query>(reinterpret_cast<void*>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtQueryInformationProcess")));
    const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, program));
    if (!query || !process) return {};
    ULONG size = 0;
    query(process.Get(), kCommandLine, nullptr, 0, &size);
    std::vector<uint64_t> room(size / sizeof(uint64_t) + 1);
    if (size < sizeof(Text) || query(process.Get(), kCommandLine, room.data(), size, &size) < 0) return {};
    const Text* text = reinterpret_cast<const Text*>(room.data());
    return {text->characters, text->length / sizeof(wchar_t)};
}

}

bool IsSharedServer(const std::wstring& commandLine) {
    int count = 0;
    wchar_t** words = CommandLineToArgvW(commandLine.c_str(), &count);
    if (!words) return false;
    const bool isOne = std::any_of(words + 1, words + std::max(count, 1), [](const wchar_t* word) { return std::wstring_view(word) == L"app-server"; });
    LocalFree(words);
    return isOne;
}

bool IsStartedBySharedServer() {
    const auto all = AllPrograms();
    DWORD one = GetCurrentProcessId();
    // Past the shell that only ran its command line, and what npm puts between.
    for (int step = 0; step < 6; ++step) {
        const auto self = all.find(one);
        if (self == all.end()) return false;
        one = self->second.parent;
        const auto parent = all.find(one);
        if (parent == all.end()) return false;
        if (AgentOfProgram(parent->second.file)) return IsSharedServer(CommandLineOf(one));
    }
    return false;
}

std::map<DWORD, Descendants> LookAtDescendants(const std::vector<DWORD>& programs) {
    std::map<DWORD, Descendants> found;
    for (const DWORD program : programs) found[program];
    if (programs.empty()) return found;
    const auto all = AllPrograms();
    for (const auto& [id, running] : all) {
        // Up to the program of a session. A number may have been given to another program since,
        // which would make a ring: so many steps at most.
        DWORD above = running.parent;
        for (int step = 0; step < 32 && above != 0; ++step) {
            const auto session = found.find(above);
            if (session != found.end()) {
                const auto shell = all.find(above);
                const bool isOfShell = _wcsicmp(running.file.c_str(), L"conhost.exe") == 0 || _wcsicmp(running.file.c_str(), L"OpenConsole.exe") == 0 ||
                    // Git Bash starts another of itself, and so does WSL.
                    (shell != all.end() && _wcsicmp(running.file.c_str(), shell->second.file.c_str()) == 0);
                if (!isOfShell) session->second.hasProgram = true;
                if (const auto agent = AgentOfProgram(running.file)) session->second.agent = agent;
                break;
            }
            const auto parent = all.find(above);
            if (parent == all.end()) break;
            above = parent->second.parent;
        }
    }
    return found;
}

}
