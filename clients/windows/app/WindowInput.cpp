#include <windows.h>

#include <imm.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <filesystem>

#include "Files.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr UINT_PTR kSelectTimer = 3, kTipTimer = 4;
constexpr UINT kTipDelay = 600, kSelectEvery = 40;
constexpr const char* kFilesNotHere = "Files and pictures are given to a session of this PC only: on another computer, its agent would look for them on that computer.";
/// The most rows a program is told of at once.
constexpr int kMostRows = 100;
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
    if (key >= VK_F1 && key <= VK_F24) return GhosttyKey(GHOSTTY_KEY_F1 + int(key - VK_F1));
    if (key >= VK_NUMPAD0 && key <= VK_NUMPAD9) return GhosttyKey(GHOSTTY_KEY_NUMPAD_0 + int(key - VK_NUMPAD0));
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
    case VK_ADD: return GHOSTTY_KEY_NUMPAD_ADD;
    case VK_SUBTRACT: return GHOSTTY_KEY_NUMPAD_SUBTRACT;
    case VK_MULTIPLY: return GHOSTTY_KEY_NUMPAD_MULTIPLY;
    case VK_DIVIDE: return GHOSTTY_KEY_NUMPAD_DIVIDE;
    case VK_DECIMAL: return GHOSTTY_KEY_NUMPAD_DECIMAL;
    case VK_SEPARATOR: return GHOSTTY_KEY_NUMPAD_SEPARATOR;
    case VK_OEM_102: return GHOSTTY_KEY_INTL_BACKSLASH;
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
    default: return key >= VK_F1 && key <= VK_F24;
    }
}

/// What a key types with nothing held but Shift, on the keyboard in use.
std::string TypedWithShift(WPARAM key, UINT scanCode, bool isShift) {
    BYTE held[256]{};
    if (isShift) held[VK_SHIFT] = held[VK_LSHIFT] = 0x80;
    // Without a trace in the keyboard's own state, where a dead key may wait for its letter.
    constexpr UINT kLeavesNoTrace = 4;
    wchar_t text[8];
    const int count = ToUnicodeEx(UINT(key), scanCode, held, text, int(std::size(text)), kLeavesNoTrace, GetKeyboardLayout(0));
    if (count <= 0 || text[0] < 0x20 || text[0] == 0x7F) return {};
    return ToUtf8(std::wstring_view(text, size_t(count)));
}

/// What of the clipboard can be given to a program.
enum class Held { Nothing, Text, Files, Picture };
Held InClipboard() {
    // Files copied in Explorer: their paths, rather than their names.
    if (IsClipboardFormatAvailable(CF_HDROP)) return Held::Files;
    if (IsClipboardFormatAvailable(CF_UNICODETEXT)) return Held::Text;
    if (IsClipboardFormatAvailable(CF_DIB) || IsClipboardFormatAvailable(CF_DIBV5) || IsClipboardFormatAvailable(CF_BITMAP)) return Held::Picture;
    return Held::Nothing;
}

std::vector<std::string> PathsIn(HDROP drop) {
    std::vector<std::string> paths;
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT index = 0; index < count; ++index) {
        std::wstring path(size_t(DragQueryFileW(drop, index, nullptr, 0)) + 1, L'\0');
        path.resize(DragQueryFileW(drop, index, path.data(), UINT(path.size())));
        paths.push_back(ToUtf8(path));
    }
    return paths;
}

}

// ---- Keys

bool Window::Shortcut(WPARAM key, bool isControl, bool isShift, bool isAlt) {
    HostModel& host = Host();
    OpenTerminal* open = Front();
    const bool isAtSessions = place_ == Place::Sessions;
    if (key == VK_F11 && !isControl && !isAlt) return SetFullScreen(!isFullScreen_), true;
    if (isControl && key == VK_TAB) return host.SelectBeside(isShift ? -1 : 1), true;
    // The Mac's keys, with Control where it has Command, also where a program in the terminal has a
    // use for them: one key to press is worth more to the user. With Shift or Alt they go as well.
    if (isControl && !isShift && key >= '1' && key <= '9') {
        const auto tabs = host.TabsIn(host.Project());
        if (const size_t place = size_t(key - '1'); place < tabs.size()) ShowPlace(Place::Sessions, false), host.Select(*tabs[place]);
        return true;
    }
    if (isControl && isShift && !isAlt && (key == VK_OEM_4 || key == VK_OEM_6)) return host.SelectBeside(key == VK_OEM_4 ? -1 : 1), true;
    // The keyboard to another part, when there are more.
    if (isControl && isAlt && isAtSessions && host.Split().Parts(host.Members()).size() > 1) {
        if (key == VK_LEFT) return host.FocusPart(SplitPart::Main), true;
        if (key == VK_RIGHT) return host.FocusPart(SplitPart::Right), true;
        if (key == VK_DOWN) return host.FocusPart(SplitPart::Below), true;
        if (key == VK_UP) return host.FocusPart(SplitPart::Main), true;
    }
    if (isControl && !isAlt) {
        if (key == VK_OEM_COMMA) return ShowPlace(Place::Settings, false), true;
        if (key == VK_OEM_PLUS || key == VK_ADD) return Zoom(1), true;
        if ((key == VK_OEM_MINUS && !isShift) || key == VK_SUBTRACT) return Zoom(-1), true;
        if (key == '0' && !isShift) return Zoom(0), true;
        if (key == 'T') return Start(nullptr), true;
        if (isShift && key == 'R') return ToggleReading(), true;
        if (key == 'O') return AddFolder(), true;
        if (isShift && key == 'S') {
            looks_.showsFolders = !looks_.showsFolders;
            return SavePreferences(), Changed(), true;
        }
        if (isShift && (key == VK_PRIOR || key == VK_NEXT)) {
            if (const SessionInfo* session = host.Selected()) MoveTabBy(session->LayoutId(), key == VK_PRIOR ? -1 : 1);
            return true;
        }
        if (isShift && key >= '1' && key <= '9' && host.Agents()) {
            // The installed ones, in their order on the bar.
            size_t place = size_t(key - '1');
            for (const AgentInfo& agent : *host.Agents())
                if (agent.path && place-- == 0) return Start(&agent), true;
            return true;
        }
        if (key == 'W') {
            if (const SessionInfo* session = host.Selected()) AskToEnd(*session);
            return true;
        }
        if (!isAtSessions) return false;
        if (key == 'F') return OpenFind(), true;
        if (isShift && key == 'C') return Copy(), true;
        if (key == 'A' && open) return open->terminal.SelectAll(), Changed(), true;
        if (isShift && key == 'V') return Paste(), true;
        // As everywhere else in Windows, but only while something is chosen: it stops a program
        // otherwise.
        if (key == 'C' && open && open->terminal.SelectedText()) return Copy(), open->terminal.SelectNothing(), Changed(), true;
        if (key == 'V' && InClipboard() != Held::Nothing) return Paste(), true;
        if (key == VK_INSERT) return Copy(), true;
    }
    if (isShift && !isControl && !isAlt && key == VK_INSERT) return Paste(), true;
    if (key == VK_F3 && !isControl && !isAlt && isFinding_ && open) return open->terminal.FindNext(!isShift), Changed(), true;
    // Page Up and Down look through the lines, unless a program has the whole screen; so do Shift
    // with them, Home and End.
    if (!isControl && !isAlt && open && isAtSessions && !open->terminal.IsAlternate()) {
        const int page = std::max(1, open->terminal.Size().rows - 1);
        if (key == VK_PRIOR) return open->terminal.Scroll(-page), Changed(), true;
        if (key == VK_NEXT) return open->terminal.Scroll(page), Changed(), true;
        if (key == VK_HOME && isShift) return open->terminal.ScrollToRow(0), Changed(), true;
        if (key == VK_END && isShift) return open->terminal.ScrollToBottom(), Changed(), true;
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
        if (MenuKey(key)) return true;
        if (key == VK_ESCAPE) {
            if (menu_) menu_.reset();
            else if (!failure_.empty()) failure_.clear();
            else if (popover_) popover_.reset();
            else if (question_) question_.reset();
            else panel_ == Panel::Onboarding ? FinishOnboarding() : ClosePanel();
            Changed();
            return true;
        }
        if (key == VK_TAB && !isControl && !isAlt && !menu_) return MoveFocus(isShift ? -1 : 1), true;
        if ((key == VK_RETURN || key == VK_SPACE) && !menu_ && ActOnFocus()) return true;
        if ((key == VK_PRIOR || key == VK_NEXT || key == VK_UP || key == VK_DOWN) && !menu_ && !question_ && failure_.empty()) {
            const float by = Px(key == VK_PRIOR || key == VK_NEXT ? 300.0f : 60.0f) * (key == VK_PRIOR || key == VK_UP ? -1 : 1);
            float& scroll = popover_ ? popover_->scroll : panelScroll_;
            scroll = std::clamp(scroll + by, 0.0f, popover_ ? popover_->overflow : panelOverflow_);
            return Changed(), true;
        }
        if (key == VK_RETURN && defaultAct_ && !menu_) Act(defaultAct_);
        // Closing the window is Windows' own.
        return !(isAlt && key == VK_F4);
    }
    if (!isAltGr && Shortcut(key, isControl, isShift, isAlt)) return true;
    if (isAlt && !isControl && (key == VK_F4 || key == VK_SPACE)) return false;
    // With no terminal to type in, the keyboard goes through what is there.
    if (!FrontPane() && !isControl && !isAlt) {
        if (key == VK_TAB) return MoveFocus(isShift ? -1 : 1), true;
        if ((key == VK_RETURN || key == VK_SPACE) && ActOnFocus()) return true;
        if (key == VK_RETURN && defaultAct_) return Act(defaultAct_), true;
        if (place_ == Place::Settings && (key == VK_PRIOR || key == VK_NEXT || key == VK_UP || key == VK_DOWN)) {
            const float by = Px(key == VK_PRIOR || key == VK_NEXT ? 300.0f : 60.0f) * (key == VK_PRIOR || key == VK_UP ? -1 : 1);
            settingsScroll_ = std::clamp(settingsScroll_ + by, 0.0f, settingsOverflow_);
            return Changed(), true;
        }
    }
    OpenTerminal* open = Front();
    if (!open) return false;
    const bool isExtended = about & (1 << 24);
    KeyPress press;
    press.key = KeyOf(key, isExtended);
    if (press.key == GHOSTTY_KEY_UNIDENTIFIED) return false;
    const bool isTyped = !IsNoCharacter(key) && (isAltGr || !(isControl || isAlt));
    // What types a character comes as one, with what the keyboard and the input method make of it;
    // but a program that asked for keys gets the key, and its character with it.
    if (isTyped && (open->terminal.TakesPlainKeys() || !composing_.empty())) return false;
    press.mods = isAltGr ? GhosttyMods(isShift ? GHOSTTY_MODS_SHIFT : 0) : Mods();
    press.virtualKey = uint16_t(key);
    press.scanCode = uint16_t(about >> 16 & 0xFF);
    press.isExtended = isExtended;
    press.isRepeat = about & (1 << 30);
    if (!IsNoCharacter(key)) {
        const UINT plain = MapVirtualKeyW(UINT(key), MAPVK_VK_TO_CHAR) & 0x7FFF;
        press.plain = plain >= 'A' && plain <= 'Z' ? plain + 32 : plain;
        if (isTyped) {
            // Its characters are the next in the queue: `TranslateMessage` just put them there.
            std::wstring text;
            MSG next;
            while (PeekMessageW(&next, window_, WM_CHAR, WM_CHAR, PM_REMOVE)) text.push_back(wchar_t(next.wParam));
            // One that waits for a letter to stand over.
            if (text.empty()) return false;
            if (text.front() >= 0x20 && text.front() != 0x7F) press.text = ToUtf8(text);
        } else {
            press.text = TypedWithShift(key, press.scanCode, isShift);
        }
    }
    // Alt and an arrow go by words, as in the Mac's terminal. A console of Windows gets the keys.
    const bool isByWords = isAlt && !isControl && !isShift && (key == VK_LEFT || key == VK_RIGHT) && open->terminal.TakesPlainKeys() && !open->terminal.IsOn(9001);
    const Bytes typed = isByWords ? ToBytes(key == VK_LEFT ? "\x1b" "b" : "\x1b" "f") : open->terminal.Encode(press);
    if (typed.empty()) return false;
    if (isByWords) return SendTyped(*open, typed), true;
    press.isRelease = true, press.isRepeat = false;
    pressed_[key] = {open->layoutId, press};
    SendTyped(*open, typed);
    return true;
}

void Window::KeyUp(WPARAM key) {
    const auto held = pressed_.extract(key);
    if (held.empty()) return;
    auto& [session, press] = held.mapped();
    OpenTerminal* open = Host().ShownIn(session);
    if (!open || HasModal()) return;
    press.mods = Mods();
    // Nothing, but for a program that asked when keys come up again.
    Host().TypeTo(*open, open->terminal.Encode(press));
}

void Window::SendTyped(OpenTerminal& open, const Bytes& typed) {
    if (typed.empty()) return;
    open.terminal.ScrollToBottom();
    open.terminal.SelectNothing();
    Host().TypeTo(open, typed);
    RestartBlink();
}

void Window::Character(wchar_t unit) {
    if (HasModal() || !FrontPane()) return;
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
    if (open) SendTyped(*open, ToBytes(text));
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
    if (what & GCS_COMPSTR) {
        composing_ = read(GCS_COMPSTR);
        if (OpenTerminal* open = Front(); open && !composing_.empty()) open->terminal.ScrollToBottom();
    }
    ImmReleaseContext(window_, method);
    PlaceInputMethod();
    Changed();
}

void Window::PlaceInputMethod() {
    const Pane* pane = FrontPane();
    OpenTerminal* open = TerminalAt(pane);
    if (!open || !pane->grid || !open->terminal.View().cursor) return;
    const Cursor cursor = *open->terminal.View().cursor;
    const Rect cell = pane->grid->CellRect(pane->origin, cursor.x, cursor.y);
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
    if (!hasFocus) composing_.clear(), pressed_.clear();
    TellFocus();
    RestartBlink();
    Changed();
}

void Window::TellFocus() {
    if (local_) local_->TellFocus(hasFocus_ && !HasModal() && place_ == Place::Sessions && !remote_);
    if (remote_) remote_->TellFocus(hasFocus_ && !HasModal() && place_ == Place::Sessions);
}

void Window::RestartBlink() {
    isLit_ = true;
    blinksLeft_ = kBlinks;
    isBlinking_ = false;
    KillTimer(window_, kBlinkTimer);
    Changed();
}

void Window::KeepBlinking() {
    OpenTerminal* open = Front();
    // `INFINITE` is the user's own wish that nothing blinks.
    const UINT every = GetCaretBlinkTime();
    const bool blinks = hasFocus_ && open && open->terminal.View().cursor && open->terminal.View().cursor->isBlinking && every != 0 && every != INFINITE && blinksLeft_ > 0;
    if (blinks == std::exchange(isBlinking_, blinks)) return;
    if (blinks) SetTimer(window_, kBlinkTimer, std::max(200u, every), nullptr);
    else KillTimer(window_, kBlinkTimer), isLit_ = true;
}

void Window::Blink() {
    // For so long and then it stays: a window left alone does nothing at all.
    isLit_ = --blinksLeft_ <= 0 || !isLit_;
    Changed();
}

// ---- The pointer

TerminalPoint Window::InTerminal(const Pane& pane, Point at) {
    return {double(at.x - pane.origin.x), double(at.y - pane.origin.y), pane.grid ? double(pane.grid->CellWidth()) : 1, pane.grid ? double(pane.grid->CellHeight()) : 1};
}

void Window::MouseDown(Point at, GhosttyMouseButton button, WPARAM keys) {
    pointer_ = at;
    isTipShown_ = false;
    focused_.clear();
    KillTimer(window_, kTipTimer);
    if (const Hit* hit = HitAt(at)) {
        if (button == GHOSTTY_MOUSE_BUTTON_RIGHT) {
            if (hit->menu) std::function<void(Point)>(hit->menu)(at);
            return;
        }
        if (button == GHOSTTY_MOUSE_BUTTON_MIDDLE) {
            if (const SessionInfo* session = Host().Find(hit->tab)) AskToEnd(*session);
            return;
        }
        if (!hit->tab.empty() || !hit->folder.empty()) {
            drag_ = hit->tab.empty() ? Drag::Folder : Drag::Tab;
            dragged_ = hit->tab.empty() ? hit->folder : hit->tab;
            dragFrom_ = at;
            isDragMoved_ = false;
            SetCapture(window_);
        }
        if (hit->scroll) {
            // Beside the thumb it comes to the pointer.
            const float height = std::max(Px(28), hit->whole.h * hit->whole.h / (hit->whole.h + hit->overflow));
            const float top = hit->whole.y + (hit->whole.h - height) * *hit->scroll / hit->overflow;
            scrollGrab_ = at.y >= top && at.y < top + height ? at.y - top : height / 2;
            held_ = *hit, heldFrom_ = at;
            drag_ = Drag::Bar;
            SetCapture(window_);
            return MouseMove(at, keys);
        }
        // What it does may draw anew, and take the hit away with it.
        const Hit pressed = *hit;
        if (pressed.isInstant) Act(pressed.act);
        held_ = pressed, heldFrom_ = at;
        SetCapture(window_);
        return Changed();
    }
    if (HasModal()) return;
    if (button == GHOSTTY_MOUSE_BUTTON_LEFT) {
        for (const auto& [edge, drag] : {std::pair(sideEdge_, Drag::SideEdge), std::pair(acrossEdge_, Drag::Across), std::pair(downEdge_, Drag::Down)}) {
            if (!edge.Contains(at)) continue;
            drag_ = drag;
            SetCapture(window_);
            return;
        }
    }
    if (GetFocus() != window_) SetFocus(window_);
    const Pane* under = PaneAt(at);
    if (!under) return;
    // Kept: the next picture makes them anew.
    const Pane pane = *under;
    if (!Host().Selected() || Host().Selected()->LayoutId() != pane.session) {
        Host().FocusPart(pane.part);
    }
    OpenTerminal* open = TerminalAt(&pane);
    if (!open) return;
    // Clicking in it is using it, as typing is: it takes this window's size again.
    if (pane.isForeign && button == GHOSTTY_MOUSE_BUTTON_LEFT) Host().TakeControl(pane.session);
    if (button == GHOSTTY_MOUSE_BUTTON_LEFT && pane.scrollTrack.Contains(at)) {
        const Screen& screen = open->terminal.View();
        const float height = std::max(Px(28), pane.scrollTrack.h * float(screen.inView) / float(screen.total));
        const float top = pane.scrollTrack.y + (pane.scrollTrack.h - height) * float(screen.above) / float(screen.total - screen.inView);
        // Beside the bar it comes to the pointer.
        scrollGrab_ = at.y >= top && at.y < top + height ? at.y - top : height / 2;
        drag_ = Drag::Scroll;
        SetCapture(window_);
        return MouseMove(at, keys);
    }
    const bool isShift = keys & MK_SHIFT;
    if ((keys & MK_CONTROL) && button == GHOSTTY_MOUSE_BUTTON_LEFT) {
        if (const auto link = open->terminal.LinkAt(InTerminal(pane, at))) {
            ShellExecuteW(window_, L"open", ToWide(*link).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            return;
        }
    }
    // With Shift the pointer is the window's, even when the program asks for it.
    if (open->terminal.WantsMouse() && !isShift) {
        drag_ = Drag::Mouse;
        dragButton_ = button;
        SetCapture(window_);
        return Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Press, button, InTerminal(pane, at), Mods()));
    }
    if (button == GHOSTTY_MOUSE_BUTTON_RIGHT) return TerminalMenu(at);
    if (button != GHOSTTY_MOUSE_BUTTON_LEFT) return;
    drag_ = Drag::Select;
    SetCapture(window_);
    LARGE_INTEGER now{}, second{};
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&second);
    open->terminal.SelectFrom(InTerminal(pane, at), uint64_t(double(now.QuadPart) / double(second.QuadPart) * 1e9), uint64_t(GetDoubleClickTime()) * 1'000'000);
    Changed();
}

void Window::MouseMove(Point at, WPARAM keys) {
    // Windows says so again and again of a pointer that rests.
    const bool isMoved = at.x != pointer_.x || at.y != pointer_.y;
    pointer_ = at;
    const Pane* pane = FrontPane();
    OpenTerminal* open = TerminalAt(pane);
    switch (drag_) {
    case Drag::Select:
        if (open && isMoved) {
            open->terminal.SelectTo(InTerminal(*pane, at), IsDown(VK_MENU));
            SetTimer(window_, kSelectTimer, kSelectEvery, nullptr);
        }
        return Changed();
    case Drag::Mouse:
        if (open && isMoved) Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Move, dragButton_, InTerminal(*pane, at), Mods()));
        return;
    case Drag::Scroll:
        if (open) {
            const Screen& screen = open->terminal.View();
            const Rect& track = pane->scrollTrack;
            const float height = std::max(Px(28), track.h * float(screen.inView) / float(screen.total));
            const float part = std::clamp((at.y - scrollGrab_ - track.y) / std::max(1.0f, track.h - height), 0.0f, 1.0f);
            open->terminal.ScrollToRow(uint64_t(std::round(double(part) * double(screen.total - screen.inView))));
        }
        return Changed();
    case Drag::Tab:
    case Drag::Folder: return AimDrag(at);
    case Drag::SideEdge:
        looks_.foldersWidth = std::clamp(int((at.x - Px(46)) / scale_), Preferences::kNarrowestList, Preferences::kWidestList);
        return Changed();
    case Drag::Across: return Host().SetAcross(double(at.x - splitArea_.x) / std::max(1.0f, splitArea_.w));
    case Drag::Down: return Host().SetDown(double(at.y - splitArea_.y) / std::max(1.0f, splitArea_.h));
    case Drag::Bar: {
        const Rect& track = held_->whole;
        const float height = std::max(Px(28), track.h * track.h / (track.h + held_->overflow));
        *held_->scroll = std::clamp((at.y - scrollGrab_ - track.y) / std::max(1.0f, track.h - height), 0.0f, 1.0f) * held_->overflow;
        return Changed();
    }
    case Drag::None: break;
    }
    if (!isMoved) return;
    const bool wasChosen = menu_ && std::exchange(menu_->chosen, -1) != -1;
    const Hit* hit = HitAt(at);
    const auto linkBefore = std::exchange(link_, std::nullopt);
    std::string tip = hit ? hit->tip : std::string();
    const Pane* under = !hit && !HasModal() ? PaneAt(at) : nullptr;
    if (OpenTerminal* there = TerminalAt(under)) {
        if ((keys & MK_CONTROL) && !under->scrollTrack.Contains(at)) link_ = there->terminal.LinkAt(InTerminal(*under, at));
        if (link_) tip = *link_;
        else if (there->terminal.WantsMouse() && !(keys & MK_SHIFT)) Host().TypeTo(*there, there->terminal.EncodeMouse(Terminal::MouseAction::Move, GHOSTTY_MOUSE_BUTTON_UNKNOWN, InTerminal(*under, at), Mods()));
    }
    WatchNotices();
    const bool isOtherTip = tip != tip_;
    if (isOtherTip) {
        tip_ = tip;
        isTipShown_ = false;
        KillTimer(window_, kTipTimer);
        if (!tip_.empty()) SetTimer(window_, kTipTimer, kTipDelay, nullptr);
    }
    if (!isTipShown_) tipAt_ = at;
    SetCursorShape();
    // Drawn anew only when something looks other than it did: the pointer moves hundreds of times a
    // second.
    if (wasChosen || isOtherTip || link_ != linkBefore || std::any_of(askedOver_.begin(), askedOver_.end(), [at](const auto& one) { return one.first.Contains(at) != one.second; })) Changed();
}

void Window::LetGo(Point at) {
    const Hit held = *std::exchange(held_, std::nullopt);
    const bool isDragged = (drag_ == Drag::Tab || drag_ == Drag::Folder) && isDragMoved_;
    if (drag_ == Drag::None) ReleaseCapture();
    Changed();
    const Hit* under = isDragged ? nullptr : HitAt(at);
    if (!under) return;
    if (held.isInstant) {
        // A menu that was pulled open: the item it is let go over is chosen.
        const bool isPulled = std::hypot(at.x - heldFrom_.x, at.y - heldFrom_.y) >= Px(5);
        if (menu_ && isPulled && under->role == Role::Item) Act(under->act);
        return;
    }
    // Slid off it, nothing is done. Its words may have changed since; its place may not.
    if (held.act && under->whole == held.whole && under->role == held.role && under->tab == held.tab && under->folder == held.folder) Act(under->act);
}

void Window::MouseUp(Point at, GhosttyMouseButton button) {
    if (held_ && drag_ != Drag::Bar && button == GHOSTTY_MOUSE_BUTTON_LEFT) {
        pointer_ = at;
        LetGo(at);
    }
    if (drag_ == Drag::None || (drag_ == Drag::Mouse && button != dragButton_) || (drag_ != Drag::Mouse && button != GHOSTTY_MOUSE_BUTTON_LEFT)) return;
    if (drag_ == Drag::Tab || drag_ == Drag::Folder) Drop();
    const Drag drag = std::exchange(drag_, Drag::None);
    held_.reset();
    KillTimer(window_, kSelectTimer);
    ReleaseCapture();
    const Pane* pane = FrontPane();
    OpenTerminal* open = TerminalAt(pane);
    if (drag == Drag::Mouse && open) Host().Type(open->terminal.EncodeMouse(Terminal::MouseAction::Release, button, InTerminal(*pane, at), Mods()));
    if (drag == Drag::Select && open) open->terminal.EndSelect(InTerminal(*pane, at));
    if (drag == Drag::Across || drag == Drag::Down) KeepSplits();
    if (drag == Drag::SideEdge) SavePreferences();
    Changed();
}

void Window::KeepSelecting() {
    const Pane* pane = FrontPane();
    OpenTerminal* open = TerminalAt(pane);
    if (drag_ != Drag::Select || !open || !open->terminal.SelectOnward(InTerminal(*pane, pointer_), IsDown(VK_MENU))) {
        KillTimer(window_, kSelectTimer);
        return;
    }
    Changed();
}

void Window::AimDrag(Point at) {
    if (!isDragMoved_ && std::hypot(at.x - dragFrom_.x, at.y - dragFrom_.y) < Px(5)) return;
    isDragMoved_ = true;
    target_.reset();
    const float thick = Px(2.5f);
    if (drag_ == Drag::Tab)
        for (const Pane& pane : panes_)
            if (pane.whole.Contains(at) && pane.session != dragged_) {
                // Only its own project's are shown beside it.
                const auto members = Host().Members();
                if (std::find(members.begin(), members.end(), dragged_) != members.end()) target_ = Target{.part = pane.part, .mark = pane.whole};
                return Changed();
            }
    // Its order is the same in both: a tab goes into the list too, and a row into the strip.
    if (drag_ == Drag::Tab && stripArea_.Contains(at)) {
        const auto members = Host().Members();
        if (tabPlaces_.empty() || std::find(members.begin(), members.end(), dragged_) == members.end()) return Changed();
        // Before the one whose first half it is over, or after all.
        const auto next = std::find_if(tabPlaces_.begin(), tabPlaces_.end(), [&](const auto& one) { return at.x < one.second.Center().x; });
        const bool isLast = next == tabPlaces_.end();
        const Rect& beside = isLast ? tabPlaces_.back().second : next->second;
        target_ = Target{.before = isLast ? std::nullopt : std::optional(next->first), .mark = {isLast ? beside.Right() + Px(1) : beside.x - Px(3), beside.y + Px(2), thick, beside.h - Px(4)}};
        return Changed();
    }
    if (!listArea_.Contains(at)) return Changed();
    // Rows of its own folder only: a session is where it was started.
    std::vector<std::pair<std::string, Rect>> rows;
    const SessionInfo* own = drag_ == Drag::Tab ? Host().Find(dragged_) : nullptr;
    for (const auto& [id, row] : drag_ == Drag::Folder ? folderPlaces_ : rowPlaces_)
        if (const SessionInfo* one = own ? Host().Find(id) : nullptr; drag_ == Drag::Folder || (one && SameIgnoringCase(one->cwd, own->cwd))) rows.emplace_back(id, row);
    if (rows.empty()) return Changed();
    const auto next = std::find_if(rows.begin(), rows.end(), [&](const auto& one) { return at.y < one.second.Center().y; });
    const bool isLast = next == rows.end();
    const Rect& beside = isLast ? rows.back().second : next->second;
    target_ = Target{.before = isLast ? std::nullopt : std::optional(next->first), .mark = {beside.x, isLast ? beside.Bottom() : beside.y - Px(2), beside.w, thick}};
    Changed();
}

void Window::Drop() {
    const auto target = std::exchange(target_, std::nullopt);
    if (!isDragMoved_ || !target) return;
    if (target->part) return Host().ShowIn(dragged_, *target->part);
    if (target->before == dragged_) return;
    drag_ == Drag::Folder ? Host().MoveFolder(dragged_, target->before) : Host().MoveTab(dragged_, target->before);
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
    if (panel_ != Panel::None || question_ || !failure_.empty()) {
        if (!question_ && failure_.empty()) panelScroll_ = std::clamp(panelScroll_ + pixels, 0.0f, panelOverflow_);
        wheelRest_ = 0;
        return Changed();
    }
    if (popover_) {
        popover_->scroll = std::clamp(popover_->scroll + pixels, 0.0f, popover_->overflow);
        wheelRest_ = 0;
        return Changed();
    }
    for (auto& [id, notice] : openNotices_) {
        if (!notice.area.Contains(at) || notice.overflow <= 0) continue;
        notice.scroll = std::clamp(notice.scroll + pixels, 0.0f, notice.overflow);
        wheelRest_ = 0;
        return Changed();
    }
    const Pane* pane = noticesArea_.Contains(at) ? nullptr : PaneAt(at);
    OpenTerminal* open = TerminalAt(pane);
    if (!pane) {
        const auto scroll = [&](float& now, float most) { now = std::clamp(now + pixels, 0.0f, most); };
        if (noticesArea_.Contains(at)) scroll(noticesScroll_, noticesOverflow_);
        else if (stripArea_.Contains(at)) scroll(tabsScroll_, tabsOverflow_);
        else if (settingsArea_.Contains(at)) scroll(settingsScroll_, settingsOverflow_);
        else if (listArea_.Contains(at) && place_ == Place::Sessions) scroll(foldersScroll_, foldersOverflow_);
        wheelRest_ = 0;
        return Changed();
    }
    if (!open) return;
    if (keys & MK_CONTROL) {
        if (const int steps = wheelRest_ / WHEEL_DELTA) Zoom(steps > 0 ? 1 : -1), wheelRest_ = 0;
        return;
    }
    const double height = pane->grid ? double(pane->grid->CellHeight()) : 1;
    // A touchpad gives parts of a line, which move it by pixels; a wheel that clicks, whole ones.
    const double most = lines == WHEEL_PAGESCROLL ? open->terminal.Size().rows - 1 : int(lines);
    wheelPixels_ += double(delta) / WHEEL_DELTA * most * height;
    wheelRest_ = 0;
    const bool isForProgram = open->terminal.WantsMouse() && !(keys & MK_SHIFT);
    if (!isForProgram && !open->terminal.IsAlternate()) {
        const int whole = int(std::round(wheelPixels_));
        wheelPixels_ -= whole;
        open->terminal.ScrollByPixels(whole, int(height));
        return Changed();
    }
    // A program takes whole rows.
    const int rows = int(wheelPixels_ / height);
    wheelPixels_ -= rows * height;
    // One that fills the screen has no lines above it: it takes the arrows, unless it said not to.
    if (!isForProgram && !open->terminal.IsOn(1007)) return;
    KeyPress press;
    press.key = rows > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN;
    press.virtualKey = rows > 0 ? VK_UP : VK_DOWN;
    press.scanCode = uint16_t(MapVirtualKeyW(press.virtualKey, MAPVK_VK_TO_VSC));
    press.isExtended = true;
    Bytes told;
    for (int index = 0; index < std::min(std::abs(rows), kMostRows); ++index)
        Append(told, isForProgram ? open->terminal.EncodeMouse(Terminal::MouseAction::Press, rows > 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE, InTerminal(*pane, at), Mods()) : open->terminal.Encode(press));
    Host().TypeTo(*open, told);
}

void Window::LookForLink() {
    const bool isFree = drag_ == Drag::None && !HasModal() && !HitAt(pointer_);
    const Pane* under = isFree ? PaneAt(pointer_) : nullptr;
    OpenTerminal* open = TerminalAt(under);
    link_.reset();
    if (open && IsDown(VK_CONTROL) && !under->scrollTrack.Contains(pointer_)) link_ = open->terminal.LinkAt(InTerminal(*under, pointer_));
    if (isTracking_) SetCursorShape();
}

void Window::SetCursorShape() {
    LPCWSTR shape = IDC_ARROW;
    const bool isFree = !HasModal() && !HitAt(pointer_);
    const Pane* pane = isFree ? PaneAt(pointer_) : nullptr;
    if (drag_ == Drag::SideEdge || drag_ == Drag::Across || (isFree && (sideEdge_.Contains(pointer_) || acrossEdge_.Contains(pointer_)))) shape = IDC_SIZEWE;
    else if (drag_ == Drag::Down || (isFree && downEdge_.Contains(pointer_))) shape = IDC_SIZENS;
    else if (link_) shape = IDC_HAND;
    else if (drag_ == Drag::Select || (pane && !pane->scrollTrack.Contains(pointer_))) {
        const OpenTerminal* open = drag_ == Drag::Select ? Front() : TerminalAt(pane);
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
    OpenTerminal* open = Front();
    if (!open) return;
    const Held held = InClipboard();
    if ((held == Held::Files || held == Held::Picture) && !Host().IsLocal()) return Fail(kFilesNotHere);
    if (held == Held::Picture) return PastePicture(*open);
    if (!OpenClipboard(window_)) return Fail("Another program holds the clipboard, so nothing was pasted. Try again.");
    if (held == Held::Files) {
        const HANDLE drop = GetClipboardData(CF_HDROP);
        const std::vector<std::string> paths = drop ? PathsIn(HDROP(drop)) : std::vector<std::string>();
        CloseClipboard();
        return TypePaths(*open, paths);
    }
    std::wstring text;
    if (const HANDLE memory = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* characters = static_cast<const wchar_t*>(GlobalLock(memory))) text = characters;
        GlobalUnlock(memory);
    }
    CloseClipboard();
    SendTyped(*open, open->terminal.EncodePaste(ToUtf8(text)));
}

void Window::PastePicture(OpenTerminal& open) {
    const SessionInfo* session = Host().Find(open.id);
    const std::string agent = session ? session->AgentId() : std::string();
    // The agent takes it from the clipboard by a key of its own: Alt+V on Windows for these two,
    // where terminals keep Ctrl+V to themselves, and Ctrl+V for the others.
    const bool isAlt = agent == "claude" || agent == "copilot";
    KeyPress press{.key = GHOSTTY_KEY_V, .mods = GhosttyMods(isAlt ? GHOSTTY_MODS_ALT : GHOSTTY_MODS_CTRL), .plain = U'v', .text = "v", .virtualKey = 'V'};
    press.scanCode = uint16_t(MapVirtualKeyW('V', MAPVK_VK_TO_VSC));
    SendTyped(open, open.terminal.Encode(press));
}

void Window::TypePaths(OpenTerminal& open, const std::vector<std::string>& paths) {
    std::string typed;
    // A space after each, to go on writing.
    for (const std::string& path : paths) typed += QuotedPath(path) + " ";
    if (!typed.empty()) SendTyped(open, open.terminal.EncodePaste(typed));
}

void Window::DropFiles(HDROP drop) {
    const std::vector<std::string> paths = PathsIn(drop);
    POINT where{};
    DragQueryPoint(drop, &where);
    DragFinish(drop);
    const Point at{float(where.x), float(where.y)};
    if (HasModal() || paths.empty() || place_ != Place::Sessions) return;
    if (listArea_.Contains(at)) {
        if (!Host().IsLocal()) return Fail("Those folders are on this PC, and not on " + Host().Name() + ".");
        // Onto the list: folders to work in, the first of them picked.
        bool isFirst = true;
        for (const std::string& path : paths) {
            std::error_code problem;
            if (std::filesystem::is_directory(ToPath(path), problem)) AddFolderAt(path, std::exchange(isFirst, false));
            else Fail(LastPart(NormalizedPath(path)) + " is not a folder, and was not added.");
        }
        return;
    }
    const Pane* pane = PaneAt(at);
    OpenTerminal* open = pane ? TerminalAt(pane) : Front();
    if (!open) return;
    // Only this PC's own programs find them.
    if (!Host().IsLocal()) return Fail(kFilesNotHere);
    TypePaths(*open, paths);
    // One goes on writing there.
    if (pane) Host().FocusPart(pane->part);
    SetForegroundWindow(window_);
    SetFocus(window_);
}

void Window::TerminalMenu(Point at) {
    const Pane* pane = FrontPane();
    OpenTerminal* open = TerminalAt(pane);
    if (!open) return;
    std::vector<MenuItem> items;
    if (const auto link = open->terminal.LinkAt(InTerminal(*pane, at))) {
        items.push_back({"Open Link", [this, link = *link] { ShellExecuteW(window_, L"open", ToWide(link).c_str(), nullptr, nullptr, SW_SHOWNORMAL); }, icons::kOpen, "Ctrl+Click"});
        items.push_back({"Copy Link", [this, link = *link] { PutInClipboard(link); }, icons::kCopy});
        items.push_back(MenuItem::Separator());
    }
    items.push_back({.label = "Copy", .act = [this] { Copy(); }, .icon = icons::kCopy, .keys = "Ctrl+C", .isEnabled = open->terminal.SelectedText().has_value()});
    items.push_back({.label = "Paste", .act = [this] { Paste(); }, .icon = icons::kPaste, .keys = "Ctrl+V", .isEnabled = InClipboard() != Held::Nothing});
    items.push_back({.label = "Select All", .act = [this] { if (OpenTerminal* now = Host().Shown()) now->terminal.SelectAll(); }, .keys = "Ctrl+A"});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Find…", .act = [this] { OpenFind(); }, .icon = icons::kSearch, .keys = "Ctrl+F"});
    OpenMenu({at.x, at.y, 0, 0}, std::move(items), Px(240));
}

void Window::OpenFind() {
    OpenTerminal* open = Front();
    if (!open) return;
    if (isFinding_ && findIn_ != open->layoutId) CloseFind();
    isFinding_ = true;
    findIn_ = open->layoutId;
    if (const HWND field = FieldWindow(Field::Find)) {
        SetFocus(field);
        SendMessageW(field, EM_SETSEL, 0, -1);
    }
    Changed();
}

void Window::CloseFind() {
    if (!isFinding_) return;
    isFinding_ = false;
    for (HostModel* host : {local_.get(), remote_.get()})
        if (OpenTerminal* open = host ? host->ShownIn(findIn_) : nullptr) open->terminal.Find({});
    findIn_.clear();
    DropField(Field::Find);
    SetFocus(window_);
    Changed();
}

void Window::Zoom(int by) {
    const int size = by == 0 ? Preferences().fontSize : std::clamp(looks_.fontSize + by, Preferences::kSmallestFont, Preferences::kLargestFont);
    if (size == looks_.fontSize) return;
    looks_.fontSize = size;
    DropGrids();
    KeepLooks();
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
