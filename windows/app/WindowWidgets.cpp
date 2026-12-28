#include <windows.h>

#include <commctrl.h>

#include <algorithm>
#include <cmath>

#include "Icons.h"
#include "Signs.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr Color kWhite = Color::Rgb(0xFFFFFF);

/// What a kind of button has: its height and radius, the size of its letters and sign, and the space
/// at its sides.
struct Measures {
    float height, radius, text, sign, side;
};
constexpr Measures kMeasures[] = {{26, 7, 12, 12, 10}, {21, 5, 11.5f, 11, 8}, {27, 6, 13, 13, 12}, {36, 9, 13, 14, 14}};

}

Rect Window::Whole() const {
    RECT client{};
    GetClientRect(window_, &client);
    return {0, 0, float(client.right), float(client.bottom)};
}

float Window::HeightOf(float width, const std::function<void(Rect&)>& draw) {
    const bool wasMuted = canvas_->Mute(true);
    const size_t hits = hits_.size(), placed = placed_.size(), controls = controls_.size();
    const auto clip = std::exchange(hitClip_, std::nullopt);
    const auto act = defaultAct_;
    Rect at{0, 0, width, 0};
    draw(at);
    hits_.resize(hits);
    placed_.resize(placed);
    controls_.erase(controls_.begin() + ptrdiff_t(controls), controls_.end());
    hitClip_ = clip;
    defaultAct_ = act;
    canvas_->Mute(wasMuted);
    return at.y;
}

bool Window::IsOver(const Rect& area) const { return !canvas_->IsMuted() && (!hitClip_ || hitClip_->Contains(pointer_)) && area.Contains(pointer_) && drag_ == Drag::None; }

void Window::AddHit(Hit hit) {
    if (hit.role != Role::None) AddControl({.role = hit.role, .name = hit.name.empty() ? hit.tip : hit.name, .help = hit.tip, .isOn = hit.isOn, .area = hit.area, .act = hit.act});
    if (hitClip_) {
        const float right = std::min(hit.area.Right(), hitClip_->Right()), bottom = std::min(hit.area.Bottom(), hitClip_->Bottom());
        hit.area.x = std::max(hit.area.x, hitClip_->x), hit.area.y = std::max(hit.area.y, hitClip_->y);
        hit.area.w = right - hit.area.x, hit.area.h = bottom - hit.area.y;
        if (hit.area.w <= 0 || hit.area.h <= 0) return;
    }
    hits_.push_back(std::move(hit));
}

const Window::Hit* Window::HitAt(Point at) const {
    const auto found = std::find_if(hits_.rbegin(), hits_.rend(), [&](const Hit& hit) { return hit.area.Contains(at); });
    return found == hits_.rend() ? nullptr : &*found;
}

void Window::Sign(const wchar_t* sign, const Rect& at, float size, Color color, Color ground) {
    if (!sign) return;
    if (IsOwnSign(sign)) return DrawOwnSign(*canvas_, sign, at, size * scale_, color, ground);
    canvas_->Text(sign, at, TextStyle::Icon(size * scale_), color);
}

float Window::ButtonHeight(Size size) const { return Px(kMeasures[size_t(size)].height); }

float Window::ButtonWidth(const ButtonWords& words, Size size) {
    const Measures& measures = kMeasures[size_t(size)];
    float width = Px(measures.side) * 2;
    if (words.icon) width += Px(measures.sign) + (words.label.empty() ? 0 : Px(6));
    if (!words.label.empty()) width += canvas_->Measure(words.label, size == Size::Bar ? Style(measures.text).Strong() : Style(measures.text).Medium()).x + 1;
    if (words.hasMenu) width += Px(15);
    if (words.isMissing) width += Px(17);
    return std::ceil(width);
}

void Window::Button(const Rect& at, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled, Size size) {
    const Measures& measures = kMeasures[size_t(size)];
    const float radius = Px(measures.radius);
    const bool isOver = isEnabled && IsOver(at), isBar = size == Size::Bar;
    Color ground = Color::White(isBar || size == Size::Large ? 0.06f : 0.12f), text = theme::kText;
    if (look == Look::Main) ground = isBar ? theme::kMain : theme::kAccent;
    if (look == Look::Destructive) ground = theme::kDestructive;
    if (look == Look::Away) ground = theme::kAway;
    if (look != Look::Plain && look != Look::Raised) text = kWhite;
    const float faded = isEnabled ? 1 : 0.4f;
    if (look != Look::Plain) canvas_->Round(at, radius, ground.Faded(faded));
    if (look == Look::Raised && (isBar || size == Size::Large)) canvas_->Outline(at, radius, 1, theme::kHairline);
    if (isOver) canvas_->Round(at, radius, Color::White(look == Look::Raised ? 0.07f : 0.1f));
    text = text.Faded(words.isMissing ? 0.6f * faded : faded);
    Rect inside = at.Inset(Px(measures.side), 0);
    if (words.icon) {
        const Color color = words.iconColor ? words.iconColor->Faded(words.isMissing ? 0.6f * faded : faded) : text;
        const Rect sign = inside.CutLeft(Px(measures.sign));
        Sign(words.icon, words.label.empty() && !words.isMissing && !words.hasMenu ? at : sign, measures.sign, color, ground);
        if (!words.label.empty()) inside.CutLeft(Px(6));
    }
    if (words.isMissing) inside.CutLeft(Px(6)), Sign(icons::kInstall, inside.CutLeft(Px(11)), 11, theme::kDim.Faded(faded));
    if (words.hasMenu) Sign(icons::kUpDown, inside.CutRight(Px(9)), 9, text.Faded(0.8f)), inside.CutRight(Px(6));
    const TextStyle style = isBar && look != Look::Raised ? Style(measures.text).Strong() : Style(measures.text).Medium();
    canvas_->Text(words.label, words.icon ? inside : at, style.Aligned(words.icon ? Align::Start : Align::Middle), text);
    const std::string& name = !words.spoken.empty() ? words.spoken : !words.label.empty() ? words.label : words.tip;
    if (isEnabled) AddHit({.area = at, .act = std::move(act), .tip = words.tip, .role = Role::Button, .name = name});
    else AddControl({.role = Role::Button, .name = name, .help = words.tip, .area = at});
}

void Window::ButtonIn(Rect& row, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled, Size size) {
    const float height = ButtonHeight(size);
    const Rect at = row.CutRight(ButtonWidth(words, size));
    Button({at.x, std::round(at.y + (at.h - height) / 2), at.w, height}, words, look, std::move(act), isEnabled, size);
    row.CutRight(Px(8));
}

void Window::IconButton(const Rect& at, const wchar_t* icon, float size, const std::string& tip, std::function<void()> act, Color color) {
    if (IsOver(at)) canvas_->Round(at, Px(5), Color::White(0.08f));
    Sign(icon, at, size, IsOver(at) && color == theme::kDim ? theme::kText : color);
    AddHit({.area = at, .act = std::move(act), .tip = tip, .role = Role::Button, .name = tip});
}

void Window::Label(Rect& at, const std::string& text, const TextStyle& style, Color color, float gap) {
    const float height = canvas_->Measure(text, style, at.w).y;
    Read(text, {at.x, at.y, at.w, height});
    canvas_->Text(text, at.CutTop(height), style, color);
    at.CutTop(gap);
}

void Window::SignLabel(Rect& at, const wchar_t* sign, const std::string& text, float size, Color signColor, Color color, float gap) {
    Rect words = at;
    const Rect mark = words.CutLeft(Px(size + 1));
    words.CutLeft(Px(7));
    const float line = canvas_->Measure("A", Style(size).Wrapped()).y;
    Sign(sign, {mark.x, mark.y, mark.w, line}, size, signColor, theme::kTerminal);
    Label(words, text, Style(size).Wrapped(), color, gap);
    at.CutTop(words.y - at.y);
}

void Window::Line(Rect& at, float around) {
    at.CutTop(around);
    const Rect line = at.CutTop(std::max(1.0f, std::floor(scale_)));
    canvas_->Fill({line.x, std::round(line.y), line.w, line.h}, theme::kHairline);
    at.CutTop(around);
}

void Window::Switch(const Rect& at, bool isOn, std::function<void(bool)> act, const std::string& tip, const std::string& name) {
    const Rect track{at.Right() - Px(32), std::round(at.Center().y - Px(9)), Px(32), Px(18)};
    canvas_->Round(track, Px(9), isOn ? theme::kAccent : Color::White(0.18f));
    const float knob = Px(14);
    canvas_->Round({isOn ? track.Right() - knob - Px(2) : track.x + Px(2), track.y + Px(2), knob, knob}, knob / 2, kWhite);
    AddHit({.area = at, .act = [act = std::move(act), isOn] { act(!isOn); }, .tip = tip, .role = Role::Switch, .name = name, .isOn = isOn});
}

void Window::Choice(const Rect& at, const std::string& label, std::function<std::vector<MenuItem>()> items, const std::string& name) {
    canvas_->Round(at, Px(6), Color::White(IsOver(at) ? 0.17f : 0.12f));
    Rect inside = at.Inset(Px(10), 0);
    Sign(icons::kUpDown, inside.CutRight(Px(10)), 10, theme::kText);
    inside.CutRight(Px(6));
    canvas_->Text(label, inside, Style(13), theme::kText);
    const auto open = [this, at, items = std::move(items)] { OpenMenu(at, items(), at.w); };
    AddControl({.role = Role::Choice, .name = name, .value = label, .area = at, .act = open});
    AddHit({.area = at, .act = open});
}

std::string Window::CutMiddle(const std::string& text, const TextStyle& style, float width) {
    if (canvas_->Measure(text, style).x <= width) return text;
    std::vector<std::string> characters;
    ForEachCharacter(text, [&](uint32_t, std::string_view one) { characters.emplace_back(one); });
    const auto cut = [&](size_t kept) {
        std::string parts;
        for (size_t index = 0; index < (kept + 1) / 2; ++index) parts += characters[index];
        parts += "…";
        for (size_t index = characters.size() - kept / 2; index < characters.size(); ++index) parts += characters[index];
        return parts;
    };
    size_t fits = 0, over = characters.size();
    while (over - fits > 1) {
        const size_t middle = (fits + over) / 2;
        (canvas_->Measure(cut(middle), style).x <= width ? fits : over) = middle;
    }
    return cut(fits);
}

void Window::ScrollIn(const Rect& room, float used, float& scroll, float& overflow, const std::function<void()>& draw) {
    overflow = std::max(0.0f, used - room.h);
    scroll = std::clamp(scroll, 0.0f, overflow);
    canvas_->Clip(room);
    hitClip_ = room, hitScroll_ = &scroll;
    draw();
    canvas_->Unclip();
    hitClip_.reset(), hitScroll_ = nullptr;
}

void Window::DrawTip() {
    if (!isTipShown_ || tip_.empty() || drag_ != Drag::None) return;
    const TextStyle style = Style(12).Wrapped();
    const Point size = canvas_->Measure(tip_, style, Px(420));
    const Rect whole = Whole();
    Rect box{tipAt_.x, tipAt_.y + Px(20), size.x + Px(16), size.y + Px(10)};
    box.x = std::clamp(box.x, Px(4), std::max(Px(4), whole.w - box.w - Px(4)));
    if (box.Bottom() > whole.h) box.y = tipAt_.y - box.h - Px(6);
    canvas_->Shadow(box, Px(5), Px(6));
    canvas_->Round(box, Px(5), theme::kSheet);
    canvas_->Outline(box, Px(5), 1, theme::kSheetEdge);
    canvas_->Text(tip_, box.Inset(Px(8), Px(5)), style, theme::kText);
}

void Window::OpenMenu(const Rect& below, std::vector<MenuItem> items, float width) {
    // The arrows choose in it, whatever had the keyboard.
    if (GetFocus() && GetFocus() != window_ && IsChild(window_, GetFocus())) SetFocus(window_);
    menu_ = Menu{.below = below, .width = width, .items = std::move(items)};
    Changed();
}

void Window::OpenPopover(const Rect& above, float width, std::function<void(Rect&)> draw) {
    popover_ = Popover{.above = above, .width = width, .draw = std::move(draw)};
    Changed();
}

void Window::CopyFrom(const std::string& text) {
    PutInClipboard(text);
    copied_ = text;
    copiedAt_ = GetTickCount64();
    Changed();
}

void Window::Loading(const std::string& name, const std::string& words, const Rect& area, std::optional<Color> cover, std::function<void()> retry) {
    constexpr ULONGLONG kDelay = 300, kSlowAfter = 10'000, kForgotten = 500;
    constexpr UINT kEvery = 60;
    const ULONGLONG now = GetTickCount64();
    std::erase_if(waits_, [now](const auto& one) { return now - one.second.second > kForgotten; });
    auto& [since, drawn] = waits_.try_emplace(name, now, now).first->second;
    drawn = now;
    SetTimer(window_, kMotionTimer, kEvery, nullptr);
    if (now - since < kDelay) return;
    const bool isSlow = now - since >= kDelay + kSlowAfter;
    if (cover) canvas_->Fill(area, *cover);
    const Point middle{area.Center().x, area.Center().y - Px(isSlow ? 34.0f : 14.0f)};
    // As the Mac's: lines around, the brightest going on.
    constexpr int kLines = 8;
    for (int index = 0; index < kLines; ++index) {
        const float angle = float(index) / kLines * 6.2831853f, x = std::sin(angle), y = -std::cos(angle);
        const int behind = (int(now / 100 % kLines) - index + kLines) % kLines;
        canvas_->Line({middle.x + x * Px(4.5f), middle.y + y * Px(4.5f)}, {middle.x + x * Px(9), middle.y + y * Px(9)}, Px(2), Color::White(0.6f - 0.07f * float(behind)));
    }
    Rect line{area.x, middle.y + Px(20), area.w, Px(18)};
    canvas_->Text(words, line, Style(12).Aligned(Align::Middle), theme::kDim);
    if (!isSlow) return;
    line.y += Px(22);
    canvas_->Text("This is taking longer than usual.", line, Style(12).Aligned(Align::Middle), theme::kFaint);
    if (!retry) return;
    const ButtonWords again{.label = "Try Again"};
    const float width = ButtonWidth(again);
    Button({std::round(area.Center().x - width / 2), line.Bottom() + Px(8), width, ButtonHeight(Size::Usual)}, again, Look::Raised, [this, name, retry] {
        waits_.erase(name);
        retry();
    });
}

// ---- Text fields

LRESULT CALLBACK Window::FieldReceive(HWND field, UINT message, WPARAM first, LPARAM second, UINT_PTR id, DWORD_PTR self) {
    Window& window = *reinterpret_cast<Window*>(self);
    const bool isMultiline = IsLong(Field(id));
    if (message == WM_KEYDOWN) {
        const bool isShift = GetKeyState(VK_SHIFT) < 0;
        if (first == VK_TAB && GetKeyState(VK_CONTROL) >= 0) {
            for (const Control& one : window.controls_)
                if (one.field == Field(id)) window.focused_ = one.key;
            window.MoveFocus(isShift ? -1 : 1);
            return 0;
        }
        if (first == VK_ESCAPE) {
            if (Field(id) == Field::Find) window.CloseFind();
            else if (window.panel_ != Panel::None) window.ClosePanel();
            else SetFocus(window.window_);
            return 0;
        }
        if ((first == VK_RETURN || first == VK_F3) && Field(id) == Field::Find) {
            if (OpenTerminal* open = window.Front()) open->terminal.FindNext(!isShift);
            window.Changed();
            return 0;
        }
        if (first == VK_RETURN && !isMultiline) {
            if (window.defaultAct_) Act(window.defaultAct_);
            return 0;
        }
    }
    // The window's own shortcuts work here too, but for those that edit text.
    if ((message == WM_KEYDOWN || message == WM_SYSKEYDOWN) && !window.HasModal()) {
        const bool isControl = GetKeyState(VK_CONTROL) < 0, isShift = GetKeyState(VK_SHIFT) < 0, isAlt = GetKeyState(VK_MENU) < 0;
        const bool isEdit = first == VK_INSERT || first == VK_PRIOR || first == VK_NEXT || first == VK_HOME || first == VK_END || (isControl && !isShift && !isAlt && first >= 'A' && first <= 'Z');
        const bool isAltGr = GetKeyState(VK_RMENU) < 0 && isControl;
        if (!isEdit && !isAltGr && (isControl || first == VK_F11) && window.Shortcut(first, isControl, isShift, isAlt)) return 0;
    }
    // A single line beeps at Return and Escape otherwise.
    if (message == WM_CHAR && (first == VK_ESCAPE || first == VK_TAB || (first == VK_RETURN && !isMultiline))) return 0;
    if (message == WM_NCDESTROY) RemoveWindowSubclass(field, FieldReceive, id);
    return DefSubclassProc(field, message, first, second);
}

HWND Window::FieldWindow(Field field) const {
    const auto found = fields_.find(field);
    return found == fields_.end() ? nullptr : found->second;
}

void Window::SetFieldText(Field field, const std::string& text) {
    HWND& handle = fields_[field];
    if (!handle) {
        handle = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | (IsLong(field) ? ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN : ES_AUTOHSCROLL), 0, 0, 10, 10, window_, nullptr, nullptr, nullptr);
        SendMessageW(handle, WM_SETFONT, WPARAM(field == Field::Find ? fieldFont_ : codeFont_), FALSE);
        SetWindowSubclass(handle, FieldReceive, UINT_PTR(field), DWORD_PTR(this));
        Accessibility::Name(handle, NameOf(field));
        SendMessageW(handle, EM_SETLIMITTEXT, 32 * 1024, 0);
        // Not in the middle of drawing.
        if (!IsLong(field)) Post([handle = handle] { SetFocus(handle); });
    }
    SetWindowTextW(handle, ToWide(text).c_str());
}

std::string Window::FieldText(Field field) const {
    const HWND handle = FieldWindow(field);
    if (!handle) return {};
    std::wstring text(size_t(GetWindowTextLengthW(handle)) + 1, L'\0');
    text.resize(size_t(GetWindowTextW(handle, text.data(), int(text.size()))));
    return ToUtf8(text);
}

const char* Window::NameOf(Field field) {
    switch (field) {
    case Field::Link: return "Pairing link";
    case Field::Startup: return "Run when a shell opens";
    case Field::Find: return "Find";
    case Field::Program: return "Shell";
    }
    return "";
}

void Window::PlaceField(Field field, const Rect& at) {
    AddControl({.name = NameOf(field), .area = at, .act = [] {}, .field = field});
    if (canvas_->IsMuted()) return;
    canvas_->Round(at, Px(6), theme::kField);
    canvas_->Outline(at, Px(6), 1, GetFocus() && GetFocus() == FieldWindow(field) ? theme::kAccent : Color::White(0.12f));
    if (!FieldWindow(field)) SetFieldText(field, {});
    // Windows draws over what is around it, so it is left out where it would not fit whole.
    if (hitClip_ && (at.y < hitClip_->y || at.Bottom() > hitClip_->Bottom())) return;
    placed_.push_back(field);
    const HWND handle = FieldWindow(field);
    const float line = Px(18);
    const Rect inside = IsLong(field) ? at.Inset(Px(8), Px(6)) : Rect{at.x + Px(8), std::round(at.Center().y - line / 2), at.w - Px(16), line};
    RECT now{};
    GetWindowRect(handle, &now);
    MapWindowPoints(nullptr, window_, reinterpret_cast<POINT*>(&now), 2);
    const RECT wanted{LONG(inside.x), LONG(inside.y), LONG(inside.x) + LONG(inside.w), LONG(inside.y) + LONG(inside.h)};
    if (EqualRect(&now, &wanted) && IsWindowVisible(handle)) return;
    Post([this, field, wanted] {
        // It may be gone by then, or behind something.
        if (std::find(placed_.begin(), placed_.end(), field) == placed_.end()) return;
        if (const HWND one = FieldWindow(field)) SetWindowPos(one, HWND_TOP, wanted.left, wanted.top, wanted.right - wanted.left, wanted.bottom - wanted.top, SWP_SHOWWINDOW | SWP_NOACTIVATE);
    });
}

void Window::HideFields() {
    for (const auto& [field, handle] : fields_)
        if (std::find(placed_.begin(), placed_.end(), field) == placed_.end() && IsWindowVisible(handle)) ShowWindowAsync(handle, SW_HIDE);
}

void Window::DropField(Field field) {
    const auto found = fields_.find(field);
    if (found == fields_.end()) return;
    const HWND handle = found->second;
    fields_.erase(found);
    // It may be the one whose key is being handled.
    Post([handle] { DestroyWindow(handle); });
    ShowWindow(handle, SW_HIDE);
}

}
