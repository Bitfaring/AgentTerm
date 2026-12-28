#include <windows.h>

#include <shellapi.h>

#include "Channel.h"
#include "Files.h"
#include "Firewall.h"
#include "HostSignal.h"
#include "Log.h"
#include "Server.h"
#include "Text.h"

using namespace agentterm;

namespace {

constexpr int kInUse = 2, kStopped = 0, kFailed = 1;

/// Windows ends every program at sign-out or shutdown: that is a stop, not a death, and a window
/// is what is told of it.
LRESULT CALLBACK SessionWindow(HWND window, UINT message, WPARAM first, LPARAM second) {
    if (message == WM_ENDSESSION && first) {
        if (auto* server = reinterpret_cast<Server*>(GetWindowLongPtrW(window, GWLP_USERDATA))) server->Stop();
        return 0;
    }
    return DefWindowProcW(window, message, first, second);
}

int Serve() {
    StartLog("host");
    const OwnedHandle stop(CreateEventW(nullptr, TRUE, FALSE, StopEventName(LocalPort()).c_str()));
    Server server;
    if (const std::string problem = server.Start(); !problem.empty()) {
        Log("not started, as port " + std::to_string(LocalPort()) + " cannot be listened on: " + problem);
        return kInUse;
    }
    Log("started, release " + std::string(channel::kVersion) + ", on port " + std::to_string(server.Port()));

    WNDCLASSW kind{};
    kind.lpfnWndProc = SessionWindow;
    kind.hInstance = GetModuleHandleW(nullptr);
    kind.lpszClassName = L"AgentTermHost";
    RegisterClassW(&kind);
    const HWND window = CreateWindowExW(0, kind.lpszClassName, L"AgentTerm host", 0, 0, 0, 0, 0, nullptr, nullptr, kind.hInstance, nullptr);
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(&server));

    const HANDLE events[] = {stop.Get(), server.Broken()};
    while (true) {
        const DWORD woken = MsgWaitForMultipleObjects(2, events, FALSE, INFINITE, QS_ALLINPUT);
        if (woken == WAIT_OBJECT_0 + 2) {
            MSG message;
            while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
            continue;
        }
        SetWindowLongPtrW(window, GWLP_USERDATA, 0);
        server.Stop();
        const bool isAsked = woken == WAIT_OBJECT_0;
        Log(isAsked ? "stopped, as asked" : "stopped, to be started again");
        return isAsked ? kStopped : kFailed;
    }
}

}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    int count = 0;
    wchar_t** arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    // Run as an administrator by the app (`firewall::AskToAllow`), and does only this.
    if (count == 3 && std::wstring_view(arguments[1]) == L"--allow-devices") {
        const int port = _wtoi(arguments[2]);
        if (port <= 0 || port > 65535) return kFailed;
        return firewall::Allow((ProgramDirectory() / "agenttermd.exe").wstring(), uint16_t(port)).empty() ? 0 : kFailed;
    }
    // A crash dialog would keep a dead host, and its port, around.
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    // A host started by a program that ignores Control C would hand that down to every session, where
    // nothing could be stopped with it.
    SetConsoleCtrlHandler(nullptr, FALSE);
    try {
        return Serve();
    } catch (const std::exception& error) {
        Log(std::string("stopped: ") + error.what());
        return kFailed;
    }
}
