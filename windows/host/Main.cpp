#include <windows.h>

#include <shellapi.h>

#include "Channel.h"
#include "Files.h"
#include "Firewall.h"
#include "HostMarker.h"
#include "HostSignal.h"
#include "Log.h"
#include "Server.h"
#include "Text.h"
#include "Watcher.h"

using namespace agentterm;

namespace {

using namespace host_exit;

/// Windows ends every program at sign-out or shutdown: that is a stop, not a death, and a window
/// is what is told of it.
LRESULT CALLBACK SessionWindow(HWND window, UINT message, WPARAM first, LPARAM second) {
    if (message == WM_ENDSESSION && first) {
        if (auto* server = reinterpret_cast<Server*>(GetWindowLongPtrW(window, GWLP_USERDATA))) server->Stop();
        return 0;
    }
    return DefWindowProcW(window, message, first, second);
}

int Serve(bool isAgain) {
    StartLog("host");
    // The one that died has been followed already, by a host that ended since.
    if (isAgain && !HostMarker::Read(HostMarker::File(LocalPort()))) return kStopped;
    const OwnedHandle stop(CreateEventW(nullptr, TRUE, FALSE, StopEventName(LocalPort()).c_str()));
    Server server;
    if (const std::string problem = server.Start(); !problem.empty()) {
        Log("not started, as port " + std::to_string(LocalPort()) + " cannot be listened on: " + problem);
        return kPortInUse;
    }
    if (server.KeepsDying()) {
        Log("not started, as the hosts before this one died one after another");
        return kKeepsDying;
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
    if (count == 3 && std::wstring_view(arguments[1]) == Watcher::kWatch) return Watcher::Watch(DWORD(_wtoi(arguments[2])));
    // Run as an administrator by the app (`firewall::AskToAllow`), and does only this.
    if (count == 3 && std::wstring_view(arguments[1]) == L"--allow-devices") {
        const int port = _wtoi(arguments[2]);
        if (port <= 0 || port > 65535) return kFailed;
        return firewall::Allow((ProgramDirectory() / "agenttermd.exe").wstring(), uint16_t(port)).empty() ? 0 : kFailed;
    }
    if (count == 2 && std::wstring_view(arguments[1]) == L"--forget-devices") return firewall::Forget().empty() ? 0 : kFailed;
    // A crash dialog would keep a dead host, and its port, around.
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    // A host started by a program that ignores Control C would hand that down to every session, where
    // nothing could be stopped with it.
    SetConsoleCtrlHandler(nullptr, FALSE);
    try {
        return Serve(count == 2 && std::wstring_view(arguments[1]) == Watcher::kAgain);
    } catch (const std::exception& error) {
        Log(std::string("stopped: ") + error.what());
        return kFailed;
    }
}
