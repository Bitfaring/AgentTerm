#include <windows.h>
#include <imm.h>

#include "Window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <uiautomation.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Pairing.h"
#include "SpokenAnswer.h"
#include "Text.h"

namespace agentterm {

namespace {

Reports::Send SendingOfThisBuild() {
    const auto service = Reports::ServiceOfThisBuild();
    return service ? Reports::To(*service) : nullptr;
}

constexpr UINT kWorkMessage = WM_APP + 1, kTrayMessage = WM_APP + 2, kReadMessage = WM_APP + 3;
constexpr UINT_PTR kSecondTimer = 2, kSelectTimer = 3, kTipTimer = 4, kNoticeTimer = 5;
/// The line of the time they still stay goes smoothly.
constexpr UINT kNoticeEvery = 50;
/// The ways to this PC are looked at again after so many seconds.
constexpr int kWaysEvery = 3;
/// The one sign of the app in the notification area.
constexpr UINT kTrayIcon = 1;
/// A usual window, and the smallest there is room to work in.
constexpr float kUsualWidth = 1440, kUsualHeight = 860, kSmallestWidth = 940, kSmallestHeight = 540;
constexpr UINT kTipDelay = 600, kSelectEvery = 40;
/// Work of others is left for later after this long, and a picture is due after this long.
constexpr ULONGLONG kWorkFor = 12, kPictureEvery = 16;

int FrameHeight(HWND window) {
    const UINT dpi = GetDpiForWindow(window);
    return GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

Point PointOf(LPARAM second) { return {float(GET_X_LPARAM(second)), float(GET_Y_LPARAM(second))}; }

}

std::wstring Window::ClassName() { return L"AgentTermWindow-" + std::to_wstring(LocalPort()); }

Window::Window(HINSTANCE instance, HostKeeper& keeper) : keeper_(keeper), looks_(Preferences::Load()), reports_(SendingOfThisBuild(), looks_.reporting) {
    const std::wstring name = ClassName();
    WNDCLASSEXW kind{sizeof kind};
    kind.lpfnWndProc = Receive;
    kind.hInstance = instance;
    kind.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
    kind.hCursor = nullptr;
    kind.lpszClassName = name.c_str();
    kind.style = CS_DBLCLKS;
    RegisterClassExW(&kind);
    fieldBrush_ = CreateSolidBrush(RGB(theme::kField.red, theme::kField.green, theme::kField.blue));

    const ToWindow toWindow = Box();
    // Made, the window tells at once of a place of its own, which is kept as where it is.
    const auto left = looks_.place;
    CreateWindowExW(0, name.c_str(), ToWide(channel::kAppName).c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, nullptr, nullptr, instance, this);
    if (!window_) throw std::runtime_error("the window could not be made: " + std::to_string(GetLastError()));
    mailbox_->window = window_;
    SetScale(GetDpiForWindow(window_));
    const BOOL isDark = TRUE;
    DwmSetWindowAttribute(window_, DWMWA_USE_IMMERSIVE_DARK_MODE, &isDark, sizeof isDark);
    DragAcceptFiles(window_, TRUE);
    // No larger than leaves something of the screen around it.
    MONITORINFO screen{sizeof screen};
    GetMonitorInfoW(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &screen);
    const Point usual{std::min(Px(kUsualWidth), float(screen.rcWork.right - screen.rcWork.left) * 0.92f), std::min(Px(kUsualHeight), float(screen.rcWork.bottom - screen.rcWork.top) * 0.92f)};
    SetWindowPos(window_, nullptr, 0, 0, int(usual.x), int(usual.y), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    if (left) {
        const RECT area{left->x, left->y, left->x + left->width, left->y + left->height};
        // Its screen may be gone.
        if (MonitorFromRect(&area, MONITOR_DEFAULTTONULL)) {
            // Twice: going to a screen of another scale sizes it anew.
            for (int time = 0; time < 2; ++time) SetWindowPos(window_, nullptr, left->x, left->y, left->width, left->height, SWP_NOZORDER | SWP_NOACTIVATE);
            looks_.place = left;
        }
    }
    accessible_ = std::make_unique<Accessibility>(window_, [this] { return Parts(); }, toWindow);
    reports_.SetClient(looks_.reportClient);
    keeper_.died = [toWindow, this] { toWindow([this] { reports_.HostDied(); }); };
    local_ = std::make_unique<HostModel>(keeper_, toWindow, looks_, EventsOf(std::make_shared<std::string>()));
    if (!paired_.Problem().empty()) failure_ = paired_.Problem();
    if (!looks_.host.empty()) ShowComputer(looks_.host);
    SetTimer(window_, kSecondTimer, 1000, nullptr);
    // Said when Windows' own bar was started anew, without the signs that were in it.
    trayMade_ = RegisterWindowMessageW(L"TaskbarCreated");
    AddTrayIcon();
    if (!Variable("AGENTTERM_QUIET")) notifications_ = std::make_unique<Notifications>(toWindow, [this](const Notifications::Response& response) { Respond(response); });
}

Window::~Window() {
    WritePreferences();
    std::deque<std::function<void()>> left;
    {
        const std::lock_guard lock(mailbox_->mutex);
        mailbox_->window = nullptr;
        left.swap(mailbox_->posted);
    }
    if (window_) DestroyWindow(window_);
    if (fieldFont_) DeleteObject(fieldFont_);
    if (codeFont_) DeleteObject(codeFont_);
    if (fieldBrush_) DeleteObject(fieldBrush_);
}

void Window::Show(int how) {
    ShowWindow(window_, looks_.place && looks_.place->isMaximized ? SW_SHOWMAXIMIZED : how);
    UpdateWindow(window_);
}

HostModel::Events Window::EventsOf(std::shared_ptr<std::string> computer) {
    return {
        .changed = [this] { Changed(); },
        .failed = [this](const std::string& words) { Fail(words); },
        .paired =
            [this, computer](PairedHost host) {
                const bool isNew = std::exchange(*computer, host.id).empty();
                if (const std::string problem = paired_.Put(host); !problem.empty()) Fail(problem);
                if (!isNew || !pairing_) return;
                // It is the one shown from now on. Moved, not in the middle of its own event.
                Post([this, id = host.id] {
                    if (!pairing_) return;
                    CloseFind();
                    ForgetToasts();
                    remote_ = std::move(pairing_);
                    looks_.host = id;
                    SavePreferences();
                    ClosePanel();
                    UpdateLookedAt();
                });
            },
        .alert = [this, computer](const HostModel::Told& told) { Alert(*computer, told); },
        .noticed = [this](const std::string& words) {
            if (accessible_) accessible_->Say(words);
        },
        .unknown = [this] {
            // Where the app opens the next time: not at one that does not let it in.
            looks_.host.clear();
            SavePreferences();
        },
        .handled = [this, computer](uint64_t id) {
            asked_.erase({*computer, id});
            if (notifications_) notifications_->Remove(*computer, id);
        },
        .arranged = [this] { KeepSplits(); },
        .copied = [this](const std::string& text) { PutInClipboard(text); },
        .stateInFront = [this](const std::optional<AgentState>& before, const std::optional<AgentState>& now) { StateInFront(before, now); },
        .setUp = [this] { Post([this] { OfferOnboarding(); }); },
        .report = [this](const ReportedEvent& event) { Report(event); },
    };
}

void Window::Dictate() {
    // As if the user pressed Windows+H: there is no other way to open it.
    INPUT keys[4]{};
    const WORD codes[] = {VK_LWIN, 'H', 'H', VK_LWIN};
    for (int at = 0; at < 4; ++at) {
        keys[at].type = INPUT_KEYBOARD;
        keys[at].ki.wVk = codes[at];
        if (at > 1) keys[at].ki.dwFlags = KEYEVENTF_KEYUP;
    }
    if (reader_) reader_->Stop();
    SetFocus(window_);
    if (SendInput(4, keys, sizeof(INPUT)) != 4) Fail("Windows did not let voice typing be opened. Press Windows+H.");
    Changed();
}

std::string Window::AnswerInFront() {
    const SessionInfo* front = Host().Selected();
    return front && front->state && front->state->kind == AgentState::Kind::Done ? front->state->said.value_or("") : std::string();
}

std::string Window::WhyNoAnswer() {
    const SessionInfo* front = Host().Selected();
    std::string agent = front ? front->AgentId() : std::string();
    if (const auto& known = Host().Agents(); known)
        for (const AgentInfo& one : *known)
            if (one.id == agent) agent = one.name;
    return WhyNothingToRead(agent, front ? front->state : std::nullopt, front ? front->link : std::nullopt);
}

void Window::ToggleReading() {
    if (reader_ && reader_->IsReading()) return reader_->Stop(), Changed();
    const std::string answer = AnswerInFront();
    // By its key: the button cannot be pressed then.
    if (answer.empty()) return Fail(WhyNoAnswer());
    if (!reader_) reader_ = std::make_unique<AnswerReader>(window_, kReadMessage);
    readOf_ = Host().Selected()->LayoutId();
    if (const std::string problem = reader_->Read(answer); !problem.empty()) Fail(problem);
    Changed();
}

void Window::StateInFront(const std::optional<AgentState>& before, const std::optional<AgentState>& now) {
    // The user answered, or it works again: what it said before is read no further.
    if (reader_) reader_->Stop();
    // Not what was said before this window knew the session.
    if (!before || !now || now->kind != AgentState::Kind::Done || now->said.value_or("").empty()) return;
    if (!looks_.readsAnswers || !isActive_ || place_ != Place::Sessions) return;
    // A session used from another device is read there.
    if (const OpenTerminal* open = Host().Shown(); !open || !open->isDriver) return;
    if (!reader_) reader_ = std::make_unique<AnswerReader>(window_, kReadMessage);
    readOf_ = Host().Selected() ? Host().Selected()->LayoutId() : std::string();
    if (const std::string problem = reader_->Read(*now->said); !problem.empty() && problem != AnswerReader::kOnlyCode) Fail(problem);
}

void Window::StopReadingOfAnother() {
    if (!reader_ || !reader_->IsReading()) return;
    const SessionInfo* front = Host().Selected();
    if (!front || front->LayoutId() != readOf_) reader_->Stop();
}

void Window::KeepSplits() {
    // Told while it is only being made, too.
    for (const HostModel* host : {local_.get(), remote_.get()})
        if (host) looks_.splits[host->Id()] = host->Splits();
    SavePreferences();
}

void Window::ShowPlace(Place place, bool isToggling) {
    CloseFind();
    if (place == place_) {
        if (isToggling) looks_.showsFolders = !looks_.showsFolders, SavePreferences();
        return Changed();
    }
    place_ = place;
    focused_.clear();
    // Its list is what one goes there for.
    looks_.showsFolders = true;
    popover_.reset();
    if (place == Place::Settings) return ShowSettings(SettingsTab::General);
    DropField(Field::Startup);
    DropField(Field::Program);
    startupShown_.reset();
    isOtherProgram_ = false;
    SetFocus(window_);
    UpdateLookedAt();
    Changed();
}

void Window::ShowSettings(SettingsTab tab) {
    CloseFind();
    place_ = Place::Settings;
    looks_.showsFolders = true;
    UpdateLookedAt();
    settingsTab_ = tab;
    settingsScroll_ = 0;
    if (tab == SettingsTab::Hooks) Host().AskForSetup();
    if (tab == SettingsTab::Permissions) CheckPermissions();
    Changed();
}

// ---- The notification area

void Window::AddTrayIcon() {
    // A test's app leaves nothing where the user looks.
    if (Variable("AGENTTERM_QUIET")) return;
    NOTIFYICONDATAW icon{sizeof icon};
    icon.hWnd = window_;
    icon.uID = kTrayIcon;
    icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    icon.uCallbackMessage = kTrayMessage;
    icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1));
    wcsncpy_s(icon.szTip, ToWide(channel::kAppName).c_str(), _TRUNCATE);
    isTrayShown_ = Shell_NotifyIconW(NIM_ADD, &icon) != FALSE;
}

void Window::Alert(const std::string& computer, const HostModel::Told& told) {
    // What an agent says was read out as its notice came.
    if (accessible_ && !told.state) accessible_->Say(told.title);
    if (!looks_.notifies) return;
    const HostModel* host = ModelOf(computer);
    const std::string on = computer.empty() ? std::string("this PC") : host ? host->Name() : std::string("another computer");
    const std::string folder = FromPath(ToPath(told.folder).filename());
    const Notifications::Toast toast{computer, told.id, told.title, told.text, folder.empty() ? on : folder + " on " + on, told.choices, told.takesReply};
    Log("told of notice " + std::to_string(told.id));
    if (told.session && told.state) asked_[{computer, told.id}] = {*told.session, *told.state};
    if (notifications_ && notifications_->Post(toast)) return;
    alerted_ = toast;
    if (!isTrayShown_) return;
    NOTIFYICONDATAW icon{sizeof icon};
    icon.hWnd = window_;
    icon.uID = kTrayIcon;
    icon.uFlags = NIF_INFO;
    icon.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
    icon.hBalloonIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1));
    wcsncpy_s(icon.szInfoTitle, ToWide(toast.title).c_str(), _TRUNCATE);
    // Without a text Windows shows nothing.
    wcsncpy_s(icon.szInfo, ToWide(toast.text.empty() ? toast.place : toast.text).c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &icon);
}

void Window::Respond(const Notifications::Response& response) {
    const std::string& computer = response.toast.host;
    const auto kept = asked_.extract({computer, response.toast.id});
    HostModel* host = ModelOf(computer);
    if (!host) {
        // Of a computer that is not connected to any more.
        if (response.kind == Notifications::Response::Kind::Dismissed) return;
        const PairedHost* of = paired_.Find(computer);
        ShowAgain();
        return Fail("That notification is of " + (of ? of->name : std::string("another computer")) + ", which is not the computer on screen: switch to it to answer or open it.");
    }
    if (response.kind == Notifications::Response::Kind::Dismissed) return host->DismissNotice(response.toast.id);
    if (response.kind == Notifications::Response::Kind::Answered && !kept.empty()) return host->Answer(kept.mapped().first, kept.mapped().second, response.text);
    ShowAgain();
    if (host != &Host()) ShowComputer({});
    if (kept.empty()) return host->DismissNotice(response.toast.id);
    ShowPlace(Place::Sessions, false);
    if (const SessionInfo* session = host->Find(kept.mapped().first)) host->Select(*session);
}

HostModel* Window::ModelOf(const std::string& computer) {
    if (computer.empty()) return local_.get();
    return remote_ && remote_->Id() == computer ? remote_.get() : nullptr;
}

void Window::UpdateLookedAt() {
    const bool isShown = isActive_ && place_ == Place::Sessions;
    if (local_) local_->SetLookedAt(isShown && !remote_);
    if (remote_) remote_->SetLookedAt(isShown);
}

void Window::ShowAgain() {
    ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(window_);
}

void Window::TrayMenu() {
    HostModel& host = Host();
    std::vector<std::function<void()>> acts;
    const HMENU menu = CreatePopupMenu();
    const auto add = [&](const std::string& label, std::function<void()> act, UINT flags = 0) {
        acts.push_back(std::move(act));
        AppendMenuW(menu, MF_STRING | flags | (acts.back() ? 0u : MF_GRAYED), acts.size(), ToWide(ReplaceAll(label, "&", "&&")).c_str());
    };
    const auto divide = [&] { AppendMenuW(menu, MF_SEPARATOR, 0, nullptr); };
    const std::string name(channel::kAppName);
    add("Open " + name, [this] { ShowAgain(); }, MF_DEFAULT);
    divide();
    const auto& sessions = host.Sessions();
    add(sessions.empty() ? "No sessions running" : sessions.size() == 1 ? "1 session running" : std::to_string(sessions.size()) + " sessions running", nullptr);
    for (const SessionInfo& session : sessions)
        add(session.DisplayName(), [this, act = With(session, [this](const SessionInfo& one) { Host().Select(one); })] { ShowAgain(), ShowPlace(Place::Sessions, false), act(); });
    divide();
    if (host.Agents())
        for (const AgentInfo& agent : *host.Agents())
            if (agent.path) add("New " + agent.name, [this, agent] { ShowAgain(), Start(&agent); });
    add("New Shell", [this] { ShowAgain(), Start(nullptr); });
    divide();
    if (local_->State() == HostLink::State::Connected) add("Keep PC Awake", [this] { local_->SetKeepAwake(!local_->KeepsAwake()); }, local_->KeepsAwake() ? MF_CHECKED : 0);
    if (const auto& until = local_->AwakeOptions().until; until && local_->State() == HostLink::State::Connected && local_->KeepsAwake()) add("Until " + ClockTime(*until), nullptr);
    divide();
    add("Pair Device…", remote_ ? nullptr : std::function<void()>([this] { ShowAgain(), OpenPanel(Panel::PairDevice); }));
    add("Settings and Permissions…", [this] { ShowAgain(), ShowPlace(Place::Settings, false); });
    divide();
    add("Restart Host…", remote_ ? nullptr : std::function<void()>([this] { ShowAgain(), AskToRestartHost(); }));
    add("Quit " + name, [this] { Quit(); });
    POINT at{};
    GetCursorPos(&at);
    // Without it the menu stays when something else is clicked.
    SetForegroundWindow(window_);
    const int chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, at.x, at.y, 0, window_, nullptr);
    DestroyMenu(menu);
    if (chosen > 0 && acts[size_t(chosen - 1)]) acts[size_t(chosen - 1)]();
}

void Window::CloseWindow() {
    KeepPlace();
    SavePreferences();
    WritePreferences();
    // A window with nothing to bring it back would only be gone.
    if (looks_.staysInTray && isTrayShown_ && !isLeaving_) ShowWindow(window_, SW_HIDE);
    else Quit();
}

void Window::Quit() {
    isLeaving_ = true;
    KeepPlace();
    SavePreferences();
    WritePreferences();
    // The sessions go on in the host.
    DestroyWindow(window_);
}

void Window::WatchNotices() {
    FloatingNotices& notices = Host().Notices();
    const double now = Now();
    const auto shown = notices.All();
    bool goesOn = false;
    for (const auto& one : shown) {
        const bool isOver = !HasModal() && noticesArea_.Contains(pointer_) && std::any_of(noticePlaces_.begin(), noticePlaces_.end(), [&](const auto& place) { return place.first == one.notice.id && place.second.Contains(pointer_); });
        notices.Hover(one.notice.id, isOver, now);
        goesOn |= one.goes.has_value();
    }
    if (notices.Expire(now)) Changed();
    if (goesOn && !shown.empty()) SetTimer(window_, kNoticeTimer, kNoticeEvery, nullptr);
    else KillTimer(window_, kNoticeTimer);
}

void Window::ForgetToasts() {
    if (!remote_) return;
    // They could not be answered any more.
    if (notifications_) notifications_->RemoveOf(remote_->Id());
    std::erase_if(asked_, [&](const auto& one) { return one.first.first == remote_->Id(); });
}

void Window::ShowComputer(const std::string& id) {
    const PairedHost* host = id.empty() ? nullptr : paired_.Find(id);
    CloseFind();
    ForgetToasts();
    remote_.reset();
    if (host) remote_ = std::make_unique<HostModel>(*host, Box(), looks_, EventsOf(std::make_shared<std::string>(id)));
    looks_.host = host ? id : std::string();
    SavePreferences();
    UpdateLookedAt();
    Changed();
}

void Window::PairComputer(const std::string& link) {
    const auto info = PairingInfo::Of(link);
    if (!info) {
        pairProblem_ = "That is not a pairing link. Copy it with Copy Pairing Link under the code on the other computer.";
        return Changed();
    }
    pairProblem_.clear();
    pairing_ = std::make_unique<HostModel>(*info, Box(), looks_, EventsOf(std::make_shared<std::string>()));
    Changed();
}

void Window::OpenLink(const std::string& link) {
    const auto info = PairingInfo::Of(link);
    // Asked first: a web page can open one.
    const auto pair = [this, link] { OpenPanel(Panel::PairComputer), PairComputer(link); };
    if (!info) return pair();
    const std::string at = (info->routes.empty() ? std::string("an address it does not name") : info->routes.front().host) + ", port " + std::to_string(info->port);
    question_ = Question{"Pair with “" + info->name + "”?", "A link asks to pair this PC with " + at + ". Pair only with a computer of yours that is showing a pairing code now.", "Pair", pair, false};
    Changed();
}

void Window::Fail(const std::string& words) {
    failure_ = words;
    if (accessible_) accessible_->Say(words);
    Changed();
}

void Window::WritePreferences() {
    if (std::exchange(isUnsaved_, false)) looks_.Save();
}

void Window::Mailbox::Post(std::function<void()> work) {
    const std::lock_guard lock(mutex);
    if (!window) return;
    posted.push_back(std::move(work));
    if (!std::exchange(isWakeSent, true)) PostMessageW(window, kWorkMessage, 0, 0);
}

void Window::DoPosted() {
    const ULONGLONG start = GetTickCount64();
    while (true) {
        std::function<void()> work;
        {
            const std::lock_guard lock(mailbox_->mutex);
            if (mailbox_->posted.empty()) {
                mailbox_->isWakeSent = false;
                break;
            }
            work = std::move(mailbox_->posted.front());
            mailbox_->posted.pop_front();
        }
        work();
        if (GetTickCount64() - start < kWorkFor) continue;
        // The keys, the pointer and the picture have their turn too.
        PostMessageW(window_, kWorkMessage, 0, 0);
        break;
    }
    // Windows asks for a picture only when nothing else is to do, which a program that writes
    // without a pause never lets happen.
    if (isDirty_ && GetTickCount64() - paintedAt_ >= kPictureEvery) UpdateWindow(window_);
}

void Window::Changed() {
    if (isDirty_) return;
    isDirty_ = true;
    InvalidateRect(window_, nullptr, FALSE);
}

void Window::Paint() {
    RECT area{};
    GetClientRect(window_, &area);
    if (!local_ || area.right <= 0 || area.bottom <= 0) return;
    // Twice, as a card may be gone and there again: after a driver's update, or in a remote desktop.
    for (int attempt = 0; attempt < 2; ++attempt) {
        try {
            if (!canvas_) {
                canvas_ = std::make_unique<Canvas>(window_);
                DropGrids();
            }
            if (!grid_) grid_ = std::make_unique<Grid>(canvas_->Write(), looks_.font, float(looks_.fontSize), scale_);
            isDirty_ = false;
            Draw();
            canvas_->End();
            paintedAt_ = GetTickCount64();
            return;
        } catch (const DrawingFailed& failed) {
            Log("drawing failed: " + std::to_string(uint32_t(failed.result)));
            DropGrids();
            canvas_.reset();
        }
    }
}

void Window::DropGrids() {
    grid_.reset();
    smallGrids_.clear();
    // They have a grid each.
    panes_.clear();
}

void Window::SetScale(UINT dpi) {
    scale_ = float(dpi) / 96;
    DropGrids();
    if (fieldFont_) DeleteObject(fieldFont_);
    if (codeFont_) DeleteObject(codeFont_);
    codeFont_ = CreateFontW(-int(Px(12)), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, FIXED_PITCH, L"Consolas");
    fieldFont_ = CreateFontW(-int(Px(13)), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    for (const auto& [field, handle] : fields_) SendMessageW(handle, WM_SETFONT, WPARAM(field == Field::Find ? fieldFont_ : codeFont_), TRUE);
}

void Window::KeepPlace() {
    if (isFullScreen_ || IsIconic(window_)) return;
    WINDOWPLACEMENT placement{sizeof placement};
    GetWindowPlacement(window_, &placement);
    Preferences::Place place = looks_.place.value_or(Preferences::Place{});
    place.isMaximized = placement.showCmd == SW_SHOWMAXIMIZED;
    RECT now{};
    if (!place.isMaximized && GetWindowRect(window_, &now)) place = {now.left, now.top, now.right - now.left, now.bottom - now.top, false};
    if (place.width > 0) looks_.place = place;
}

LRESULT Window::HitTest(LPARAM where) {
    const LRESULT usual = DefWindowProcW(window_, WM_NCHITTEST, 0, where);
    if (usual != HTCLIENT) return usual;
    POINT at{GET_X_LPARAM(where), GET_Y_LPARAM(where)};
    ScreenToClient(window_, &at);
    const Point point{float(at.x), float(at.y)};
    if (!IsZoomed(window_) && !isFullScreen_ && at.y < FrameHeight(window_) / 2) {
        const float corner = Px(12);
        RECT area{};
        GetClientRect(window_, &area);
        return point.x < corner ? HTTOPLEFT : point.x > float(area.right) - corner ? HTTOPRIGHT : HTTOP;
    }
    if (menu_ || popover_) return HTCLIENT;
    // Told so that Windows shows its layouts over it.
    if (maximizeButton_.Contains(point)) return HTMAXBUTTON;
    if (titleBar_.Contains(point) && !HitAt(point)) return isFullScreen_ ? HTCLIENT : HTCAPTION;
    return HTCLIENT;
}

LRESULT CALLBACK Window::Receive(HWND window, UINT message, WPARAM first, LPARAM second) {
    if (message == WM_NCCREATE) {
        auto* self = static_cast<Window*>(reinterpret_cast<CREATESTRUCTW*>(second)->lpCreateParams);
        self->window_ = window;
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    }
    auto* self = reinterpret_cast<Window*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    return self ? self->Handle(message, first, second) : DefWindowProcW(window, message, first, second);
}

LRESULT Window::Handle(UINT message, WPARAM first, LPARAM second) {
    const bool isUse = message == WM_KEYDOWN || message == WM_SYSKEYDOWN || message == WM_LBUTTONDOWN || message == WM_RBUTTONDOWN || message == WM_MOUSEWHEEL;
    if (isUse && local_) Host().SayUsed();
    switch (message) {
    case kWorkMessage: DoPosted(); return 0;
    case WM_NCCALCSIZE: {
        if (!first) break;
        // The frame's sides stay, by which the window is made larger; its title goes.
        RECT& area = reinterpret_cast<NCCALCSIZE_PARAMS*>(second)->rgrc[0];
        const LONG top = area.top;
        if (isFullScreen_) return 0;
        const LRESULT result = DefWindowProcW(window_, message, first, second);
        area.top = top + (IsZoomed(window_) ? FrameHeight(window_) : 0);
        return result;
    }
    case WM_NCHITTEST: return HitTest(second);
    case WM_NCMOUSEMOVE: {
        POINT at{GET_X_LPARAM(second), GET_Y_LPARAM(second)};
        ScreenToClient(window_, &at);
        pointer_ = {float(at.x), float(at.y)};
        TRACKMOUSEEVENT track{sizeof track, TME_LEAVE | TME_NONCLIENT, window_, 0};
        TrackMouseEvent(&track);
        Changed();
        break;
    }
    case WM_NCMOUSELEAVE:
        pointer_ = {-1, -1};
        Changed();
        break;
    case WM_NCLBUTTONDOWN:
        if (first == HTMAXBUTTON) return 0;
        break;
    case WM_NCLBUTTONUP:
        if (first == HTMAXBUTTON) {
            ShowWindow(window_, IsZoomed(window_) ? SW_RESTORE : SW_MAXIMIZE);
            return 0;
        }
        break;
    case WM_GETMINMAXINFO: {
        auto* limits = reinterpret_cast<MINMAXINFO*>(second);
        limits->ptMinTrackSize = {LONG(Px(kSmallestWidth)), LONG(Px(kSmallestHeight))};
        return 0;
    }
    case WM_ERASEBKGND: return 1;
    case WM_GETOBJECT:
        if (accessible_ && LONG(second) == UiaRootObjectId) return accessible_->Answer(first, second);
        break;
    case WM_SYSCOMMAND:
        // Alt alone would put the keyboard in a menu this window has not, and the next key with it.
        if ((first & 0xFFF0) == SC_KEYMENU && second == 0) return 0;
        break;
    case WM_PAINT: {
        PAINTSTRUCT paint;
        BeginPaint(window_, &paint);
        EndPaint(window_, &paint);
        Paint();
        return 0;
    }
    case WM_SIZE:
        if (first == SIZE_MINIMIZED) return 0;
        if (canvas_) {
            try {
                canvas_->Resize(LOWORD(second), HIWORD(second));
            } catch (const DrawingFailed&) {
                canvas_.reset();
            }
        }
        KeepPlace();
        isDirty_ = true;
        // At once: the window's edge and what is in it move together.
        Paint();
        return 0;
    case WM_MOVE: KeepPlace(); return 0;
    case WM_DPICHANGED: {
        SetScale(HIWORD(first));
        const RECT& to = *reinterpret_cast<RECT*>(second);
        SetWindowPos(window_, nullptr, to.left, to.top, to.right - to.left, to.bottom - to.top, SWP_NOZORDER | SWP_NOACTIVATE);
        isDirty_ = false;
        Changed();
        return 0;
    }
    case WM_ACTIVATE:
        isActive_ = LOWORD(first) != WA_INACTIVE;
        if (local_) local_->SayActive(isActive_);
        UpdateLookedAt();
        break;
    case kReadMessage:
        if (reader_) reader_->Told();
        Changed();
        return 0;
    case WM_SETFOCUS: FocusChanged(true); return 0;
    case WM_KILLFOCUS: FocusChanged(false); return 0;
    case WM_TIMER:
        if (first == kBlinkTimer) {
            Blink();
        } else if (first == kHoldTimer) {
            KillTimer(window_, kHoldTimer);
            EndHolds();
        } else if (first == kSizeTimer) {
            KillTimer(window_, kSizeTimer);
            isSizeTimed_ = false;
            if (Host().TellSizes(kSizeStays)) Changed();
        } else if (first == kMotionTimer) {
            KillTimer(window_, kMotionTimer);
            Changed();
        } else if (first == kSecondTimer) {
            local_->Rest(!remote_);
            if (remote_) remote_->Rest(true);
            WritePreferences();
            // The time a code is still good for, and what waits for a connection.
            if (panel_ == Panel::PairDevice || !copied_.empty()) Changed();
            // A way may come or go while the code is on show.
            if (panel_ == Panel::PairDevice && ++pairingSeconds_ % kWaysEvery == 0) local_->CheckWays();
            CountPairing();
            if (!copied_.empty() && !WasCopied(copied_)) copied_.clear();
            const bool showsPermissions = (place_ == Place::Settings && settingsTab_ == SettingsTab::Permissions) || (panel_ == Panel::Onboarding && IsAtPermissions());
            if (showsPermissions && IsWindowVisible(window_) && !IsIconic(window_)) CheckPermissions();
        } else if (first == kNoticeTimer) {
            // The time each still stays, and those that went.
            WatchNotices();
            Changed();
        } else if (first == kSelectTimer) {
            KeepSelecting();
        } else if (first == kTipTimer) {
            KillTimer(window_, kTipTimer);
            isTipShown_ = true;
            Changed();
        }
        return 0;
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
        if (first == VK_CONTROL) LookForLink();
        if (KeyDown(first, second)) return 0;
        break;
    case WM_KEYUP:
    case WM_SYSKEYUP:
        KeyUp(first);
        if (first == VK_CONTROL) LookForLink();
        break;
    case WM_CHAR: Character(wchar_t(first)); return 0;
    case WM_SYSCHAR:
        // Alt+Space is the window's menu; the rest was typed as a key.
        if (first == ' ') break;
        return 0;
    case WM_IME_SETCONTEXT: return DefWindowProcW(window_, message, first, second & ~LPARAM(ISC_SHOWUICOMPOSITIONWINDOW));
    case WM_IME_STARTCOMPOSITION: PlaceInputMethod(); return 0;
    case WM_IME_COMPOSITION: Composing(second); return 0;
    case WM_IME_ENDCOMPOSITION:
        composing_.clear();
        Changed();
        return 0;
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK: MouseDown(PointOf(second), GHOSTTY_MOUSE_BUTTON_LEFT, first); return 0;
    case WM_RBUTTONDOWN: MouseDown(PointOf(second), GHOSTTY_MOUSE_BUTTON_RIGHT, first); return 0;
    case WM_MBUTTONDOWN: MouseDown(PointOf(second), GHOSTTY_MOUSE_BUTTON_MIDDLE, first); return 0;
    case WM_LBUTTONUP: MouseUp(PointOf(second), GHOSTTY_MOUSE_BUTTON_LEFT); return 0;
    case WM_RBUTTONUP: MouseUp(PointOf(second), GHOSTTY_MOUSE_BUTTON_RIGHT); return 0;
    case WM_MBUTTONUP: MouseUp(PointOf(second), GHOSTTY_MOUSE_BUTTON_MIDDLE); return 0;
    case WM_MOUSEMOVE: {
        if (!isTracking_) {
            TRACKMOUSEEVENT track{sizeof track, TME_LEAVE, window_, 0};
            isTracking_ = TrackMouseEvent(&track);
        }
        MouseMove(PointOf(second), first);
        return 0;
    }
    case WM_MOUSELEAVE:
        isTracking_ = false;
        pointer_ = {-1, -1};
        tip_.clear();
        isTipShown_ = false;
        // One that stayed for the pointer over it goes on.
        WatchNotices();
        Changed();
        return 0;
    case WM_MOUSEWHEEL: {
        POINT at{GET_X_LPARAM(second), GET_Y_LPARAM(second)};
        ScreenToClient(window_, &at);
        Wheel({float(at.x), float(at.y)}, GET_WHEEL_DELTA_WPARAM(first), GET_KEYSTATE_WPARAM(first));
        return 0;
    }
    case WM_MOUSEHWHEEL: {
        POINT at{GET_X_LPARAM(second), GET_Y_LPARAM(second)};
        ScreenToClient(window_, &at);
        if (HasModal() || !stripArea_.Contains({float(at.x), float(at.y)})) return 0;
        tabsScroll_ = std::clamp(tabsScroll_ + float(GET_WHEEL_DELTA_WPARAM(first)) / WHEEL_DELTA * Px(60), 0.0f, tabsOverflow_);
        Changed();
        return 0;
    }
    case WM_CAPTURECHANGED:
        // Said to the window that has the pointer, too, when it takes it once more: nothing was lost.
        if (HWND(second) == window_) return 0;
        drag_ = Drag::None;
        held_.reset();
        target_.reset();
        KillTimer(window_, kSelectTimer);
        return 0;
    case WM_SETCURSOR:
        if (LOWORD(second) != HTCLIENT) break;
        SetCursorShape();
        return TRUE;
    case WM_DROPFILES: DropFiles(HDROP(first)); return 0;
    case WM_CTLCOLOREDIT: {
        const HDC paper = HDC(first);
        SetTextColor(paper, RGB(theme::kText.red, theme::kText.green, theme::kText.blue));
        SetBkColor(paper, RGB(theme::kField.red, theme::kField.green, theme::kField.blue));
        return LRESULT(fieldBrush_);
    }
    case WM_COMMAND:
        if (HIWORD(first) != EN_CHANGE) return 0;
        if (isFinding_ && FieldWindow(Field::Find) == HWND(second))
            if (OpenTerminal* open = Host().ShownIn(findIn_)) open->terminal.Find(FieldText(Field::Find));
        // What is beside a field may go by what is in it.
        Changed();
        return 0;
    case WM_COPYDATA: {
        const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(second);
        if (data->dwData != kLinkData || data->cbData > 8192) return FALSE;
        Post([this, link = std::string(static_cast<const char*>(data->lpData), data->cbData)] { OpenLink(link); });
        return TRUE;
    }
    case kTrayMessage:
        switch (LOWORD(second)) {
        case WM_LBUTTONUP: ShowAgain(); break;
        case WM_RBUTTONUP: TrayMenu(); break;
        case NIN_BALLOONUSERCLICK: Respond({Notifications::Response::Kind::Opened, alerted_, {}}); break;
        default: break;
        }
        return 0;
    case WM_CLOSE: CloseWindow(); return 0;
    case WM_ENDSESSION:
        // Windows is being shut down.
        if (first) KeepPlace(), SavePreferences(), WritePreferences();
        // Only this app is to go: the installer puts another release in its place.
        if (first && (second & ENDSESSION_CLOSEAPP)) DestroyWindow(window_);
        return 0;
    case WM_DESTROY:
        accessible_.reset();
        if (isTrayShown_) {
            NOTIFYICONDATAW icon{sizeof icon};
            icon.hWnd = window_;
            icon.uID = kTrayIcon;
            Shell_NotifyIconW(NIM_DELETE, &icon);
        }
        PostQuitMessage(0);
        return 0;
    case WM_NCDESTROY:
        SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
        window_ = nullptr;
        return 0;
    default: break;
    }
    if (trayMade_ && message == trayMade_) AddTrayIcon();
    return DefWindowProcW(window_, message, first, second);
}

}
