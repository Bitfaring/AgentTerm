#include "Programs.h"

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

std::optional<Ran> Run(const std::wstring& program, const std::vector<std::wstring>& arguments, std::chrono::milliseconds patience) {
    SECURITY_ATTRIBUTES inherited{sizeof inherited, nullptr, TRUE};
    HANDLE read = nullptr, write = nullptr;
    if (!CreatePipe(&read, &write, &inherited, 0)) return std::nullopt;
    const OwnedHandle reading(read);
    OwnedHandle writing(write);
    SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);
    const OwnedHandle nothing(CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherited, OPEN_EXISTING, 0, nullptr));

    // Only these two go to the program: another started at the same moment must not hold the pipe open.
    HANDLE handed[] = {write, nothing.Get()};
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    std::vector<uint8_t> storage(size);
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof startup;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = nothing.Get();
    startup.StartupInfo.hStdOutput = write;
    startup.StartupInfo.hStdError = nothing.Get();
    startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size)) return std::nullopt;
    UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handed, sizeof handed, nullptr, nullptr);
    std::wstring line = CommandLine(program, arguments);
    PROCESS_INFORMATION started{};
    const BOOL isStarted = CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr, &startup.StartupInfo, &started);
    DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (!isStarted) return std::nullopt;
    const OwnedHandle process(started.hProcess), thread(started.hThread);
    writing.Close();

    Ran ran;
    std::thread reader([&] {
        char piece[4096];
        DWORD count = 0;
        while (ReadFile(read, piece, sizeof piece, &count, nullptr) && count > 0) ran.output.append(piece, count);
    });
    const bool isDone = WaitForSingleObject(process.Get(), DWORD(patience.count())) == WAIT_OBJECT_0;
    if (!isDone) TerminateProcess(process.Get(), 1);
    // A child it left behind may hold the pipe: what it wrote itself is there by now.
    if (WaitForSingleObject(reader.native_handle(), 500) != WAIT_OBJECT_0) CancelSynchronousIo(reader.native_handle());
    reader.join();
    if (!isDone) return std::nullopt;
    GetExitCodeProcess(process.Get(), &ran.status);
    return ran;
}

}
