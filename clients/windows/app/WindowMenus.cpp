#include <windows.h>

#include <algorithm>
#include <cmath>

#include "Channel.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr const char* kMenus[] = {"File", "Tab", "View"};
constexpr int kMenuCount = 3;
constexpr float kNameSide = 9, kSignWidth = 34;

}

// ---- The app's menus, at the left of its bar: as the Mac's, in the menu bar there

float Window::MenusWidth() {
    float width = 0;
    for (const char* name : kMenus) width += std::ceil(canvas_->Measure(name, Style(12.5f)).x) + Px(kNameSide) * 2;
    return width;
}

void Window::DrawMenus(const Rect& bar, float room) {
    menuPlaces_.clear();
    const float height = Px(26), y = std::round(bar.Center().y - height / 2);
    float x = bar.x + Px(8);
    const auto draw = [&](const Rect& at, const std::string& name, const wchar_t* sign, std::function<void()> act) {
        if (IsOver(at)) canvas_->Round(at, Px(6), Color::White(0.09f));
        if (sign) Sign(sign, at, 14, theme::kDim);
        else canvas_->Text(name, at, Style(12.5f).Aligned(Align::Middle), IsOver(at) ? theme::kText : theme::kDim);
        AddHit({.area = at, .act = std::move(act), .tip = sign ? "Menu (Ctrl+Shift+M)" : "", .role = Role::Button, .name = sign ? "Menu" : name + " menu", .isInstant = true});
    };
    if (MenusWidth() + Px(16) > room) {
        const Rect at{x, y, Px(kSignWidth), height};
        menuPlaces_.assign(kMenuCount, at);
        return draw(at, {}, icons::kMenu, [this] { OpenMenus(); });
    }
    for (int index = 0; index < kMenuCount; ++index) {
        const Rect at{x, y, std::ceil(canvas_->Measure(kMenus[index], Style(12.5f)).x) + Px(kNameSide) * 2, height};
        menuPlaces_.push_back(at);
        draw(at, kMenus[index], nullptr, [this, index] { OpenBarMenu(index); });
        x = at.Right();
    }
}

void Window::OpenMenus() {
    if (menuPlaces_.empty()) menuPlaces_.assign(kMenuCount, Rect{Px(8), Px(8), 0, 0});
    if (menuPlaces_.front().x != menuPlaces_.back().x) return OpenBarMenu(0);
    std::vector<MenuItem> items;
    for (int index = 0; index < kMenuCount; ++index) items.push_back({.label = kMenus[index], .act = [this, index] { OpenBarMenu(index); }, .keys = "›"});
    OpenMenu(menuPlaces_.front(), std::move(items));
}

void Window::OpenBarMenu(int index) {
    index = (index + kMenuCount) % kMenuCount;
    OpenMenu(menuPlaces_[size_t(index)], index == 0 ? FileMenu() : index == 1 ? TabMenu() : ViewMenu(), Px(250));
    menu_->bar = index;
}

std::vector<MenuItem> Window::FileMenu() {
    HostModel& host = Host();
    const bool isConnected = host.State() == HostLink::State::Connected;
    std::vector<MenuItem> items;
    items.push_back({.label = "New Shell", .act = [this] { Start(nullptr); }, .keys = "Ctrl+Shift+T", .isEnabled = isConnected});
    if (host.Agents()) {
        size_t place = 0;
        for (const AgentInfo& agent : *host.Agents())
            if (agent.path) items.push_back({.label = "New " + agent.name, .act = [this, agent] { Start(&agent); }, .keys = ++place <= 9 ? "Ctrl+Shift+" + std::to_string(place) : "", .isEnabled = isConnected});
    }
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Add Folder…", .act = [this] { AddFolder(); }, .keys = "Ctrl+Shift+O", .isEnabled = isConnected});
    items.push_back({.label = "Pair Device…", .act = [this] { OpenPanel(Panel::PairDevice); }, .isEnabled = host.IsLocal()});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Settings…", .act = [this] { ShowPlace(Place::Settings, false); }, .keys = "Ctrl+,"});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Close Window", .act = [this] { PostMessageW(window_, WM_CLOSE, 0, 0); }, .keys = "Alt+F4"});
    items.push_back({.label = "Quit " + std::string(channel::kAppName), .act = [this] { Post([this] { Quit(); }); }});
    return items;
}

std::vector<MenuItem> Window::TabMenu() {
    HostModel& host = Host();
    const auto tabs = host.TabsIn(host.Project());
    const SessionInfo* front = host.Selected();
    const std::string id = front ? front->LayoutId() : std::string();
    std::vector<MenuItem> items;
    for (size_t place = 0; place < std::min<size_t>(tabs.size(), 9); ++place)
        items.push_back({.label = tabs[place]->DisplayName(), .act = With(*tabs[place], [this](const SessionInfo& one) { ShowPlace(Place::Sessions, false), Host().Select(one); }), .icon = tabs[place] == front ? icons::kCheck : nullptr, .keys = "Ctrl+Alt+" + std::to_string(place + 1)});
    if (!tabs.empty()) items.push_back(MenuItem::Separator());
    const bool hasOthers = tabs.size() > 1;
    items.push_back({.label = "Next Tab", .act = [this] { Host().SelectBeside(1); }, .keys = "Ctrl+Tab", .isEnabled = hasOthers});
    items.push_back({.label = "Previous Tab", .act = [this] { Host().SelectBeside(-1); }, .keys = "Ctrl+Shift+Tab", .isEnabled = hasOthers});
    items.push_back(MenuItem::Separator());
    const bool isPinned = front && host.IsPinned(*front);
    items.push_back({.label = isPinned ? "Unpin Tab" : "Pin Tab", .act = [this, id, isPinned] { if (const SessionInfo* one = Host().Find(id)) Host().Pin(*one, !isPinned); }, .isEnabled = front != nullptr});
    items.push_back({.label = "Move Tab Left", .act = [this, id] { MoveTabBy(id, -1); }, .keys = "Ctrl+Shift+PgUp", .isEnabled = front && hasOthers});
    items.push_back({.label = "Move Tab Right", .act = [this, id] { MoveTabBy(id, 1); }, .keys = "Ctrl+Shift+PgDn", .isEnabled = front && hasOthers});
    items.push_back(MenuItem::Separator());
    const bool isReading = reader_ && reader_->IsReading();
    items.push_back({.label = "Dictate", .act = [this] { Dictate(); }, .keys = "Win+H", .isEnabled = front != nullptr});
    items.push_back({.label = isReading ? "Stop Reading" : "Read Answer Aloud", .act = [this] { ToggleReading(); }, .keys = "Ctrl+Shift+R", .isEnabled = isReading || !AnswerInFront().empty()});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "End Session", .act = [this, id] { if (const SessionInfo* one = Host().Find(id)) AskToEnd(*one); }, .keys = "Ctrl+Shift+W", .isEnabled = front != nullptr});
    AddCloseItems(items, id);
    return items;
}

void Window::AddCloseItems(std::vector<MenuItem>& items, const std::string& keep) {
    const auto label = [this](const std::string& words, const std::string& kept) {
        const auto those = ThoseToClose(kept);
        const bool asks = std::any_of(those.begin(), those.end(), [](const SessionInfo* one) { return one->IsBusy(); });
        return words + (asks ? "…" : "");
    };
    items.push_back({.label = label("Close Other Tabs", keep), .act = [this, keep] { CloseTabs(keep); }, .isEnabled = !ThoseToClose(keep).empty()});
    items.push_back({.label = label("Close All Tabs", {}), .act = [this] { CloseTabs({}); }, .isEnabled = !ThoseToClose({}).empty()});
}

std::vector<MenuItem> Window::ViewMenu() {
    HostModel& host = Host();
    const auto parts = host.Split().Parts(host.Members());
    const auto has = [&](SplitPart part) { return std::find(parts.begin(), parts.end(), part) != parts.end(); };
    const bool isAtSessions = place_ == Place::Sessions;
    std::vector<MenuItem> items;
    items.push_back({.label = "Bigger Text", .act = [this] { Zoom(1); }, .keys = "Ctrl++"});
    items.push_back({.label = "Smaller Text", .act = [this] { Zoom(-1); }, .keys = "Ctrl+-"});
    items.push_back({.label = "Actual Size", .act = [this] { Zoom(0); }, .keys = "Ctrl+0"});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Find…", .act = [this] { OpenFind(); }, .keys = "Ctrl+Shift+F", .isEnabled = isAtSessions && Front() != nullptr});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Keyboard to the Left", .act = [this] { Host().FocusPart(SplitPart::Main); }, .keys = "Ctrl+Alt+Left", .isEnabled = isAtSessions && parts.size() > 1});
    items.push_back({.label = "Keyboard to the Right", .act = [this] { Host().FocusPart(SplitPart::Right); }, .keys = "Ctrl+Alt+Right", .isEnabled = isAtSessions && has(SplitPart::Right)});
    items.push_back({.label = "Keyboard Below", .act = [this] { Host().FocusPart(SplitPart::Below); }, .keys = "Ctrl+Alt+Down", .isEnabled = isAtSessions && has(SplitPart::Below)});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = looks_.showsFolders ? "Hide Folders" : "Show Folders", .act = [this] { looks_.showsFolders = !looks_.showsFolders, SavePreferences(), Changed(); }, .keys = "Ctrl+Shift+S"});
    items.push_back({.label = isFullScreen_ ? "Leave Full Screen" : "Full Screen", .act = [this] { SetFullScreen(!isFullScreen_); }, .keys = "F11"});
    return items;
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
    case VK_LEFT: if (menu_->bar >= 0) OpenBarMenu(menu_->bar - 1), MenuKey(VK_HOME); break;
    case VK_RIGHT: if (menu_->bar >= 0) OpenBarMenu(menu_->bar + 1), MenuKey(VK_HOME); break;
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
