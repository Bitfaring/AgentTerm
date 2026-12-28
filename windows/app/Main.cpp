#include <windows.h>
#include <objbase.h>
#include <shellapi.h>

#include "Channel.h"
#include "CrashNote.h"
#include "Files.h"
#include "HostKeeper.h"
#include "Log.h"
#include "Programs.h"
#include "Text.h"
#include "Window.h"

namespace {

using namespace agentterm;

/// The pairing link the app was started with, if any.
std::string GivenLink() {
    int count = 0;
    wchar_t** arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    std::string link;
    for (int index = 1; arguments && index < count; ++index) {
        const std::string argument = ToUtf8(arguments[index]);
        const size_t colon = argument.find("://");
        if (colon != std::string::npos && channel::IsLinkScheme(argument.substr(0, colon))) link = argument;
    }
    LocalFree(arguments);
    return link;
}

/// The window that is there already comes to the front, with the link.
void ShowOther(const std::string& link) {
    HWND other = nullptr;
    // It may be only starting itself.
    for (int attempt = 0; attempt < 50 && !other; ++attempt) {
        other = FindWindowW(Window::ClassName().c_str(), nullptr);
        if (!other) Sleep(50);
    }
    if (!other) return;
    // It may be only in the notification area.
    if (!IsWindowVisible(other)) ShowWindow(other, SW_SHOW);
    if (IsIconic(other)) ShowWindow(other, SW_RESTORE);
    SetForegroundWindow(other);
    if (link.empty()) return;
    COPYDATASTRUCT data{Window::kLinkData, DWORD(link.size()), const_cast<char*>(link.data())};
    SendMessageW(other, WM_COPYDATA, 0, LPARAM(&data));
}

int Run(HINSTANCE instance, int how) {
    const std::string link = GivenLink();
    const OwnedHandle one(CreateMutexW(nullptr, FALSE, (L"Local\\" + Window::ClassName()).c_str()));
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        ShowOther(link);
        return 0;
    }
    StartLog("app");
    Log("started, release " + std::string(channel::kVersion));
    const auto noted = StateDirectory() / "crash.txt";
    const auto crash = CrashNote::Take(noted);
    if (crash) Log("it crashed the last time: " + crash->code + " at " + crash->where + ", release " + crash->release);
    CrashNote::Install(noted);
    // For as long as the program: what still tries to reach a host as it ends uses it.
    static HostKeeper keeper;
    Window window(instance, keeper);
    window.ReportStart(crash);
    window.Show(how);
    if (!link.empty()) window.OpenLink(link);
    MSG message;
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    Log("closed");
    return 0;
}

}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int how) {
    // The folder dialog needs it.
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    int status = 1;
    try {
        status = Run(instance, how);
    } catch (const std::exception& error) {
        Log(std::string("stopped: ") + error.what());
        MessageBoxW(nullptr, ToWide(std::string("AgentTerm cannot go on: ") + error.what() + "\n\nIts log is " + FromPath(StateDirectory() / "app.log") + ".").c_str(), ToWide(channel::kAppName).c_str(), MB_OK | MB_ICONERROR);
    }
    if (SUCCEEDED(com)) CoUninitialize();
    return status;
}
