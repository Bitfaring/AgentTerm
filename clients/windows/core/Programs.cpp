#include "Programs.h"

#include <algorithm>
#include <thread>

namespace agentterm {

std::wstring Quoted(std::wstring_view argument) {
    if (!argument.empty() && argument.find_first_of(L" \t\n\"") == std::wstring_view::npos) return std::wstring(argument);
    std::wstring line = L"\"";
    size_t backslashes = 0;
    for (const wchar_t character : argument) {
        // Backslashes count only before a quote.
        if (character == L'"') line.append(backslashes + 1, L'\\');
        backslashes = character == L'\\' ? backslashes + 1 : 0;
        line += character;
    }
    line.append(backslashes, L'\\');
    return line + L'"';
}

std::wstring CommandLine(const std::wstring& program, const std::vector<std::wstring>& arguments) {
    std::wstring line = Quoted(program);
    for (const std::wstring& argument : arguments) line += L" " + Quoted(argument);
    return line;
}

bool IsGuarded(HANDLE process) {
    PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY policy{};
    // A Windows that does not know of it has none.
    return GetProcessMitigationPolicy(process, ProcessRedirectionTrustPolicy, &policy, sizeof policy) && policy.EnforceRedirectionTrust;
}

OwnedHandle StartToStay(const std::wstring& program, const std::vector<std::wstring>& arguments, const std::wstring& folder) {
    std::wstring line = CommandLine(program, arguments);
    STARTUPINFOEXW how{};
    how.StartupInfo.cb = sizeof how;
    PROCESS_INFORMATION made{};
    // What Windows takes for the parent hands the guard on: Explorer, which has none.
    OwnedHandle parent;
    std::vector<uint8_t> storage;
    if (DWORD shell = 0; IsGuarded(GetCurrentProcess()) && GetWindowThreadProcessId(GetShellWindow(), &shell)) parent = OwnedHandle(OpenProcess(PROCESS_CREATE_PROCESS, FALSE, shell));
    HANDLE handed = parent.Get();
    if (handed) {
        SIZE_T size = 0;
        InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
        storage.resize(size);
        const auto list = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
        if (InitializeProcThreadAttributeList(list, 1, 0, &size)) {
            how.lpAttributeList = list;
            UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_PARENT_PROCESS, &handed, sizeof handed, nullptr, nullptr);
        }
    }
    const auto start = [&](DWORD flags) {
        flags |= CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS | EXTENDED_STARTUPINFO_PRESENT;
        if (!CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE, flags, nullptr, folder.c_str(), &how.StartupInfo, &made)) return false;
        CloseHandle(made.hThread);
        return true;
    };
    bool isStarted = start(CREATE_BREAKAWAY_FROM_JOB) || start(0);
    if (how.lpAttributeList) {
        DeleteProcThreadAttributeList(std::exchange(how.lpAttributeList, nullptr));
        // Guarded is better than not at all.
        if (!isStarted) isStarted = start(CREATE_BREAKAWAY_FROM_JOB) || start(0);
    }
    return isStarted ? OwnedHandle(made.hProcess) : OwnedHandle();
}

std::optional<Ran> Run(const std::wstring& program, const std::vector<std::wstring>& arguments, std::chrono::milliseconds patience) {
    return RunLine(program, CommandLine(program, arguments), patience);
}

std::optional<Ran> RunLine(const std::wstring& program, std::wstring line, std::chrono::milliseconds patience, std::optional<std::string_view> input, HANDLE stopping) {
    SECURITY_ATTRIBUTES inherited{sizeof inherited, nullptr, TRUE};
    HANDLE read = nullptr, write = nullptr;
    if (!CreatePipe(&read, &write, &inherited, 0)) return std::nullopt;
    const OwnedHandle reading(read);
    OwnedHandle writing(write);
    SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);
    const OwnedHandle nothing(CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherited, OPEN_EXISTING, 0, nullptr));
    OwnedHandle told, telling;
    if (input) {
        HANDLE from = nullptr, to = nullptr;
        if (!CreatePipe(&from, &to, &inherited, 0)) return std::nullopt;
        told = OwnedHandle(from);
        telling = OwnedHandle(to);
        SetHandleInformation(to, HANDLE_FLAG_INHERIT, 0);
    }

    // Only these go to the program: another started at the same moment must not hold a pipe open.
    HANDLE handed[] = {write, nothing.Get(), told.Get()};
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    std::vector<uint8_t> storage(size);
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof startup;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = input ? told.Get() : nothing.Get();
    startup.StartupInfo.hStdOutput = write;
    startup.StartupInfo.hStdError = nothing.Get();
    startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size)) return std::nullopt;
    UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handed, (input ? 3 : 2) * sizeof(HANDLE), nullptr, nullptr);
    PROCESS_INFORMATION started{};
    const BOOL isStarted = CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW | CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr, &startup.StartupInfo, &started);
    DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (!isStarted) return std::nullopt;
    const OwnedHandle process(started.hProcess), thread(started.hThread);
    // With all it starts, which ends with it when it takes too long.
    const OwnedHandle all(CreateJobObjectW(nullptr, nullptr));
    if (input) {
        // And when it is done: closed with this, the job ends whatever is still in it.
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limit{};
        limit.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(all.Get(), JobObjectExtendedLimitInformation, &limit, sizeof limit);
    }
    AssignProcessToJobObject(all.Get(), process.Get());
    ResumeThread(thread.Get());
    writing.Close();
    told.Close();

    Ran ran;
    std::thread reader([&] {
        char piece[4096];
        DWORD count = 0;
        while (ReadFile(read, piece, sizeof piece, &count, nullptr) && count > 0) ran.output.append(piece, count);
    });
    std::thread writer([&] {
        size_t at = 0;
        DWORD count = 0;
        while (input && at < input->size() && WriteFile(telling.Get(), input->data() + at, DWORD(std::min<size_t>(input->size() - at, 1 << 16)), &count, nullptr)) at += count;
        telling.Close();
    });
    const HANDLE waited[] = {process.Get(), stopping};
    const bool isDone = WaitForMultipleObjects(stopping ? 2 : 1, waited, FALSE, DWORD(patience.count())) == WAIT_OBJECT_0;
    if (!isDone && !TerminateJobObject(all.Get(), 1)) TerminateProcess(process.Get(), 1);
    // A child it left behind may hold the pipes: what it wrote itself is there by now.
    for (std::thread* one : {&writer, &reader}) {
        if (WaitForSingleObject(one->native_handle(), 500) != WAIT_OBJECT_0) CancelSynchronousIo(one->native_handle());
        one->join();
    }
    if (!isDone) return std::nullopt;
    GetExitCodeProcess(process.Get(), &ran.status);
    return ran;
}

}
