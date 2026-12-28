#include <windows.h>
#include <imm.h>

#include "Window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Pairing.h"
#include "Text.h"

namespace agentterm {

namespace {

constexpr UINT kWorkMessage = WM_APP + 1;
constexpr UINT_PTR kBlinkTimer = 1, kSecondTimer = 2, kSelectTimer = 3, kTipTimer = 4;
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

Window::Window(HINSTANCE instance, HostKeeper& keeper) : keeper_(keeper), looks_(Preferences::Load()) {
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

    const auto toWindow = [this](std::function<void()> work) { Post(std::move(work)); };
    CreateWindowExW(0, name.c_str(), ToWide(channel::kAppName).c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, nullptr, nullptr, instance, this);
    if (!window_) throw std::runtime_error("the window could not be made: " + std::to_string(GetLastError()));
    SetScale(GetDpiForWindow(window_));
    const BOOL isDark = TRUE;
    DwmSetWindowAttribute(window_, DWMWA_USE_IMMERSIVE_DARK_MODE, &isDark, sizeof isDark);
    DragAcceptFiles(window_, TRUE);
    SetWindowPos(window_, nullptr, 0, 0, int(Px(1180)), int(Px(760)), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    if (const auto place = looks_.place) {
        const RECT area{place->x, place->y, place->x + place->width, place->y + place->height};
        // Its screen may be gone.
        if (MonitorFromRect(&area, MONITOR_DEFAULTTONULL)) SetWindowPos(window_, nullptr, place->x, place->y, place->width, place->height, SWP_NOZORDER | SWP_NOACTIVATE);
    }
    local_ = std::make_unique<HostModel>(keeper_, toWindow, looks_, EventsOf(false));
    if (!paired_.Problem().empty()) failure_ = paired_.Problem();
    if (!looks_.host.empty()) ShowComputer(looks_.host);
    SetTimer(window_, kSecondTimer, 1000, nullptr);
}

Window::~Window() {
    if (window_) DestroyWindow(window_);
    if (fieldFont_) DeleteObject(fieldFont_);
    if (fieldBrush_) DeleteObject(fieldBrush_);
}

void Window::Show(int how) {
    ShowWindow(window_, looks_.place && looks_.place->isMaximized ? SW_SHOWMAXIMIZED : how);
    UpdateWindow(window_);
}

HostModel::Events Window::EventsOf(bool isRemote) {
    return {
        .changed = [this] { Changed(); },
        .failed = [this](const std::string& words) { Fail(words); },
        .paired =
            [this, isRemote](PairedHost host) {
                if (const std::string problem = paired_.Put(host); !problem.empty()) Fail(problem);
                if (isRemote || !pairing_) return;
                // It is the one shown from now on. Moved, not in the middle of its own event.
                Post([this, id = host.id] {
                    if (!pairing_) return;
                    remote_ = std::move(pairing_);
                    looks_.host = id;
                    SavePreferences();
                    ClosePanel();
                });
            },
        .copied = [this](const std::string& text) { PutInClipboard(text); },
    };
}

void Window::ShowComputer(const std::string& id) {
    const PairedHost* host = id.empty() ? nullptr : paired_.Find(id);
    CloseFind();
    remote_.reset();
    if (host) remote_ = std::make_unique<HostModel>(*host, [this](std::function<void()> work) { Post(std::move(work)); }, looks_, EventsOf(true));
    looks_.host = host ? id : std::string();
    SavePreferences();
    Changed();
}

void Window::PairComputer(const std::string& link) {
    const auto info = PairingInfo::Of(link);
    if (!info) {
        pairProblem_ = "That is not a pairing link. Copy it with Copy Link under the code on the other computer.";
        return Changed();
    }
    pairProblem_.clear();
    pairing_ = std::make_unique<HostModel>(*info, [this](std::function<void()> work) { Post(std::move(work)); }, looks_, EventsOf(false));
    Changed();
}

void Window::OpenLink(const std::string& link) {
    OpenPanel(Panel::PairComputer);
    PairComputer(link);
}

void Window::Fail(const std::string& words) {
    failure_ = words;
    Changed();
}

void Window::SavePreferences() { looks_.Save(); }

void Window::Post(std::function<void()> work) {
    bool isFirst = false;
    {
        const std::lock_guard lock(mutex_);
        posted_.push_back(std::move(work));
        isFirst = !std::exchange(isWakeSent_, true);
    }
    if (isFirst) PostMessageW(window_, kWorkMessage, 0, 0);
}

void Window::DoPosted() {
    const ULONGLONG start = GetTickCount64();
    while (true) {
        std::function<void()> work;
        {
            const std::lock_guard lock(mutex_);
            if (posted_.empty()) {
                isWakeSent_ = false;
                break;
            }
            work = std::move(posted_.front());
            posted_.pop_front();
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
    smallGrid_.reset();
    shownGrid_ = nullptr;
}

void Window::SetScale(UINT dpi) {
    scale_ = float(dpi) / 96;
    DropGrids();
    if (fieldFont_) DeleteObject(fieldFont_);
    fieldFont_ = CreateFontW(-int(Px(13)), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    for (const auto& [field, handle] : fields_) SendMessageW(handle, WM_SETFONT, WPARAM(fieldFont_), TRUE);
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
    if (menu_) return HTCLIENT;
    // Told so that Windows shows its layouts over it.
    if (maximizeButton_.Contains(point)) return HTMAXBUTTON;
    if (titleBar_.Contains(point) && !HitAt(point)) return HTCAPTION;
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
        limits->ptMinTrackSize = {LONG(Px(560)), LONG(Px(360))};
        return 0;
    }
    case WM_ERASEBKGND: return 1;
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
        if (local_) {
            local_->SayInFront(LOWORD(first) != WA_INACTIVE);
            if (LOWORD(first) != WA_INACTIVE) local_->SayUsed();
        }
        break;
    case WM_SETFOCUS: FocusChanged(true); return 0;
    case WM_KILLFOCUS: FocusChanged(false); return 0;
    case WM_TIMER:
        if (first == kBlinkTimer) {
            isLit_ = !isLit_;
            Changed();
        } else if (first == kSecondTimer) {
            // The time a code is still good for, and what waits for a connection.
            if (panel_ == Panel::PairDevice) Changed();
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
        if (KeyDown(first, second)) return 0;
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
        Changed();
        return 0;
    case WM_MOUSEWHEEL: {
        POINT at{GET_X_LPARAM(second), GET_Y_LPARAM(second)};
        ScreenToClient(window_, &at);
        Wheel({float(at.x), float(at.y)}, GET_WHEEL_DELTA_WPARAM(first), GET_KEYSTATE_WPARAM(first));
        return 0;
    }
    case WM_CAPTURECHANGED:
        drag_ = Drag::None;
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
        if (HIWORD(first) == EN_CHANGE && isFinding_ && FieldWindow(Field::Find) == HWND(second)) {
            if (OpenTerminal* open = Host().Shown()) open->terminal.Find(FieldText(Field::Find));
            Changed();
        }
        return 0;
    case WM_COPYDATA: {
        const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(second);
        if (data->dwData != kLinkData || data->cbData > 8192) return FALSE;
        Post([this, link = std::string(static_cast<const char*>(data->lpData), data->cbData)] { OpenLink(link); });
        return TRUE;
    }
    case WM_CLOSE:
        KeepStartup();
        KeepPlace();
        SavePreferences();
        // The sessions go on in the host.
        DestroyWindow(window_);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    case WM_NCDESTROY:
        SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
        window_ = nullptr;
        return 0;
    default: break;
    }
    return DefWindowProcW(window_, message, first, second);
}

}
