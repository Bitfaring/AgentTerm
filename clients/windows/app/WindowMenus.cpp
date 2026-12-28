#include <windows.h>

#include <algorithm>
#include <cmath>

#include "Text.h"
#include "Window.h"

namespace agentterm {

void Window::AddCloseItems(std::vector<MenuItem>& items, const std::string& keep) {
    const auto label = [this](const std::string& words, const std::string& kept) {
        const auto those = ThoseToClose(kept);
        const bool asks = std::any_of(those.begin(), those.end(), [](const SessionInfo* one) { return one->IsBusy(); });
        return words + (asks ? "…" : "");
    };
    items.push_back({.label = label("Close Other Tabs", keep), .act = [this, keep] { CloseTabs(keep); }, .isEnabled = !ThoseToClose(keep).empty()});
    items.push_back({.label = label("Close All Tabs", {}), .act = [this] { CloseTabs({}); }, .isEnabled = !ThoseToClose({}).empty()});
}

// ---- The keyboard in what is drawn: a terminal has the keys of its own

bool Window::MenuKey(WPARAM key) {
    if (!menu_) return false;
    const auto& items = menu_->items;
    const int count = int(items.size());
    const auto go = [&](int from, int by) {
        for (int step = 0, at = from; step < count; ++step, at += by) {
            const int place = (at % count + count) % count;
            if (items[size_t(place)].isSeparator || !items[size_t(place)].isEnabled) continue;
            menu_->chosen = place, menu_->isFollowing = true;
            return Changed();
        }
    };
    switch (key) {
    case VK_DOWN: go(menu_->chosen + 1, 1); break;
    case VK_UP: go(menu_->chosen < 0 ? count - 1 : menu_->chosen - 1, -1); break;
    case VK_TAB: GetKeyState(VK_SHIFT) < 0 ? go(menu_->chosen < 0 ? count - 1 : menu_->chosen - 1, -1) : go(menu_->chosen + 1, 1); break;
    case VK_HOME: go(0, 1); break;
    case VK_END: go(count - 1, -1); break;
    case VK_RETURN: case VK_SPACE: if (menu_->chosen >= 0) ChooseItem(size_t(menu_->chosen)); break;
    default: return false;
    }
    return true;
}

void Window::ChooseItem(size_t index) {
    if (!menu_ || index >= menu_->items.size()) return;
    const auto act = menu_->items[index].act;
    menu_.reset();
    if (act) act();
    Changed();
}

void Window::AddControl(Control control) {
    // Two of one name are told apart by which comes first.
    const auto same = std::count_if(controls_.begin(), controls_.end(), [&](const Control& one) { return one.role == control.role && one.name == control.name; });
    control.key = std::to_string(int(control.role)) + ":" + std::to_string(same) + ":" + control.name;
    control.clip = hitClip_;
    control.scroll = hitScroll_;
    if (!canvas_->IsMuted() && !focused_.empty() && control.key == focused_ && !control.field) canvas_->Outline(control.area.Inset(-Px(4)), Px(9), Px(2), theme::kAccent);
    controls_.push_back(std::move(control));
}

bool Window::MoveFocus(int by) {
    std::vector<const Control*> stops;
    for (const Control& one : controls_)
        if (one.act) stops.push_back(&one);
    if (stops.empty()) return false;
    const auto now = std::find_if(stops.begin(), stops.end(), [this](const Control* one) { return one->key == focused_; });
    const int count = int(stops.size());
    int from = now == stops.end() ? (by > 0 ? -1 : count) : int(now - stops.begin());
    // At first to what the place is about, not to the bar over it.
    if (now == stops.end() && by > 0 && !HasModal()) {
        const auto first = std::find_if(stops.begin(), stops.end(), [this](const Control* one) { return one->area.y >= titleBar_.Bottom() && one->area.x >= listArea_.x; });
        if (first != stops.end()) from = int(first - stops.begin()) - 1;
    }
    const Control& next = *stops[size_t(((from + by) % count + count) % count)];
    focused_ = next.key;
    // What is out of sight in a part that scrolls is brought into it.
    if (next.clip && next.scroll) {
        const float above = next.clip->y + Px(10) - next.area.y, below = next.area.Bottom() + Px(10) - next.clip->Bottom();
        if (above > 0) *next.scroll = std::max(0.0f, *next.scroll - above);
        else if (below > 0) *next.scroll += below;
    }
    if (next.field) Post([this, field = *next.field] { if (const HWND one = FieldWindow(field)) SetFocus(one); });
    else if (GetFocus() != window_) SetFocus(window_);
    accessible_->Focused(focused_);
    Changed();
    return true;
}

bool Window::ActOnFocus() {
    const auto now = std::find_if(controls_.begin(), controls_.end(), [this](const Control& one) { return !focused_.empty() && one.key == focused_; });
    if (now == controls_.end() || !now->act || now->field) return false;
    Act(now->act);
    return true;
}

std::vector<AccessibleItem> Window::Parts() {
    std::vector<AccessibleItem> parts;
    for (const Control& one : controls_) {
        // Windows' own fields tell of themselves.
        if (one.field) continue;
        const bool isOut = one.clip && (one.area.Bottom() <= one.clip->y || one.area.y >= one.clip->Bottom() || one.area.Right() <= one.clip->x || one.area.x >= one.clip->Right());
        std::string value = one.value;
        if (one.role == Role::Terminal)
            if (const OpenTerminal* open = Host().ShownIn(one.value)) value = open->terminal.View().Text();
        parts.push_back({one.key, one.name, one.help, value, one.role, one.isOn, isOut, one.key == focused_ || (one.role == Role::Terminal && one.isOn && hasFocus_ && !HasModal()), one.area, one.act});
    }
    return parts;
}

}
