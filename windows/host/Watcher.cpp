#include "Watcher.h"

#include "Files.h"
#include "HostSignal.h"
#include "Log.h"
#include "WebSocket.h"

namespace agentterm {

namespace {

/// A window that is open starts the host at once, and tells the user when it cannot.
constexpr DWORD kWindowsTurn = 2000;

OwnedHandle StartSelf(const std::vector<std::wstring>& arguments) {
    const std::wstring program = (ProgramDirectory() / "agenttermd.exe").wstring();
    std::wstring line = CommandLine(program, arguments);
    STARTUPINFOW how{};
    how.cb = sizeof how;
    PROCESS_INFORMATION made{};
    const std::wstring folder = ToPath(HomeDirectory()).wstring();
    if (!CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE, CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS, nullptr, folder.c_str(), &how, &made)) return {};
    CloseHandle(made.hThread);
    return OwnedHandle(made.hProcess);
}

}

void Watcher::Start() {
    if (process_ && WaitForSingleObject(process_.Get(), 0) == WAIT_TIMEOUT) return;
    process_ = StartSelf({kWatch, std::to_wstring(GetCurrentProcessId())});
    if (!process_) Log("nothing will start the host again should it die: " + ErrorWords(GetLastError()));
}

void Watcher::Stop() {
    if (process_) TerminateProcess(process_.Get(), 0);
    process_.Close();
}

int Watcher::Watch(DWORD host) {
    const OwnedHandle process(OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, host));
    // One that is gone by now did not stop as asked: it would have ended this process first.
    if (process) {
        WaitForSingleObject(process.Get(), INFINITE);
        DWORD status = 0;
        if (!GetExitCodeProcess(process.Get(), &status) || status == host_exit::kStopped) return 0;
    }
    Sleep(kWindowsTurn);
    if (!IsHostRunning(LocalPort())) StartSelf({kAgain});
    return 0;
}

}
