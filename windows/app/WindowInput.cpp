#include <windows.h>

#include <imm.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "Files.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr UINT_PTR kBlinkTimer = 1, kSelectTimer = 3, kTipTimer = 4;
constexpr UINT kTipDelay = 600, kSelectEvery = 40;
/// How many lines a step of the wheel is when Windows does not say.
constexpr int kWheelLines = 3;

bool IsDown(int key) { return GetKeyState(key) < 0; }

GhosttyMods Mods() {
    GhosttyMods mods = 0;
    if (IsDown(VK_SHIFT)) mods |= GHOSTTY_MODS_SHIFT;
    if (IsDown(VK_CONTROL)) mods |= GHOSTTY_MODS_CTRL;
    if (IsDown(VK_MENU)) mods |= GHOSTTY_MODS_ALT;
    return mods;
}

GhosttyKey KeyOf(WPARAM key, bool isExtended) {
    if (key >= 'A' && key <= 'Z') return GhosttyKey(GHOSTTY_KEY_A + int(key - 'A'));
    if (key >= '0' && key <= '9') return GhosttyKey(GHOSTTY_KEY_DIGIT_0 + int(key - '0'));
    if (key >= VK_F1 && key <= VK_F12) return GhosttyKey(GHOSTTY_KEY_F1 + int(key - VK_F1));
    switch (key) {
    case VK_BACK: return GHOSTTY_KEY_BACKSPACE;
    case VK_TAB: return GHOSTTY_KEY_TAB;
    case VK_RETURN: return isExtended ? GHOSTTY_KEY_NUMPAD_ENTER : GHOSTTY_KEY_ENTER;
    case VK_ESCAPE: return GHOSTTY_KEY_ESCAPE;
    case VK_SPACE: return GHOSTTY_KEY_SPACE;
    case VK_UP: return GHOSTTY_KEY_ARROW_UP;
    case VK_DOWN: return GHOSTTY_KEY_ARROW_DOWN;
    case VK_LEFT: return GHOSTTY_KEY_ARROW_LEFT;
    case VK_RIGHT: return GHOSTTY_KEY_ARROW_RIGHT;
    case VK_HOME: return GHOSTTY_KEY_HOME;
    case VK_END: return GHOSTTY_KEY_END;
    case VK_PRIOR: return GHOSTTY_KEY_PAGE_UP;
    case VK_NEXT: return GHOSTTY_KEY_PAGE_DOWN;
    case VK_INSERT: return GHOSTTY_KEY_INSERT;
    case VK_DELETE: return GHOSTTY_KEY_DELETE;
    case VK_OEM_3: return GHOSTTY_KEY_BACKQUOTE;
    case VK_OEM_5: return GHOSTTY_KEY_BACKSLASH;
    case VK_OEM_4: return GHOSTTY_KEY_BRACKET_LEFT;
    case VK_OEM_6: return GHOSTTY_KEY_BRACKET_RIGHT;
    case VK_OEM_COMMA: return GHOSTTY_KEY_COMMA;
    case VK_OEM_PLUS: return GHOSTTY_KEY_EQUAL;
    case VK_OEM_MINUS: return GHOSTTY_KEY_MINUS;
    case VK_OEM_PERIOD: return GHOSTTY_KEY_PERIOD;
    case VK_OEM_7: return GHOSTTY_KEY_QUOTE;
    case VK_OEM_1: return GHOSTTY_KEY_SEMICOLON;
    case VK_OEM_2: return GHOSTTY_KEY_SLASH;
    default: return GHOSTTY_KEY_UNIDENTIFIED;
    }
}

/// Keys that are no character whatever is held with them.
bool IsNoCharacter(WPARAM key) {
    switch (key) {
    case VK_BACK: case VK_TAB: case VK_RETURN: case VK_ESCAPE: case VK_UP: case VK_DOWN: case VK_LEFT: case VK_RIGHT:
    case VK_HOME: case VK_END: case VK_PRIOR: case VK_NEXT: case VK_INSERT: case VK_DELETE: return true;
    default: return key >= VK_F1 && key <= VK_F12;
    }
}

}

// ---- Keys

bool Window::Shortcut(WPARAM key, bool isControl, bool isShift, bool isAlt) {
    HostModel& host = Host();
    OpenTerminal* open = isTerminalShown_ ? host.Shown() : nullptr;
    if (key == VK_F11 && !isControl && !isAlt) return SetFullScreen(!isFullScreen_), true;
    if (isControl && key == VK_TAB) return host.SelectBeside(isShift ? -1 : 1), true;
    if (isControl && isAlt && key >= '1' && key <= '9') {
        const auto tabs = host.Tabs();
        if (const size_t place = size_t(key - '1'); place < tabs.size()) host.Select(*tabs[place]);
        return true;
    }
    if (isControl && !isAlt) {
        if (key == VK_OEM_COMMA) return OpenPanel(Panel::Settings), true;
        if (key == VK_OEM_PLUS || key == VK_ADD) return Zoom(1), true;
        if ((key == VK_OEM_MINUS && !isShift) || key == VK_SUBTRACT) return Zoom(-1), true;
        if (key == '0' && !isShift) return Zoom(0), true;
        if (isShift && key == 'T') return host.Launch(nullptr), true;
        if (isShift && key == 'W') {
            if (const SessionInfo* session = host.Selected()) AskToEnd(*session);
            return true;
        }
        if (isShift && key == 'F') return OpenFind(), true;
        if (isShift && key == 'C') return Copy(), true;
        if (isShift && key == 'A' && open) return open->terminal.SelectAll(), Changed(), true;
        if (isShift && key == 'V') return Paste(), true;
        // As everywhere else in Windows, but only while something is chosen: it stops a program
        // otherwise.
        if (key == 'C' && open && open->terminal.SelectedText()) return Copy(), open->terminal.SelectNothing(), Changed(), true;
        // Something that is no text, as a picture, is the program's to look at.
        if (key == 'V' && IsClipboardFormatAvailable(CF_UNICODETEXT)) return Paste(), true;
        if (key == VK_INSERT) return Copy(), true;
    }
    if (isShift && !isControl && !isAlt && key == VK_INSERT) return Paste(), true;
    if (isShift && !isControl && !isAlt && open && !open->terminal.IsAlternate() && (key == VK_PRIOR || key == VK_NEXT)) {
        open->terminal.Scroll((key == VK_PRIOR ? -1 : 1) * std::max(1, open->terminal.Size().rows - 1));
        return Changed(), true;
    }
    return false;
}

bool Window::KeyDown(WPARAM key, LPARAM about) {
    // The input method has it.
    if (key == VK_PROCESSKEY || key == VK_PACKET) return false;
    isTipShown_ = false;
    const bool isRightAlt = IsDown(VK_RMENU), isControl = IsDown(VK_CONTROL), isShift = IsDown(VK_SHIFT), isAlt = IsDown(VK_MENU);
    // AltGr, which types characters, is both of them.
    const bool isAltGr = isRightAlt && isControl;
    if (HasModal()) {
        if (key == VK_ESCAPE) {
            if (menu_) menu_.reset();
            else if (question_) question_.reset();
            else ClosePanel();
            Changed();
            return true;
        }
        if (key == VK_RETURN && defaultAct_ && !menu_) Act(defaultAct_);
        // Closing the window is Windows' own.
        return !(isAlt && key == VK_F4);
    }
    if (!isAltGr && Shortcut(key, isControl, isShift, isAlt)) return true;
    if (isAlt && !isControl && (key == VK_F4 || key == VK_SPACE)) return false;
    OpenTerminal* open = isTerminalShown_ ? Host().Shown() : nullptr;
    if (!open) return false;
    const bool isExtended = about & (1 << 24);
    KeyPress press;
    press.key = KeyOf(key, isExtended);
    if (press.key == GHOSTTY_KEY_UNIDENTIFIED) return false;
    // What types a character comes as one, with what the keyboard and the input method make of it.
    if (!IsNoCharacter(key) && (isAltGr || !(isControl || isAlt))) return false;
    press.mods = Mods();
    press.virtualKey = uint16_t(key);
    press.scanCode = uint16_t(about >> 16 & 0xFF);
    press.isExtended = isExtended;
    press.isRepeat = about & (1 << 30);
    if (!IsNoCharacter(key)) {
        const UINT plain = MapVirtualKeyW(UINT(key), MAPVK_VK_TO_CHAR) & 0x7FFF;
        press.plain = plain >= 'A' && plain <= 'Z' ? plain + 32 : plain;
    }
    const Bytes typed = open->terminal.Encode(press);
    if (typed.empty()) return false;
    if (!open->terminal.IsAtBottom()) open->terminal.ScrollToBottom();
    Host().Type(typed);
    RestartBlink();
    return true;
}

void Window::Character(wchar_t unit) {
    if (HasModal() || !isTerminalShown_) return;
    // These were keys. Ctrl+Space, too, comes as a space.
    if (unit < 0x20 || unit == 0x7F || (unit == ' ' && IsDown(VK_CONTROL) && !IsDown(VK_MENU))) return;
    if (unit >= 0xD800 && unit < 0xDC00) {
        highSurrogate_ = unit;
        return;
    }
    std::wstring text;
    if (unit >= 0xDC00 && unit < 0xE000) {
        if (!highSurrogate_) return;
        text.push_back(std::exchange(highSurrogate_, wchar_t(0)));
    }
    text.push_back(unit);
    TypeText(ToUtf8(text));
}

void Window::TypeText(const std::string& text) {
    OpenTerminal* open = Host().Shown();
    if (!open || text.empty()) return;
    if (!open->terminal.IsAtBottom()) open->terminal.ScrollToBottom();
    if (open->terminal.SelectedText()) open->terminal.SelectNothing();
    Host().Type(ToBytes(text));
    RestartBlink();
}

void Window::Composing(LPARAM what) {
    const HIMC method = ImmGetContext(window_);
    if (!method) return;
    const auto read = [method](DWORD kind) {
        std::wstring text;
        const LONG bytes = ImmGetCompositionStringW(method, kind, nullptr, 0);
        if (bytes <= 0) return text;
        text.resize(size_t(bytes) / sizeof(wchar_t));
        ImmGetCompositionStringW(method, kind, text.data(), DWORD(bytes));
        return text;
    };
    if (what & GCS_RESULTSTR) {
        composing_.clear();
        if (!HasModal()) TypeText(ToUtf8(read(GCS_RESULTSTR)));
    }
    if (what & GCS_COMPSTR) composing_ = read(GCS_COMPSTR);
    ImmReleaseContext(window_, method);
    PlaceInputMethod();
    Changed();
}

void Window::PlaceInputMethod() {
    OpenTerminal* open = Host().Shown();
    if (!open || !shownGrid_ || !open->terminal.View().cursor) return;
    const Cursor cursor = *open->terminal.View().cursor;
    const Rect cell = shownGrid_->CellRect(gridOrigin_, cursor.x, cursor.y);
    const HIMC method = ImmGetContext(window_);
    if (!method) return;
    COMPOSITIONFORM form{};
    form.dwStyle = CFS_POINT;
    form.ptCurrentPos = {LONG(cell.x), LONG(cell.y)};
    ImmSetCompositionWindow(method, &form);
    CANDIDATEFORM candidates{};
    candidates.dwStyle = CFS_EXCLUDE;
    candidates.ptCurrentPos = {LONG(cell.x), LONG(cell.Bottom())};
    candidates.rcArea = {LONG(cell.x), LONG(cell.y), LONG(cell.Right()), LONG(cell.Bottom())};
    ImmSetCandidateWindow(method, &candidates);
    ImmReleaseContext(window_, method);
}

void Window::FocusChanged(bool hasFocus) {
    hasFocus_ = hasFocus;
    if (!local_) return;
    if (OpenTerminal* open = Host().Shown()) Host().Type(open->terminal.EncodeFocus(hasFocus));
    if (!hasFocus) composing_.clear();
    RestartBlink();
    Changed();
}

void Window::RestartBlink() {
    isLit_ = true;
    KillTimer(window_, kBlinkTimer);
    // Nothing to draw anew for while nobody looks.
    if (hasFocus_ && looks_.cursorBlinks) SetTimer(window_, kBlinkTimer, GetCaretBlinkTime() == INFINITE ? 530 : std::max(200u, GetCaretBlinkTime()), nullptr);
    Changed();
}

// ---- The pointer

TerminalPoint Window::InTerminal(Point at) const { return {double(at.x - gridOrigin_.x), double(at.y - gridOrigin_.y), shownGrid_ ? double(shownGrid_->CellWidth()) : 1, shownGrid_ ? double(shownGrid_->CellHeight()) : 1}; }

void Window::MouseDown(Point at, GhosttyMouseButton button, WPARAM keys) {
    pointer_ = at;
    isTipShown_ = false;
    KillTimer(window_, kTipTimer);
    if (const Hit* hit = HitAt(at)) {
        if (button == GHOSTTY_MOUSE_BUTTON_RIGHT) {
            if (hit->menu) std::function<void(Point)>(hit->menu)(at);
            return;
        }
        if (button == GHOSTTY_MOUSE_BUTTON_MIDDLE) {
            if (hit->tab.empty()) return;
            for (const SessionInfo& session : Host().Sessions())
                if (session.LayoutId() == hit->tab) return AskToEnd(session);
            return;
        }
        if (!hit->tab.empty()) {
            draggedTab_ = hit->tab;
            drag_ = Drag::Tab;
            dragFrom_ = at;
            isDragMoved_ = false;
            SetCapture(window_);
            for (const SessionInfo& session : Host().Sessions())
                if (session.LayoutId() == draggedTab_) return Host().Select(session);
            return;
        }
        // What it does may draw anew, and take the hit away with it.
        if (hit->act) Act(hit->act);
        return;
    }
    if (HasModal()) return;
    if (sideEdge_.Contains(at) && button == GHOSTTY_MOUSE_BUTTON_LEFT) {
        drag_ = Drag::SideEdge;
        SetCapture(window_);
        return;
    }
    if (GetFocus() != window_) SetFocus(window_);
    OpenTerminal* open = Host().Shown();
    if (!IsInTerminal(at) || !open) return;
    if (button == GHOSTTY_MOUSE_BUTTON_LEFT && scrollTrack_.Contains(at)) {
        const Screen& screen = open->terminal.View();
        const float height = std::max(Px(28), scrollTrack_.h * float(screen.inView) / float(screen.total));
        const float top = scrollTrack_.y + (scrollTrack_.h - height) * float(screen.above) / float(screen.total - screen.inView);
        // Beside the bar it comes to the pointer.
        scrollGrab_ = at.y >= top && at.y < top + height ? at.y - top : height / 2;
        drag_ = Drag::Scroll;
        SetCapture(window_);
        return MouseMove(at, keys);
    }
    const bool isShift = keys & MK_SHIFT;
    if ((keys & MK_CONTROL) && button == GHOSTTY_MOUSE_BUTTON_LEFT) {
        if (const auto link = open->terminal.LinkAt(InTerminal(at))) {
            ShellExecuteW(window_, L"open", ToWide(*link).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            return;
        }
    }
    // With Shift the pointer is the window's, even when the program asks for it.
    if (open->terminal.WantsMouse() && !isShift) {
        drag_ = Drag::Mouse;
        dragButton_ = button;
        SetCapture(window_);
        return Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Press, button, InTerminal(at), Mods()));
    }
    if (button == GHOSTTY_MOUSE_BUTTON_RIGHT) return TerminalMenu(at);
    if (button != GHOSTTY_MOUSE_BUTTON_LEFT) return;
    drag_ = Drag::Select;
    SetCapture(window_);
    LARGE_INTEGER now{}, second{};
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&second);
    open->terminal.SelectFrom(InTerminal(at), uint64_t(double(now.QuadPart) / double(second.QuadPart) * 1e9));
    Changed();
}

void Window::MouseMove(Point at, WPARAM keys) {
    // Windows says so again and again of a pointer that rests.
    const bool isMoved = at.x != pointer_.x || at.y != pointer_.y;
    pointer_ = at;
    OpenTerminal* open = Host().Shown();
    switch (drag_) {
    case Drag::Select:
        if (open && isMoved) {
            open->terminal.SelectTo(InTerminal(at), IsDown(VK_MENU));
            SetTimer(window_, kSelectTimer, kSelectEvery, nullptr);
        }
        return Changed();
    case Drag::Mouse:
        if (open && isMoved) Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Move, dragButton_, InTerminal(at), Mods()));
        return;
    case Drag::Scroll:
        if (open) {
            const Screen& screen = open->terminal.View();
            const float height = std::max(Px(28), scrollTrack_.h * float(screen.inView) / float(screen.total));
            const float part = std::clamp((at.y - scrollGrab_ - scrollTrack_.y) / std::max(1.0f, scrollTrack_.h - height), 0.0f, 1.0f);
            open->terminal.ScrollToRow(uint64_t(std::round(double(part) * double(screen.total - screen.inView))));
        }
        return Changed();
    case Drag::Tab: return DragTab(at);
    case Drag::SideEdge:
        looks_.foldersWidth = std::clamp(int((at.x - Px(46)) / scale_), 160, 480);
        return Changed();
    case Drag::None: break;
    }
    if (!isMoved) return;
    const Hit* hit = HitAt(at);
    link_.reset();
    std::string tip = hit ? hit->tip : std::string();
    if (!hit && !HasModal() && open && IsInTerminal(at)) {
        if ((keys & MK_CONTROL) && !scrollTrack_.Contains(at)) link_ = open->terminal.LinkAt(InTerminal(at));
        if (link_) tip = *link_;
        else if (open->terminal.WantsMouse() && !(keys & MK_SHIFT)) Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Move, GHOSTTY_MOUSE_BUTTON_UNKNOWN, InTerminal(at), Mods()));
    }
    if (tip != tip_) {
        tip_ = tip;
        isTipShown_ = false;
        KillTimer(window_, kTipTimer);
        if (!tip_.empty()) SetTimer(window_, kTipTimer, kTipDelay, nullptr);
    }
    if (!isTipShown_) tipAt_ = at;
    SetCursorShape();
    Changed();
}

void Window::MouseUp(Point at, GhosttyMouseButton button) {
    if (drag_ == Drag::None || (drag_ == Drag::Mouse && button != dragButton_) || (drag_ != Drag::Mouse && button != GHOSTTY_MOUSE_BUTTON_LEFT)) return;
    const Drag drag = std::exchange(drag_, Drag::None);
    KillTimer(window_, kSelectTimer);
    ReleaseCapture();
    OpenTerminal* open = Host().Shown();
    if (drag == Drag::Mouse && open) Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Release, button, InTerminal(at), Mods()));
    if (drag == Drag::Select && open) open->terminal.EndSelect(InTerminal(at));
    if (drag == Drag::SideEdge) SavePreferences();
    Changed();
}

void Window::KeepSelecting() {
    OpenTerminal* open = Host().Shown();
    if (drag_ != Drag::Select || !open || !open->terminal.SelectOnward(InTerminal(pointer_), IsDown(VK_MENU))) {
        KillTimer(window_, kSelectTimer);
        return;
    }
    Changed();
}

void Window::DragTab(Point at) {
    if (!isDragMoved_ && std::abs(at.x - dragFrom_.x) < Px(5)) return;
    isDragMoved_ = true;
    // To before the one whose first half it is over, or to the end.
    std::optional<std::string> before;
    size_t own = tabPlaces_.size(), target = tabPlaces_.size();
    for (size_t index = 0; index < tabPlaces_.size(); ++index) {
        if (tabPlaces_[index].first == draggedTab_) own = index;
        if (target == tabPlaces_.size() && at.x < tabPlaces_[index].second.Center().x) target = index;
    }
    if (own == tabPlaces_.size() || target == own || target == own + 1) return Changed();
    if (target < tabPlaces_.size()) before = tabPlaces_[target].first;
    Host().MoveTab(draggedTab_, before);
}

void Window::Wheel(Point at, int delta, WPARAM keys) {
    wheelRest_ += delta;
    UINT lines = kWheelLines;
    SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
    const float pixels = -float(delta) / WHEEL_DELTA * Px(60);
    if (menu_) {
        menu_->scroll = std::clamp(menu_->scroll + pixels, 0.0f, menu_->overflow);
        wheelRest_ = 0;
        return Changed();
    }
    if (panel_ != Panel::None || question_) {
        if (!question_) panelScroll_ = std::clamp(panelScroll_ + pixels, 0.0f, panelOverflow_);
        wheelRest_ = 0;
        return Changed();
    }
    OpenTerminal* open = Host().Shown();
    if (!IsInTerminal(at)) {
        foldersScroll_ = std::clamp(foldersScroll_ + pixels, 0.0f, foldersOverflow_);
        wheelRest_ = 0;
        return Changed();
    }
    if (!open) return;
    if (keys & MK_CONTROL) {
        if (const int steps = wheelRest_ / WHEEL_DELTA) Zoom(steps > 0 ? 1 : -1), wheelRest_ = 0;
        return;
    }
    const bool isPage = lines == WHEEL_PAGESCROLL;
    const int step = WHEEL_DELTA / std::max(1, isPage ? open->terminal.Size().rows : int(lines));
    const int count = wheelRest_ / std::max(1, step);
    wheelRest_ -= count * std::max(1, step);
    if (count == 0) return;
    if (open->terminal.WantsMouse() && !(keys & MK_SHIFT)) {
        // A program counts steps, not lines.
        const int steps = std::max(1, std::abs(count) / std::max(1, int(isPage ? 1 : lines)));
        for (int index = 0; index < steps; ++index)
            Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Press, count > 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE, InTerminal(at), Mods()));
        return;
    }
    if (open->terminal.IsAlternate()) {
        // A program that fills the screen has no lines above it: it takes the arrows.
        KeyPress press;
        press.key = count > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN;
        press.virtualKey = count > 0 ? VK_UP : VK_DOWN;
        press.scanCode = uint16_t(MapVirtualKeyW(press.virtualKey, MAPVK_VK_TO_VSC));
        press.isExtended = true;
        for (int index = 0; index < std::abs(count); ++index) Host().Type(open->terminal.Encode(press));
        return;
    }
    open->terminal.Scroll(-count);
    Changed();
}

void Window::SetCursorShape() {
    LPCWSTR shape = IDC_ARROW;
    if (drag_ == Drag::SideEdge || (!HasModal() && sideEdge_.Contains(pointer_) && !HitAt(pointer_))) shape = IDC_SIZEWE;
    else if (link_) shape = IDC_HAND;
    else if (drag_ == Drag::Select || (!HasModal() && !HitAt(pointer_) && IsInTerminal(pointer_) && !scrollTrack_.Contains(pointer_))) {
        const OpenTerminal* open = Host().Shown();
        shape = open && open->terminal.WantsMouse() && !IsDown(VK_SHIFT) ? IDC_ARROW : IDC_IBEAM;
    }
    SetCursor(LoadCursorW(nullptr, shape));
}

// ---- Copying, pasting and the rest

void Window::PutInClipboard(const std::string& text) {
    // Lines end as Windows has them.
    const std::wstring wide = ToWide(ReplaceAll(ReplaceAll(text, "\r\n", "\n"), "\n", "\r\n"));
    if (!OpenClipboard(window_)) return Fail("Another program holds the clipboard, so nothing was copied. Try again.");
    EmptyClipboard();
    if (const HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, (wide.size() + 1) * sizeof(wchar_t))) {
        std::copy_n(wide.c_str(), wide.size() + 1, static_cast<wchar_t*>(GlobalLock(memory)));
        GlobalUnlock(memory);
        if (!SetClipboardData(CF_UNICODETEXT, memory)) GlobalFree(memory);
    }
    CloseClipboard();
}

void Window::Copy() {
    if (OpenTerminal* open = Host().Shown())
        if (const auto text = open->terminal.SelectedText()) PutInClipboard(*text);
}

void Window::Paste() {
    OpenTerminal* open = isTerminalShown_ ? Host().Shown() : nullptr;
    if (!open || !OpenClipboard(window_)) return;
    std::wstring text;
    if (const HANDLE memory = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* characters = static_cast<const wchar_t*>(GlobalLock(memory))) text = characters;
        GlobalUnlock(memory);
    }
    CloseClipboard();
    if (text.empty()) return;
    if (!open->terminal.IsAtBottom()) open->terminal.ScrollToBottom();
    Host().Type(open->terminal.EncodePaste(ReplaceAll(ToUtf8(text), "\r\n", "\n")));
}

void Window::DropFiles(HDROP drop) {
    std::string paths;
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT index = 0; index < count; ++index) {
        std::wstring path(size_t(DragQueryFileW(drop, index, nullptr, 0)) + 1, L'\0');
        path.resize(DragQueryFileW(drop, index, path.data(), UINT(path.size())));
        if (!paths.empty()) paths += ' ';
        paths += path.find(L' ') == std::wstring::npos ? ToUtf8(path) : "\"" + ToUtf8(path) + "\"";
    }
    DragFinish(drop);
    OpenTerminal* open = isTerminalShown_ && !HasModal() ? Host().Shown() : nullptr;
    if (!open || paths.empty()) return;
    // Only this PC's own programs find them.
    if (!Host().IsLocal()) return Fail("Those files are on this PC, and " + Host().Name() + " cannot open them.");
    Host().Type(open->terminal.EncodePaste(paths));
}

void Window::TerminalMenu(Point at) {
    OpenTerminal* open = Host().Shown();
    if (!open) return;
    std::vector<MenuItem> items;
    if (const auto link = open->terminal.LinkAt(InTerminal(at))) {
        items.push_back({"Open Link", [this, link = *link] { ShellExecuteW(window_, L"open", ToWide(link).c_str(), nullptr, nullptr, SW_SHOWNORMAL); }, icons::kOpen, "Ctrl+Click"});
        items.push_back({"Copy Link", [this, link = *link] { PutInClipboard(link); }, icons::kCopy});
        items.push_back(MenuItem::Separator());
    }
    items.push_back({.label = "Copy", .act = [this] { Copy(); }, .icon = icons::kCopy, .keys = "Ctrl+C", .isEnabled = open->terminal.SelectedText().has_value()});
    items.push_back({.label = "Paste", .act = [this] { Paste(); }, .icon = icons::kPaste, .keys = "Ctrl+V", .isEnabled = IsClipboardFormatAvailable(CF_UNICODETEXT) != FALSE});
    items.push_back({.label = "Select All", .act = [this] { if (OpenTerminal* now = Host().Shown()) now->terminal.SelectAll(); }, .keys = "Ctrl+Shift+A"});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Find…", .act = [this] { OpenFind(); }, .icon = icons::kSearch, .keys = "Ctrl+Shift+F"});
    OpenMenu({at.x, at.y, 0, 0}, std::move(items), Px(240));
}

void Window::OpenFind() {
    if (!Host().Shown()) return;
    isFinding_ = true;
    if (const HWND field = FieldWindow(Field::Find)) {
        SetFocus(field);
        SendMessageW(field, EM_SETSEL, 0, -1);
    }
    Changed();
}

void Window::CloseFind() {
    if (!isFinding_) return;
    isFinding_ = false;
    if (OpenTerminal* open = Host().Shown()) open->terminal.Find({});
    DropField(Field::Find);
    SetFocus(window_);
    Changed();
}

void Window::Zoom(int by) {
    const int size = by == 0 ? Preferences().fontSize : std::clamp(looks_.fontSize + by, Preferences::kSmallestFont, Preferences::kLargestFont);
    if (size == looks_.fontSize) return;
    looks_.fontSize = size;
    DropGrids();
    SavePreferences();
    Changed();
}

void Window::SetFullScreen(bool isFull) {
    if (isFull == isFullScreen_) return;
    const LONG_PTR style = GetWindowLongPtrW(window_, GWL_STYLE);
    if (isFull) {
        GetWindowPlacement(window_, &beforeFull_);
        MONITORINFO screen{sizeof screen};
        GetMonitorInfoW(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &screen);
        isFullScreen_ = true;
        SetWindowLongPtrW(window_, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
        const RECT& all = screen.rcMonitor;
        SetWindowPos(window_, HWND_TOP, all.left, all.top, all.right - all.left, all.bottom - all.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    } else {
        SetWindowLongPtrW(window_, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
        isFullScreen_ = false;
        SetWindowPlacement(window_, &beforeFull_);
        SetWindowPos(window_, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    }
}

}
