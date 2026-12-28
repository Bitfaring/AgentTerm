// The app's own window, worked with the pointer as Windows tells of it. It runs on a window station
// of its own: nothing of it is seen, and the clipboard there is not the user's.
#include <winsock2.h>
#include <windows.h>

#include <objbase.h>
#include <uiautomation.h>
#include <wrl/client.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "Files.h"
#include "HostSignal.h"
#include "Programs.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;
using Microsoft::WRL::ComPtr;

namespace {

constexpr const wchar_t* kIsInside = L"AGENTTERM_TEST_IS_INSIDE";
constexpr auto kPatience = std::chrono::seconds(10);
constexpr DWORD kRunPatience = 100'000;

/// Runs this program again for one test, where nobody looks. All it starts ends with it.
void RunUnseen(const std::string& test) {
    const std::wstring name = L"AgentTermTests-" + std::to_wstring(GetCurrentProcessId());
    const HWINSTA before = GetProcessWindowStation();
    // Only an administrator may name one: Windows names it.
    const HWINSTA station = CreateWindowStationW(nullptr, 0, GENERIC_ALL, nullptr);
    CHECK(station != nullptr);
    if (!station) return;
    wchar_t stationName[256]{};
    GetUserObjectInformationW(station, UOI_NAME, stationName, sizeof stationName, nullptr);
    SetProcessWindowStation(station);
    const HDESK desktop = CreateDesktopW(name.c_str(), nullptr, nullptr, 0, GENERIC_ALL, nullptr);
    SetProcessWindowStation(before);
    CHECK(desktop != nullptr);

    const OwnedHandle job(CreateJobObjectW(nullptr, nullptr));
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job.Get(), JobObjectExtendedLimitInformation, &limits, sizeof limits);

    std::wstring place = std::wstring(stationName) + L"\\" + name;
    STARTUPINFOW how{};
    how.cb = sizeof how;
    how.lpDesktop = place.data();
    how.dwFlags = STARTF_USESTDHANDLES;
    how.hStdInput = GetStdHandle(STD_INPUT_HANDLE), how.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE), how.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    wchar_t program[1024];
    GetModuleFileNameW(nullptr, program, DWORD(std::size(program)));
    std::wstring command = L"\"" + std::wstring(program) + L"\" " + ToWide(test);
    PROCESS_INFORMATION made{};
    std::cout.flush();
    SetEnvironmentVariableW(kIsInside, L"1");
    const bool isMade = CreateProcessW(program, command.data(), nullptr, nullptr, TRUE, CREATE_SUSPENDED | CREATE_NO_WINDOW, nullptr, nullptr, &how, &made);
    SetEnvironmentVariableW(kIsInside, nullptr);
    CHECK(isMade);
    if (isMade) {
        const OwnedHandle process(made.hProcess), thread(made.hThread);
        CHECK(AssignProcessToJobObject(job.Get(), process.Get()));
        ResumeThread(thread.Get());
        DWORD status = STILL_ACTIVE;
        CHECK_EQUAL(WaitForSingleObject(process.Get(), kRunPatience), DWORD(WAIT_OBJECT_0));
        GetExitCodeProcess(process.Get(), &status);
        CHECK_EQUAL(status, DWORD(0));
    }
    if (desktop) CloseDesktop(desktop);
    CloseWindowStation(station);
}

uint16_t FreePort() {
    WSADATA about;
    WSAStartup(MAKEWORD(2, 2), &about);
    const SOCKET socket = ::socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in at{};
    at.sin_family = AF_INET;
    at.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int size = sizeof at;
    bind(socket, reinterpret_cast<sockaddr*>(&at), size);
    getsockname(socket, reinterpret_cast<sockaddr*>(&at), &size);
    closesocket(socket);
    return ntohs(at.sin_port);
}

template <typename Found>
Found Until(const std::function<Found()>& look) {
    const auto until = std::chrono::steady_clock::now() + kPatience;
    while (true) {
        if (Found found = look()) return found;
        if (std::chrono::steady_clock::now() > until) return Found{};
        Sleep(30);
    }
}

/// The app with a state, a home and a port of its own, and a hand on its pointer.
class App {
public:
    /// `place`: where the window was left the last time.
    explicit App(std::optional<RECT> place = std::nullopt) : folder_(std::filesystem::temp_directory_path() / ("agentterm-window-" + std::to_string(GetCurrentProcessId()))), port_(FreePort()) {
        std::filesystem::create_directories(folder_ / "home");
        std::filesystem::create_directories(folder_ / "state");
        // One that starts at once, and says the same everywhere.
        WriteText(folder_ / "state" / "settings.json", R"({"shell":{"program":"C:/Windows/System32/cmd.exe","startup":""}})");
        if (place) WriteText(folder_ / "state" / "windows-app.json", Json{{"place", {{"x", place->left}, {"y", place->top}, {"width", place->right - place->left}, {"height", place->bottom - place->top}}}}.dump());
        for (const wchar_t* name : {L"CLAUDE_CONFIG_DIR", L"CODEX_HOME", L"COPILOT_HOME"}) SetEnvironmentVariableW(name, nullptr);
        // None of the agents of this PC is found, so none is started.
        const std::wstring none = (folder_ / "home").wstring();
        SetEnvironmentVariableW(L"USERPROFILE", none.c_str());
        SetEnvironmentVariableW(L"APPDATA", none.c_str());
        SetEnvironmentVariableW(L"PATH", L"C:\\Windows\\System32;C:\\Windows");
        SetEnvironmentVariableW(L"AGENTTERM_HOME", none.c_str());
        SetEnvironmentVariableW(L"AGENTTERM_STATE_DIR", (folder_ / "state").wstring().c_str());
        SetEnvironmentVariableW(L"AGENTTERM_PORT", std::to_wstring(port_).c_str());
        SetEnvironmentVariableW(L"AGENTTERM_NO_ONBOARDING", L"1");
        SetEnvironmentVariableW(L"AGENTTERM_QUIET", L"1");
        STARTUPINFOW how{};
        how.cb = sizeof how;
        PROCESS_INFORMATION made{};
        const std::wstring program = (ProgramDirectory() / "AgentTerm.exe").wstring();
        std::wstring command = L"\"" + program + L"\"";
        if (!CreateProcessW(program.c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &how, &made)) throw std::runtime_error("AgentTerm.exe did not start");
        process_ = OwnedHandle(made.hProcess);
        CloseHandle(made.hThread);
        const std::wstring name = L"AgentTermWindow-" + std::to_wstring(port_);
        window_ = Until<HWND>([&] { return FindWindowW(name.c_str(), nullptr); });
        if (!window_) throw std::runtime_error("the window did not come");
        if (FAILED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&reader_)))) throw std::runtime_error("no UI Automation");
        scale_ = float(GetDpiForWindow(window_)) / 96;
    }
    ~App() {
        PostMessageW(window_, WM_CLOSE, 0, 0);
        WaitForSingleObject(process_.Get(), 5000);
        if (const OwnedHandle stop(OpenEventW(EVENT_MODIFY_STATE, FALSE, StopEventName(port_).c_str())); stop) SetEvent(stop.Get());
        for (int attempt = 0; attempt < 50; ++attempt) {
            std::error_code problem;
            std::filesystem::remove_all(folder_, problem);
            if (!problem) break;
            Sleep(100);
        }
    }

    struct Part {
        std::string name, value;
        CONTROLTYPEID kind = 0;
        bool isOn = false, isEnabled = false;
        /// In the window's own pixels.
        RECT area{};
        POINT Middle() const { return {(area.left + area.right) / 2, (area.top + area.bottom) / 2}; }
    };
    std::vector<Part> Parts(CONTROLTYPEID kind) {
        std::vector<Part> parts;
        // Nobody looks at this window, so Windows never asks for a picture of it by itself.
        SendMessageW(window_, WM_PAINT, 0, 0);
        ComPtr<IUIAutomationElement> root;
        ComPtr<IUIAutomationCondition> isOfKind;
        ComPtr<IUIAutomationElementArray> all;
        VARIANT wanted{};
        wanted.vt = VT_I4, wanted.lVal = kind;
        if (FAILED(reader_->ElementFromHandle(window_, &root)) || FAILED(reader_->CreatePropertyCondition(UIA_ControlTypePropertyId, wanted, &isOfKind))) return parts;
        if (FAILED(root->FindAll(TreeScope_Children, isOfKind.Get(), &all)) || !all) return parts;
        int count = 0;
        all->get_Length(&count);
        for (int index = 0; index < count; ++index) {
            ComPtr<IUIAutomationElement> one;
            BSTR name = nullptr;
            Part part{.kind = kind};
            if (FAILED(all->GetElement(index, &one)) || FAILED(one->get_CurrentName(&name)) || FAILED(one->get_CurrentBoundingRectangle(&part.area))) continue;
            part.name = ToUtf8(std::wstring(name, SysStringLen(name)));
            SysFreeString(name);
            BOOL isEnabled = FALSE;
            if (SUCCEEDED(one->get_CurrentIsEnabled(&isEnabled))) part.isEnabled = isEnabled;
            MapWindowPoints(nullptr, window_, reinterpret_cast<POINT*>(&part.area), 2);
            ComPtr<IUIAutomationSelectionItemPattern> choice;
            BOOL isOn = FALSE;
            if (SUCCEEDED(one->GetCurrentPatternAs(UIA_SelectionItemPatternId, IID_PPV_ARGS(&choice))) && choice && SUCCEEDED(choice->get_CurrentIsSelected(&isOn))) part.isOn = isOn;
            ComPtr<IUIAutomationValuePattern> text;
            BSTR value = nullptr;
            if (SUCCEEDED(one->GetCurrentPatternAs(UIA_ValuePatternId, IID_PPV_ARGS(&text))) && text && SUCCEEDED(text->get_CurrentValue(&value))) {
                part.value = ToUtf8(std::wstring(value, SysStringLen(value)));
                SysFreeString(value);
            }
            parts.push_back(part);
        }
        return parts;
    }
    std::optional<Part> Find(CONTROLTYPEID kind, const std::string& start) {
        return Until<std::optional<Part>>([&]() -> std::optional<Part> {
            for (const Part& part : Parts(kind))
                if (part.name.starts_with(start)) return part;
            return std::nullopt;
        });
    }
    /// The tabs of the strip, without the places at the window's left.
    std::vector<Part> Tabs() {
        auto tabs = Parts(UIA_TabItemControlTypeId);
        std::erase_if(tabs, [&](const Part& one) { return one.area.left < 46 * scale_; });
        return tabs;
    }
    /// The sessions in the list at the left.
    std::vector<Part> Rows() {
        auto rows = Parts(UIA_ListItemControlTypeId);
        std::erase_if(rows, [](const Part& one) { return one.name.find(", session") == std::string::npos; });
        return rows;
    }
    bool HasTabs(size_t count, size_t front) {
        return Until<bool>([&] {
            const auto tabs = Tabs();
            return tabs.size() == count && tabs[front].isOn;
        });
    }
    bool HasRowInFront(size_t place) {
        return Until<bool>([&] {
            const auto rows = Rows();
            return rows.size() > place && rows[place].isOn;
        });
    }

    void Tell(UINT message, POINT at, WPARAM held = 0) { SendMessageW(window_, message, held, MAKELPARAM(at.x, at.y)); }
    void Click(POINT at) {
        Tell(WM_MOUSEMOVE, at);
        Tell(WM_LBUTTONDOWN, at, MK_LBUTTON);
        Tell(WM_LBUTTONUP, at);
    }
    void RightClick(POINT at) {
        Tell(WM_RBUTTONDOWN, at, MK_RBUTTON);
        Tell(WM_RBUTTONUP, at);
    }
    void Drag(POINT from, POINT to) {
        Tell(WM_MOUSEMOVE, from);
        Tell(WM_LBUTTONDOWN, from, MK_LBUTTON);
        for (int step = 1; step <= 4; ++step) Tell(WM_MOUSEMOVE, {from.x + (to.x - from.x) * step / 4, from.y + (to.y - from.y) * step / 4}, MK_LBUTTON);
        Tell(WM_LBUTTONUP, to);
    }
    /// Clicks a button by how its name begins, where it is now.
    bool Press(const std::string& start) {
        const auto button = Find(UIA_ButtonControlTypeId, start);
        if (button) Click(button->Middle());
        return button.has_value();
    }
    /// Presses a key while others are held.
    void Key(WORD key, std::vector<WORD> held) {
        const DWORD here = GetCurrentThreadId(), there = GetWindowThreadProcessId(window_, nullptr);
        // One state of the keyboard for both: nothing is typed on this window station.
        CHECK(AttachThreadInput(here, there, TRUE));
        BYTE state[256]{};
        for (const WORD one : held) state[one] = 0x80;
        SetKeyboardState(state);
        const LPARAM about = 1 | LPARAM(MapVirtualKeyW(key, MAPVK_VK_TO_VSC)) << 16;
        SendMessageW(window_, WM_KEYDOWN, key, about);
        SendMessageW(window_, WM_KEYUP, key, about | 3LL << 30);
        const BYTE none[256]{};
        SetKeyboardState(const_cast<BYTE*>(none));
        AttachThreadInput(here, there, FALSE);
    }
    /// Picks from the menu of the app's sign in the notification area. False when it has no such item.
    bool PickInTray(const std::wstring& label) {
        // As Window.cpp has it: what Windows sends when the sign is pressed with the right button.
        constexpr UINT kTrayMessage = WM_APP + 2, kGetMenu = 0x01E1;
        PostMessageW(window_, kTrayMessage, 0, WM_RBUTTONUP);
        const HMENU menu = Until<HMENU>([] {
            const HWND shown = FindWindowW(L"#32768", nullptr);
            return shown ? reinterpret_cast<HMENU>(SendMessageW(shown, kGetMenu, 0, 0)) : nullptr;
        });
        if (!menu) return false;
        // Up from none is the last, and lines between are passed over.
        bool isThere = false;
        for (int index = GetMenuItemCount(menu) - 1; index >= 0 && !isThere; --index) {
            wchar_t text[128]{};
            GetMenuStringW(menu, UINT(index), text, int(std::size(text)), MF_BYPOSITION);
            if (!*text) continue;
            PostMessageW(window_, WM_KEYDOWN, VK_UP, 0);
            isThere = label == text;
        }
        PostMessageW(window_, WM_KEYDOWN, isThere ? VK_RETURN : VK_ESCAPE, 0);
        return isThere;
    }
    RECT Place() const {
        RECT place{};
        GetWindowRect(window_, &place);
        return place;
    }
    /// The process of the host, as it tells the next one.
    DWORD Host() const {
        const auto marker = ParseJson(ReadText(folder_ / "state" / ("host-" + std::to_string(port_) + ".json")).value_or(""));
        return marker && marker->is_object() ? marker->value("pid", DWORD(0)) : 0;
    }
    LONG Px(float size) const { return LONG(std::lround(size * scale_)); }

private:
    std::filesystem::path folder_;
    uint16_t port_;
    OwnedHandle process_;
    HWND window_ = nullptr;
    ComPtr<IUIAutomation> reader_;
    float scale_ = 1;
};

std::string Clipboard() {
    std::string text;
    if (!OpenClipboard(nullptr)) return text;
    if (const HANDLE memory = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* characters = static_cast<const wchar_t*>(GlobalLock(memory))) text = ToUtf8(characters);
        GlobalUnlock(memory);
    }
    CloseClipboard();
    return text;
}

void WorkTheWindow() {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    App app;
    // The bar has its last places once the host told of the agents.
    const std::string missing = "Claude Code is not installed";
    CHECK(app.Find(UIA_ButtonControlTypeId, missing).has_value());
    CHECK(app.Press("Shell"));
    CHECK(app.HasTabs(1, 0));
    CHECK(app.Press("Shell"));
    CHECK(app.HasTabs(2, 1));

    // A tab of the strip, then a row of the list.
    if (const auto tabs = app.Tabs(); tabs.size() == 2) app.Click(tabs[0].Middle());
    CHECK(app.HasTabs(2, 0));
    if (const auto rows = app.Rows(); rows.size() == 2) app.Click(rows[1].Middle());
    CHECK(app.HasRowInFront(1));

    // The Mac's keys, with Control for Command.
    app.Key('1', {VK_CONTROL});
    CHECK(app.HasTabs(2, 0));
    app.Key('2', {VK_CONTROL});
    CHECK(app.HasTabs(2, 1));
    app.Key(VK_OEM_4, {VK_CONTROL, VK_SHIFT});
    CHECK(app.HasTabs(2, 0));
    app.Key(VK_OEM_6, {VK_CONTROL, VK_SHIFT});
    CHECK(app.HasTabs(2, 1));
    app.Key('T', {VK_CONTROL});
    CHECK(app.HasTabs(3, 2));
    // At its prompt it is ended without a question.
    CHECK(Until<bool>([&] {
        const auto all = app.Parts(UIA_DocumentControlTypeId);
        return !all.empty() && all.front().value.find('>') != std::string::npos;
    }));
    app.Key('W', {VK_CONTROL});
    CHECK(Until<bool>([&] { return app.Tabs().size() == 2; }));
    app.Key('2', {VK_CONTROL});
    CHECK(app.HasTabs(2, 1));

    // The bar still answers after those: an agent that is not there says how to install it.
    CHECK(app.Press(missing));
    CHECK(app.Find(UIA_ButtonControlTypeId, "Look Again").has_value());
    CHECK(app.Press("Close"));

    // Text of the terminal is chosen and copied.
    const auto terminal = Until<std::optional<App::Part>>([&]() -> std::optional<App::Part> {
        for (const App::Part& part : app.Parts(UIA_DocumentControlTypeId))
            if (part.value.find("Microsoft Windows") != std::string::npos) return part;
        return std::nullopt;
    });
    CHECK(terminal.has_value());
    if (!terminal) return;
    const LONG line = terminal->area.top + app.Px(16);
    app.Drag({terminal->area.left + app.Px(9), line}, {terminal->area.right - app.Px(60), line});
    app.RightClick({terminal->area.left + app.Px(60), line});
    const auto copy = app.Find(UIA_ListItemControlTypeId, "Copy");
    CHECK(copy.has_value());
    if (copy) app.Click(copy->Middle());
    CHECK(Clipboard().starts_with("Microsoft Windows"));
}

void RestartTheHost() {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const LONG scale = LONG(GetDpiForSystem());
    const RECT left{40, 30, 40 + 980 * scale / 96, 30 + 620 * scale / 96};
    App app(left);
    CHECK(app.Find(UIA_ButtonControlTypeId, "Claude Code is not installed").has_value());
    // It opens where it was left, and as large.
    const RECT place = app.Place();
    CHECK(EqualRect(&place, &left));
    CHECK(app.Press("Shell"));
    CHECK(app.HasTabs(1, 0));
    // The speaker over a shell cannot be pressed; its key says that there is nothing to read.
    const auto speaker = app.Find(UIA_ButtonControlTypeId, "Read Answer Aloud");
    CHECK(speaker && !speaker->isEnabled && speaker->name.find("no agent is at work") != std::string::npos);
    app.Key('R', {VK_CONTROL, VK_SHIFT});
    CHECK(app.Press("OK"));

    const DWORD before = app.Host();
    CHECK(before != 0);
    CHECK(app.PickInTray(L"Restart Host…"));
    CHECK(app.Find(UIA_ButtonControlTypeId, "Cancel").has_value());
    // Beside the question there is nothing to press.
    app.Click({app.Px(20), app.Px(200)});
    CHECK(app.Press("Cancel"));
    CHECK(app.HasTabs(1, 0));
    CHECK_EQUAL(app.Host(), before);
    CHECK(app.PickInTray(L"Restart Host…"));
    CHECK(app.Press("Restart Host"));
    CHECK(Until<bool>([&] { return app.Host() != 0 && app.Host() != before; }));
    CHECK(Until<bool>([&] { return app.Tabs().empty(); }));
    CHECK(app.Press("Shell"));
    CHECK(app.HasTabs(1, 0));
}

}

TEST(TheWindowAnswersToThePointerAndTheKeys) {
    if (GetEnvironmentVariableW(kIsInside, nullptr, 0)) WorkTheWindow();
    else RunUnseen("TheWindowAnswersToThePointerAndTheKeys");
}

TEST(TheHostIsStartedAgainFromTheNotificationArea) {
    if (GetEnvironmentVariableW(kIsInside, nullptr, 0)) RestartTheHost();
    else RunUnseen("TheHostIsStartedAgainFromTheNotificationArea");
}
