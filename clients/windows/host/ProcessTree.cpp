#include "ProcessTree.h"

#include <winsock2.h>
#include <ws2tcpip.h>

#include <iphlpapi.h>
#include <tlhelp32.h>

#include <algorithm>

#include "Files.h"
#include "Programs.h"
#include "Text.h"

namespace agentterm {

ProcessTree AllPrograms() {
    ProcessTree all;
    const OwnedHandle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    if (!snapshot) return all;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    for (BOOL more = Process32FirstW(snapshot.Get(), &entry); more; more = Process32NextW(snapshot.Get(), &entry)) all[entry.th32ProcessID] = {entry.th32ParentProcessID, entry.szExeFile};
    return all;
}

bool IsConsoleHost(const std::wstring& file) {
    return _wcsicmp(file.c_str(), L"conhost.exe") == 0 || _wcsicmp(file.c_str(), L"OpenConsole.exe") == 0;
}

std::set<DWORD> WithDescendants(const ProcessTree& all, const std::vector<DWORD>& programs) {
    std::multimap<DWORD, DWORD> children;
    for (const auto& [id, running] : all) children.emplace(running.parent, id);
    std::set<DWORD> found(programs.begin(), programs.end());
    std::vector<DWORD> next = programs;
    while (!next.empty()) {
        const auto [first, last] = children.equal_range(next.back());
        next.pop_back();
        for (auto child = first; child != last; ++child)
            // Each once: a number given to another program since can make a ring.
            if (found.insert(child->second).second) next.push_back(child->second);
    }
    return found;
}

DWORD ProgramInFront(const ProcessTree& all, DWORD program, const std::function<std::optional<uint64_t>(DWORD)>& started) {
    const auto isShell = [&](DWORD one) {
        const auto found = all.find(one);
        if (found == all.end()) return false;
        constexpr const wchar_t* kShells[] = {L"cmd.exe", L"powershell.exe", L"pwsh.exe", L"bash.exe", L"sh.exe", L"zsh.exe", L"nu.exe"};
        return std::any_of(std::begin(kShells), std::end(kShells), [&](const wchar_t* shell) { return _wcsicmp(found->second.file.c_str(), shell) == 0; });
    };
    std::set<DWORD> seen;
    while (isShell(program) && seen.insert(program).second) {
        const auto since = started(program);
        std::optional<DWORD> latest;
        uint64_t latestAt = 0;
        for (const auto& [id, running] : all) {
            if (running.parent != program || IsConsoleHost(running.file)) continue;
            const auto at = started(id);
            // One older than its parent is another's, whose number the parent has since.
            if (!at || (since && *at < *since) || (latest && *at <= latestAt)) continue;
            latest = id;
            latestAt = *at;
        }
        if (!latest) break;
        program = *latest;
    }
    return program;
}

namespace {

std::optional<uint64_t> StartOf(DWORD program) {
    const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, program));
    FILETIME created, exited, kernel, user;
    if (!process || !GetProcessTimes(process.Get(), &created, &exited, &kernel, &user)) return std::nullopt;
    return uint64_t(created.dwHighDateTime) << 32 | created.dwLowDateTime;
}

/// The folder a program is in, which Windows tells only of the one that asks: read where every
/// 64-bit program keeps it, in no header but the same since Windows Vista.
std::optional<std::string> FolderOf(DWORD program) {
    static_assert(sizeof(void*) == 8);
    constexpr ULONG kBasicInformation = 0;
    constexpr size_t kParametersInBlock = 0x20, kFolderInParameters = 0x38;
    struct Basic {
        LONG status;
        uint64_t block;
        uint64_t others[4];
    } basic{};
    struct Text {
        USHORT length, room;
        uint64_t characters;
    } text{};
    using Query = LONG(WINAPI*)(HANDLE, ULONG, void*, ULONG, ULONG*);
    static const auto query = reinterpret_cast<Query>(reinterpret_cast<void*>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtQueryInformationProcess")));
    const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, program));
    if (!query || !process || query(process.Get(), kBasicInformation, &basic, sizeof basic, nullptr) < 0 || basic.block == 0) return std::nullopt;
    const auto read = [&](uint64_t at, void* to, size_t count) {
        SIZE_T came = 0;
        return ReadProcessMemory(process.Get(), reinterpret_cast<const void*>(at), to, count, &came) && came == count;
    };
    uint64_t parameters = 0;
    if (!read(basic.block + kParametersInBlock, &parameters, sizeof parameters) || !read(parameters + kFolderInParameters, &text, sizeof text) || text.length == 0) return std::nullopt;
    std::wstring folder(text.length / sizeof(wchar_t), L'\0');
    if (!read(text.characters, folder.data(), folder.size() * sizeof(wchar_t))) return std::nullopt;
    return NormalizedPath(ToUtf8(folder));
}

/// `Table` is IPv4's or IPv6's, alike but for the addresses in them.
template <typename Table>
void AddPorts(ULONG family, const std::set<DWORD>& programs, std::set<int>& ports) {
    std::vector<uint64_t> room(1024);
    DWORD result = ERROR_INSUFFICIENT_BUFFER;
    // Others may listen between being told how large it is and asking again.
    for (int attempt = 0; attempt < 5 && result == ERROR_INSUFFICIENT_BUFFER; ++attempt) {
        ULONG size = ULONG(room.size() * sizeof(uint64_t));
        result = GetExtendedTcpTable(room.data(), &size, FALSE, family, TCP_TABLE_OWNER_PID_LISTENER, 0);
        if (result == ERROR_INSUFFICIENT_BUFFER) room.resize(size / sizeof(uint64_t) + 128);
    }
    if (result != NO_ERROR) return;
    const Table* table = reinterpret_cast<const Table*>(room.data());
    for (DWORD row = 0; row < table->dwNumEntries; ++row)
        if (programs.contains(table->table[row].dwOwningPid)) ports.insert(ntohs(u_short(table->table[row].dwLocalPort)));
}

}

std::optional<std::string> FolderInFront(DWORD program) {
    return FolderOf(ProgramInFront(AllPrograms(), program, StartOf));
}

std::set<int> ListeningPorts(const std::set<DWORD>& programs) {
    std::set<int> ports;
    AddPorts<MIB_TCPTABLE_OWNER_PID>(AF_INET, programs, ports);
    AddPorts<MIB_TCP6TABLE_OWNER_PID>(AF_INET6, programs, ports);
    return ports;
}

}
