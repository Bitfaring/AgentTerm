#include <windows.h>

#include <shellapi.h>

#include <algorithm>
#include <cmath>

#include "Channel.h"
#include "Files.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr float kTitleHeight = 48, kPlacesWidth = 46, kTabsHeight = 37;
constexpr Color kWhite = Color::Rgb(0xFFFFFF);

/// Windows' own three buttons are as wide as this.
constexpr float kWindowButton = 46;

struct Mark {
    const wchar_t* sign;
    Color color;
};
Mark MarkOf(const AgentState& state) {
    switch (state.kind) {
    case AgentState::Kind::Working: return {icons::kWorking, theme::kBlue};
    case AgentState::Kind::Permission: return {icons::kNeedsLeave, theme::kOrange};
    case AgentState::Kind::Asking: return {icons::kAsks, theme::kOrange};
    case AgentState::Kind::Done: break;
    }
    return {icons::kDone, theme::kGreen};
}

bool HasMark(const SessionInfo& session) { return session.state || session.stateNote; }

}

void Window::Draw() {
    hits_.clear();
    controls_.clear();
    askedOver_.clear();
    placed_.clear();
    covers_.clear();
    findBar_ = {};
    panes_.clear();
    tabPlaces_.clear(), rowPlaces_.clear(), folderPlaces_.clear();
    hitClip_.reset();
    defaultAct_ = nullptr;
    movesIn_.reset();
    ++pictures_;
    canvas_->Begin(theme::kTerminal);
    Rect area = Whole();
    titleBar_ = maximizeButton_ = sideEdge_ = acrossEdge_ = downEdge_ = splitArea_ = stripArea_ = listArea_ = settingsArea_ = noticesArea_ = {};
    titleBar_ = area.CutTop(Px(kTitleHeight));
    DrawTitleBar(titleBar_);
    DrawPlaces(area.CutLeft(Px(kPlacesWidth)));
    if (looks_.showsFolders) {
        // Never more than leaves the terminal the larger part.
        const float width = std::min(Px(float(looks_.foldersWidth)), area.w * 0.45f);
        listArea_ = area.CutLeft(width);
        place_ == Place::Settings ? DrawSettingsList(listArea_) : DrawFolders(listArea_);
        sideEdge_ = {listArea_.Right() - Px(4), listArea_.y, Px(8), listArea_.h};
    }
    HostModel& host = Host();
    DrawBanners(area);
    if (place_ == Place::Settings) {
        host.SetOnShow({});
        DrawSettings(area);
    } else if (host.State() != HostLink::State::Connected && (host.Sessions().empty() || host.State() == HostLink::State::Refused)) {
        DrawAway(area);
    } else {
        if (!host.Members().empty()) {
            stripArea_ = area.CutTop(Px(kTabsHeight));
            DrawTabs(stripArea_);
        }
        host.Selected() ? DrawPanes(area) : DrawWelcome(area);
    }
    if (target_ && drag_ != Drag::None) {
        if (target_->part) canvas_->Fill(target_->mark, theme::kAccent.Faded(0.18f)), canvas_->Outline(target_->mark, 0, Px(2), theme::kAccent);
        else canvas_->Round(target_->mark, Px(1.25f), theme::kAccent);
    }
    DrawNotices(area);
    if (panel_ != Panel::None) DrawPanel();
    if (popover_) DrawPopover();
    if (question_) DrawQuestion();
    if (!failure_.empty()) DrawFailure();
    if (menu_) DrawMenu();
    DrawTip();
    std::erase_if(motions_, [this](const auto& one) { return one.second.drawn != pictures_; });
    if (movesIn_) SetTimer(window_, kMotionTimer, *movesIn_, nullptr);
    HideFields();
    accessible_->Drawn();
    TellFocus();
    KeepBlinking();
    if (host.HasSizesToTell() && !std::exchange(isSizeTimed_, true)) SetTimer(window_, kSizeTimer, kSizeStays, nullptr);
}

void Window::DrawStateMark(const SessionInfo& session, const Rect& at, float size, Color ground) {
    if (session.state) {
        const Mark mark = MarkOf(*session.state);
        Sign(mark.sign, at, size, mark.color, ground);
        AddHit({.area = at, .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }), .tip = session.state->Help()});
    } else if (session.stateNote) {
        Sign(icons::kNote, at, size, theme::kDim, ground);
        AddHit({.area = at, .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }), .tip = *session.stateNote});
    }
}

const wchar_t* Window::SizedElsewhere(const SessionInfo& session) {
    const OpenTerminal* open = Host().ShownIn(session.LayoutId());
    return open && !open->isDriver ? icons::Device(open->by ? open->by->kind : std::nullopt) : nullptr;
}

std::function<void()> Window::With(const SessionInfo& session, std::function<void(const SessionInfo&)> act) {
    return [this, id = session.LayoutId(), act = std::move(act)] {
        if (const SessionInfo* one = Host().Find(id)) act(*one);
    };
}

// ---- The bars

void Window::DrawTitleBar(Rect bar) {
    canvas_->Fill(bar, theme::kBar);
    canvas_->Fill({bar.x, bar.Bottom() - 1, bar.w, 1}, Color::Argb(0x66000000));
    const auto windowButton = [&](const wchar_t* icon, const char* name, Color over, std::function<void()> act) {
        const Rect at = bar.CutRight(Px(kWindowButton));
        const bool isOver = IsPointerIn(at);
        if (isOver) canvas_->Fill(at, IsPressed(at) ? over.Faded(0.7f) : over);
        Sign(icon, at, 10, isOver ? kWhite : theme::kDim);
        if (act) AddHit({.area = at, .act = std::move(act), .role = Role::Button, .name = name});
        return at;
    };
    windowButton(icons::kWindowClose, "Close", theme::kClose, [this] { PostMessageW(window_, WM_CLOSE, 0, 0); });
    if (isFullScreen_) windowButton(icons::kRestore, "Leave Full Screen", Color::White(0.1f), [this] { SetFullScreen(false); });
    else maximizeButton_ = windowButton(IsZoomed(window_) ? icons::kRestore : icons::kMaximize, "Maximize", Color::White(0.1f), nullptr);
    windowButton(icons::kMinimize, "Minimize", Color::White(0.1f), [this] { ShowWindow(window_, SW_MINIMIZE); });

    HostModel& host = Host();
    const bool isConnected = host.State() == HostLink::State::Connected;
    const std::string where = host.SelectedFolder() ? LastPart(*host.SelectedFolder()) : std::string("your home folder");
    ButtonWords computer{.label = host.IsLocal() ? "This PC" : host.Name(), .icon = host.IsLocal() ? icons::kComputer : icons::kLaptop, .tip = "Use this PC, or another computer this one is paired with", .hasMenu = true};
    ButtonWords pair{.label = "Pair Device", .icon = icons::kQr, .tip = "Pair an iPhone or another computer to use this PC's sessions from it"};
    struct One {
        ButtonWords words;
        std::function<void()> act;
    };
    std::vector<One> launch;
    if (host.Agents())
        for (const AgentInfo& agent : *host.Agents()) {
            const auto look = icons::Agent(agent.id);
            const auto find = [this, id = agent.id](auto act) {
                return [this, id, act] {
                    if (Host().Agents())
                        for (const AgentInfo& one : *Host().Agents())
                            if (one.id == id) return act(one);
                };
            };
            if (agent.path) launch.push_back({{.label = agent.name, .icon = look.icon, .iconColor = look.color, .tip = "Start " + agent.name + " in " + where}, find([this](const AgentInfo& one) { Start(&one); })});
            else launch.push_back({{.icon = look.icon, .iconColor = look.color, .tip = agent.name + " is not installed on " + ComputerName() + ". Click to see how to install it.", .isMissing = true}, find([this](const AgentInfo& one) { installing_ = one.id, OpenPanel(Panel::Install); })});
        }
    launch.push_back({{.label = "Shell", .icon = icons::kTerminal, .iconColor = theme::kShell, .tip = "Start a shell in " + where + " (Ctrl+Shift+T)"}, [this] { Start(nullptr); }});
    const float gap = Px(6), wide = Px(21);
    const auto total = [&] {
        float width = ButtonWidth(computer, Size::Bar) + wide - gap;
        for (const One& one : launch) width += ButtonWidth(one.words, Size::Bar) + gap;
        return host.IsLocal() ? width + wide + ButtonWidth(pair, Size::Bar) : width;
    };
    // Narrow, the signs say it; the words are in the tips.
    const float menus = Px(48), most = bar.w - menus - Px(12);
    if (total() > most)
        for (One& one : launch) one.words.label.clear();
    if (total() > most) pair.label.clear();
    const float width = total(), height = ButtonHeight(Size::Bar), y = std::round(bar.y + (bar.h - height) / 2);
    // In the middle of the window, or of what is left of it.
    float x = std::round(std::max(bar.x + menus, std::min((bar.x + bar.w + Px(kWindowButton * 3)) / 2 - width / 2, bar.Right() - width - Px(12))));
    DrawMenus(bar, x - bar.x);
    const auto place = [&](const ButtonWords& words, float after) {
        const Rect at{x, y, ButtonWidth(words, Size::Bar), height};
        x += at.w + after;
        return at;
    };
    const auto divide = [&] { canvas_->Fill({std::round(x - wide / 2), std::round(y + (height - Px(16)) / 2), 1, Px(16)}, theme::kHairline); };
    const Rect first = place(computer, wide);
    Button(first, computer, host.IsLocal() ? Look::Main : Look::Away, [this, first] { ComputerMenu(first); }, true, Size::Bar);
    divide();
    for (size_t index = 0; index < launch.size(); ++index) Button(place(launch[index].words, index + 1 == launch.size() ? wide : gap), launch[index].words, Look::Raised, launch[index].act, isConnected, Size::Bar);
    if (!host.IsLocal()) return;
    divide();
    Button(place(pair, 0), pair, Look::Main, [this] { OpenPanel(Panel::PairDevice); }, true, Size::Bar);
}

void Window::DrawPlaces(Rect strip) {
    canvas_->Fill(strip, theme::kPlaces);
    canvas_->Fill({strip.Right() - 1, strip.y, 1, strip.h}, theme::kHairline);
    strip = {strip.x, strip.y + Px(8), strip.w - 1, strip.h - Px(16)};
    const auto item = [&](const Rect& at, const wchar_t* sign, Place place, const std::string& title, const std::string& keys, const std::string& list) {
        const bool isChosen = place_ == place;
        if (isChosen) canvas_->Fill({at.x, at.y, Px(2), at.h}, theme::kAccent);
        Sign(sign, at, 17, isChosen ? theme::kText : IsOver(at) ? theme::kText.Faded(0.85f) : theme::kDim);
        AddHit({.area = at, .act = [this, place] { ShowPlace(place, true); }, .tip = isChosen ? (looks_.showsFolders ? "Hide the list of " : "Show the list of ") + list : title + keys, .role = Role::Tab, .name = title, .isOn = isChosen});
    };
    item(strip.CutTop(Px(40)), icons::kTerminal, Place::Sessions, "Sessions", "", "Sessions");
    item(strip.CutBottom(Px(40)), icons::kSettings, Place::Settings, "Settings", " (Ctrl+,)", "Settings");
}

// ---- The list of folders

void Window::DrawFolders(Rect side) {
    canvas_->Fill(side, theme::kPanel);
    HostModel& host = Host();
    Rect head = side.CutTop(Px(36));
    IconButton(Rect{head.Right() - Px(34), head.y + Px(8), Px(24), Px(22)}, icons::kAdd, 12, "Add a folder", [this] { AddFolder(); });
    canvas_->Text("FOLDERS", {head.x + Px(14), head.y + Px(6), head.w - Px(50), Px(24)}, Style(11).Strong(), theme::kDim);

    canvas_->Clip(side);
    hitClip_ = side;
    Rect at = side.Inset(Px(8), 0);
    at.y -= foldersScroll_;
    const float start = at.y;
    at.CutTop(Px(2));
    const auto others = host.TabsIn({});
    if (host.Folders().empty() && others.empty() && host.State() == HostLink::State::Connected) {
        Rect text = at.Inset(Px(6), 0);
        Label(text, "No folders yet.\nAdd one to keep its agents together.", Style(12).Wrapped(), theme::kDim, Px(8));
        at.CutTop(text.y - at.y);
    }
    for (const std::string& folder : host.Folders()) {
        const float from = at.y;
        at.CutTop(Px(4));
        DrawFolderRow(folder, at);
        for (const SessionInfo* session : host.TabsIn(folder)) DrawSessionRow(*session, at, false);
        folderPlaces_.emplace_back(folder, Rect{at.x, from, at.w, at.y - from});
    }
    if (!others.empty()) {
        at.CutTop(Px(14));
        canvas_->Text("OTHER", at.CutTop(Px(16)).Inset(Px(6), 0), Style(11).Strong(), theme::kDim);
        at.CutTop(Px(4));
        for (const SessionInfo* session : others) DrawSessionRow(*session, at, true);
    }
    at.CutTop(Px(8));
    foldersOverflow_ = std::max(0.0f, at.y - start - side.h);
    if (foldersScroll_ > foldersOverflow_) foldersScroll_ = foldersOverflow_, Post([this] { Changed(); });
    canvas_->Unclip();
    hitClip_.reset();
    ScrollBar(side, foldersScroll_, foldersOverflow_);
}

void Window::DrawFolderRow(const std::string& folder, Rect& at) {
    HostModel& host = Host();
    const Rect row = at.CutTop(Px(28));
    at.CutTop(Px(2));
    const bool isOver = IsOver(row);
    if (host.PickedFolder() == folder) canvas_->Round(row, Px(7), theme::kChosen);
    else if (isOver) canvas_->Round(row, Px(7), theme::kHover);
    AddHit({.area = row, .act = [this, folder] { Host().SelectFolder(folder); }, .menu = [this, folder](Point point) { FolderMenu(folder, point); }, .tip = folder, .folder = folder, .role = Role::Item, .name = LastPart(folder) + ", folder", .isOn = host.PickedFolder() == folder});
    Rect inside = row.Inset(Px(6), 0);
    Sign(icons::kFolder, inside.CutLeft(Px(16)), 13, host.SelectedFolder() == folder ? theme::kAccent : theme::kDim);
    inside.CutLeft(Px(7));
    if (isOver) {
        const Rect close = inside.CutRight(Px(18));
        IconButton({close.x, std::round(close.Center().y - Px(9)), Px(18), Px(18)}, icons::kClose, 9, "Remove from List", [this, folder] { Host().RemoveFolder(folder); });
    }
    size_t waiting = 0;
    for (const SessionInfo* session : host.TabsIn(folder)) waiting += session->state && session->state->IsWaiting();
    if (waiting > 0) {
        const Rect mark = inside.CutRight(Px(18));
        Sign(icons::kNeedsLeave, mark, 12, theme::kOrange);
        AddHit({.area = mark, .act = [this, folder] { Host().SelectFolder(folder); }, .tip = waiting == 1 ? "A session waits for you" : std::to_string(waiting) + " sessions wait for you"});
    }
    canvas_->Text(CutMiddle(LastPart(folder), Style(13).Medium(), inside.w), inside, Style(13).Medium(), theme::kText);
}

void Window::DrawSessionRow(const SessionInfo& session, Rect& at, bool isLoose) {
    HostModel& host = Host();
    const Rect row = at.CutTop(Px(isLoose ? 42.0f : 27.0f));
    at.CutTop(Px(2));
    const std::string id = session.LayoutId();
    rowPlaces_.emplace_back(id, row);
    const bool isChosen = host.PickedFolder().empty() && host.Selected() == &session, isOver = IsOver(row);
    if (isChosen) canvas_->Round(row, Px(7), theme::kChosen);
    else if (isOver) canvas_->Round(row, Px(7), theme::kHover);
    AddHit({.area = row,
        .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }),
        .menu = [this, id](Point point) { if (const SessionInfo* one = Host().Find(id)) SessionMenu(*one, point, false); },
        .tip = session.summary ? session.title + ": " + *session.summary : session.title,
        .tab = id,
        .role = Role::Item,
        .name = session.DisplayName() + ", session" + (session.state ? ", " + session.state->Help() : ""),
        .isOn = isChosen});
    Rect inside{row.x + Px(isLoose ? 8.0f : 24.0f), row.y, row.w - Px(isLoose ? 16.0f : 32.0f), row.h};
    const auto look = icons::Agent(session.AgentId());
    Sign(look.icon, inside.CutLeft(Px(14)), 11.5f, look.color);
    inside.CutLeft(Px(7));
    if (isOver) {
        const Rect close = inside.CutRight(Px(18));
        IconButton({close.x, std::round(close.Center().y - Px(9)), Px(18), Px(18)}, icons::kClose, 9, "End this session", With(session, [this](const SessionInfo& one) { AskToEnd(one); }));
    }
    if (const wchar_t* sign = SizedElsewhere(session)) {
        const OpenTerminal* open = host.ShownIn(id);
        const Rect mark = inside.CutRight(Px(17));
        Sign(sign, mark, 11, theme::kDim);
        AddHit({.area = mark, .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }), .tip = "Sized for " + (open->by ? open->by->name : std::string("another device"))});
    }
    if (HasMark(session)) DrawStateMark(session, inside.CutRight(Px(17)), 12, theme::kPanel);
    if (isLoose) {
        const Rect name = inside.CutTop(Px(24));
        canvas_->Text(session.DisplayName(), {name.x, name.y + Px(3), name.w, name.h - Px(3)}, Style(12.5f), theme::kText);
        canvas_->Text(CutStart(ShortPath(session.cwd, host.IsLocal() ? HomeDirectory() : std::string()), Style(10.5f), inside.w), {inside.x, inside.y, inside.w, Px(14)}, Style(10.5f), theme::kDim);
    } else {
        canvas_->Text(session.DisplayName(), inside, Style(12.5f), theme::kText);
    }
}

// ---- The strip of tabs

void Window::DrawTabs(Rect strip) {
    canvas_->Fill(strip, theme::kPanel);
    canvas_->Fill({strip.x, strip.Bottom() - 1, strip.w, 1}, theme::kHairline);
    strip.h -= 1;
    DrawSplitToggles(strip.CutRight(Px(114)));
    HostModel& host = Host();
    const auto tabs = host.TabsIn(host.Project());
    const Rect room = strip.Inset(Px(8), 0);
    const float gap = Px(4), height = Px(27);
    canvas_->Clip(strip);
    hitClip_ = strip;
    Rect at{room.x - tabsScroll_, std::round(room.y + (room.h - height) / 2), 0, height};
    const float start = at.x;
    for (size_t place = 0; place < tabs.size(); ++place) {
        const SessionInfo& session = *tabs[place];
        const bool isShown = host.Split().PartShowing(session.LayoutId(), host.Members()).has_value();
        const float name = std::min(Px(190), canvas_->Measure(session.DisplayName(), isShown ? Style(12).Medium() : Style(12)).x + 1);
        at.w = std::ceil(Px(10) + Px(12) + Px(6) + name + (HasMark(session) ? Px(17) : 0) + (SizedElsewhere(session) ? Px(16) : 0) + Px(6) + Px(place < 9 && !host.IsPinned(session) ? 48.0f : 22.0f) + Px(6));
        // One that comes to another place slides there.
        constexpr float kSlides = 150;
        const float slid = Eased("tab " + session.LayoutId(), at.x - start, at.x - start, kSlides);
        tabPlaces_.emplace_back(session.LayoutId(), at);
        DrawTab(session, {start + slid, at.y, at.w, at.h}, place);
        at.x = at.Right() + gap;
    }
    const float used = at.x - gap - start;
    tabsOverflow_ = std::max(0.0f, used - room.w);
    float scroll = std::clamp(tabsScroll_, 0.0f, tabsOverflow_);
    // Another one in front is brought into sight.
    const std::string front = host.Selected() ? host.Selected()->LayoutId() : std::string();
    if (front != tabInSight_) {
        tabInSight_ = front;
        for (const auto& [id, tab] : tabPlaces_)
            if (id == front) scroll = std::clamp(scroll, tab.Right() - start - room.w, std::max(tab.x - start, tab.Right() - start - room.w));
        scroll = std::clamp(scroll, 0.0f, tabsOverflow_);
    }
    if (scroll != tabsScroll_) tabsScroll_ = scroll, Post([this] { Changed(); });
    canvas_->Unclip();
    hitClip_.reset();
}

void Window::DrawTab(const SessionInfo& session, const Rect& at, size_t place) {
    HostModel& host = Host();
    const std::string id = session.LayoutId();
    const auto members = host.Members();
    const bool isShown = host.Split().PartShowing(id, members).has_value(), isFront = host.Selected() == &session, isOver = IsOver(at);
    if (isShown || (drag_ == Drag::Tab && dragged_ == id && isDragMoved_)) canvas_->Round(at, Px(7), theme::kChosenTab);
    else if (isOver) canvas_->Round(at, Px(7), theme::kHover);
    if (isFront && host.Split().Parts(members).size() > 1) canvas_->Round({at.x + Px(6), at.Bottom() - Px(1.5f), at.w - Px(12), Px(1.5f)}, Px(0.75f), theme::kAccent.Faded(0.7f));
    AddHit({.area = at,
        .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }),
        .menu = [this, id](Point point) { if (const SessionInfo* one = Host().Find(id)) SessionMenu(*one, point, true); },
        .tip = (session.summary ? session.title + ": " + *session.summary : session.title) + "\n" + ShortPath(session.cwd, host.IsLocal() ? HomeDirectory() : std::string()),
        .tab = id,
        .role = Role::Tab,
        .name = session.DisplayName() + (session.state ? ", " + session.state->Help() : ""),
        .isOn = isFront});
    Rect inside{at.x + Px(10), at.y, at.w - Px(16), at.h};
    const auto look = icons::Agent(session.AgentId());
    Sign(look.icon, inside.CutLeft(Px(12)), 11.5f, look.color);
    inside.CutLeft(Px(6));
    const bool isPinned = host.IsPinned(session);
    const Rect end = inside.CutRight(Px(place < 9 && !isPinned ? 48.0f : 22.0f));
    inside.CutRight(Px(6));
    // A pinned one is not ended by a slip.
    if (isOver && !isPinned) IconButton({end.Right() - Px(20), std::round(end.Center().y - Px(9)), Px(18), Px(18)}, icons::kClose, 9, "End this session", With(session, [this](const SessionInfo& one) { AskToEnd(one); }));
    else if (isPinned) {
        Sign(icons::kPin, end, 9.5f, theme::kFaint);
        AddHit({.area = end, .act = With(session, [this](const SessionInfo& one) { Host().Select(one); }), .tip = "Pinned. Closing many tabs at once leaves it open.", .tab = id});
    }
    else if (place < 9) canvas_->Text("Ctrl+Alt+" + std::to_string(place + 1), end.Inset(-Px(2), 0), Style(9).Aligned(Align::End), theme::kFaint);
    if (const wchar_t* sign = SizedElsewhere(session)) Sign(sign, inside.CutRight(Px(16)), 10, theme::kDim);
    if (HasMark(session)) DrawStateMark(session, inside.CutRight(Px(17)), 11, theme::kPanel);
    canvas_->Text(session.DisplayName(), inside, isShown ? Style(12).Medium() : Style(12), isShown ? theme::kText : theme::kDim);
}

void Window::DrawSplitToggles(Rect at) {
    HostModel& host = Host();
    at.CutRight(Px(8));
    const auto toggle = [&](SplitPart part, const wchar_t* sign, const std::string& hide, const std::string& show) {
        const bool isOn = host.Split().Has(part, host.Members());
        const Rect button = at.CutRight(Px(24));
        at.CutRight(Px(2));
        IconButton({button.x, std::round(button.Center().y - Px(11)), button.w, Px(22)}, sign, 13, isOn ? hide : show, [this, part] { Host().TogglePart(part); }, isOn ? theme::kAccent : theme::kDim);
    };
    toggle(SplitPart::Below, icons::kSplitBelow, "Hide the tab below. It keeps running, in the strip.", "Show a tab below");
    toggle(SplitPart::Right, icons::kSplitRight, "Hide the tab on the right. It keeps running, in the strip.", "Show a tab on the right");
    const auto button = [&](const wchar_t* sign, const std::string& tip, std::function<void()> act, Color color) {
        const Rect place = at.CutRight(Px(24));
        at.CutRight(Px(2));
        IconButton({place.x, std::round(place.Center().y - Px(11)), place.w, Px(22)}, sign, 13, tip, std::move(act), color);
    };
    StopReadingOfAnother();
    if (reader_ && reader_->IsReading()) button(icons::kStop, "Stop Reading (Ctrl+Shift+R)", [this] { ToggleReading(); }, theme::kAccent);
    else if (!AnswerInFront().empty()) button(icons::kSpeaker, "Read Answer Aloud (Ctrl+Shift+R)", [this] { ToggleReading(); }, theme::kDim);
    else button(icons::kSpeaker, "The agent's last answer is known once it is done", [] {}, theme::kFaint);
    button(icons::kMicrophone, "Dictate into the terminal, with Windows' voice typing (Windows+H)", [this] { Dictate(); }, theme::kDim);
}

void Window::DrawBanners(Rect& area) {
    HostModel& host = Host();
    const auto banner = [&](const wchar_t* sign, const std::string& headline, const std::string& details, Color color, const std::string& action, const std::string& tip, std::function<void()> act) {
        const ButtonWords words{.label = action, .tip = tip};
        const TextStyle title = Style(12).Medium().Wrapped(), text = Style(11).Wrapped();
        const float room = area.w - Px(12 + 14 + 10 + 12 + 8) - (action.empty() ? 0 : ButtonWidth(words, Size::Small));
        const float titleHeight = canvas_->Measure(headline, title, room).y, textHeight = details.empty() ? 0 : canvas_->Measure(details, text, room).y + Px(2);
        const Rect at = area.CutTop(titleHeight + textHeight + Px(16));
        canvas_->Fill(at, theme::kTerminal);
        canvas_->Fill(at, color.Faded(0.12f));
        Rect inside = at.Inset(Px(12), 0);
        Sign(sign, inside.CutLeft(Px(14)), 14, color, Color::Rgb(0x2A241B));
        inside.CutLeft(Px(10));
        if (!action.empty()) ButtonIn(inside, words, Look::Raised, std::move(act), true, Size::Small);
        canvas_->Text(headline, {inside.x, at.y + Px(8), room, titleHeight}, title, theme::kText);
        if (!details.empty()) canvas_->Text(details, {inside.x, at.y + Px(10) + titleHeight, room, textHeight}, text, theme::kDim);
    };
    if (const auto& other = host.OtherHost()) {
        banner(icons::kWarning, other->title, other->detail, theme::kYellow, other->action, {}, [this] {
            const size_t count = Host().Sessions().size();
            const bool isOtherCopy = Host().OtherHost() && Host().OtherHost()->isOtherCopy;
            question_ = Question{count > 0 ? "Restart the host and end " + std::to_string(count) + (count == 1 ? " session?" : " sessions?") : isOtherCopy ? "Restart the host with this app's own?" : "Restart the host?",
                std::string(isOtherCopy ? "The other host" : "The running host") + " is stopped and this app's own is started. Whatever runs in its sessions stops.", "Restart Host", [this] { Host().RestartHost(); }};
            Changed();
        });
    }
    for (const PartFailure& failure : host.Failures())
        banner(icons::kAlert, failure.Headline(host.IsLocal() ? std::nullopt : std::optional(host.Name())), failure.Details(), theme::kOrange, "Dismiss", "Seen: no longer shown here or on the other devices", [this, id = failure.id] { Host().DismissFailure(id); });
    if (host.State() == HostLink::State::Away && !host.Sessions().empty())
        banner(icons::kWarning, "The connection to " + host.Name() + " was lost.", "It is tried again by itself.", theme::kYellow, "Try Now", {}, [this] { Host().TryAgain(); });
}

// ---- Nothing in front

void Window::DrawWelcome(const Rect& area) {
    HostModel& host = Host();
    canvas_->Fill(area, theme::kTerminal);
    const bool hasFolder = host.SelectedFolder().has_value(), isConnected = host.State() == HostLink::State::Connected;
    std::vector<std::pair<ButtonWords, std::function<void()>>> buttons;
    if (host.Agents())
        for (const AgentInfo& agent : *host.Agents()) {
            const auto look = icons::Agent(agent.id);
            if (agent.path)
                buttons.push_back({{.label = agent.name, .icon = look.icon, .iconColor = look.color}, [this, id = agent.id] {
                    if (Host().Agents())
                        for (const AgentInfo& one : *Host().Agents())
                            if (one.id == id) return Start(&one);
                }});
        }
    const bool hasNoAgent = host.Agents() && buttons.empty();
    buttons.push_back({{.label = "Shell", .icon = icons::kTerminal, .iconColor = theme::kShell}, [this] { Start(nullptr); }});
    const auto draw = [&](Rect& at) {
        const Rect sign = at.CutTop(Px(40));
        Sign(icons::kTerminal, sign, 44, theme::kDim);
        at.CutTop(Px(22));
        Label(at, hasFolder ? LastPart(*host.SelectedFolder()) : std::string("AgentTerm"), Style(22).Strong().Wrapped().Aligned(Align::Middle), theme::kText, Px(6));
        Label(at, hasFolder ? "Start an agent in this folder." : "Add a project folder, then start an agent in it.", Style(13).Wrapped().Aligned(Align::Middle), theme::kDim, Px(22));
        if (!hasFolder) {
            const ButtonWords add{.label = "Add Folder…"};
            const float width = ButtonWidth(add, Size::Large);
            const auto act = [this] { AddFolder(); };
            Button({std::round(at.Center().x - width / 2), at.y, width, ButtonHeight(Size::Large)}, add, Look::Main, act, isConnected, Size::Large);
            if (isConnected) defaultAct_ = act;
            at.CutTop(ButtonHeight(Size::Large) + Px(22));
        }
        // In rows: in a narrow window they do not all fit in one.
        const float gap = Px(10), height = ButtonHeight(Size::Large);
        for (size_t first = 0; first < buttons.size();) {
            float width = ButtonWidth(buttons[first].first, Size::Large);
            size_t last = first + 1;
            for (; last < buttons.size() && width + gap + ButtonWidth(buttons[last].first, Size::Large) <= at.w; ++last) width += gap + ButtonWidth(buttons[last].first, Size::Large);
            const Rect row = at.CutTop(height);
            float x = std::round(row.Center().x - width / 2);
            for (; first < last; ++first) {
                const Rect one{x, row.y, ButtonWidth(buttons[first].first, Size::Large), height};
                Button(one, buttons[first].first, Look::Raised, buttons[first].second, isConnected, Size::Large);
                x += one.w + gap;
            }
            if (first < buttons.size()) at.CutTop(gap);
        }
        if (!hasNoAgent) return;
        at.CutTop(Px(22));
        Label(at, "No agent CLI was found on " + ComputerName() + ".", Style(12).Wrapped().Aligned(Align::Middle), theme::kDim, Px(6));
        const ButtonWords again{.label = "Check Again"};
        const float width = ButtonWidth(again, Size::Small);
        Button({std::round(at.Center().x - width / 2), at.y, width, ButtonHeight(Size::Small)}, again, Look::Raised, [this] { Host().RefreshAgents(), Changed(); }, !host.IsLookingForAgents(), Size::Small);
        at.CutTop(ButtonHeight(Size::Small));
    };
    const float width = std::max(Px(200), area.w - Px(80)), height = HeightOf(width, draw);
    Rect at{std::round(area.Center().x - width / 2), std::round(area.y + std::max(Px(20), (area.h - height) / 2)), width, height};
    canvas_->Clip(area);
    draw(at);
    canvas_->Unclip();
}

void Window::DrawAway(const Rect& area) {
    HostModel& host = Host();
    canvas_->Fill(area, theme::kTerminal);
    const bool isRefused = host.State() == HostLink::State::Refused, isStarting = !isRefused && host.Reason().empty();
    const auto draw = [&](Rect& at) {
        if (isStarting) {
            Spinner(at.CutTop(Px(18)).Center(), 18);
            at.CutTop(Px(12));
            return Label(at, host.IsLocal() ? "Starting the AgentTerm host…" : "Connecting to " + host.Name() + "…", Style(13).Wrapped().Aligned(Align::Middle), theme::kDim);
        }
        Sign(icons::kUnreachable, at.CutTop(Px(36)), 32, theme::kDim);
        at.CutTop(Px(12));
        Label(at, host.IsLocal() && keeper_.KeepsDying() ? std::string("The AgentTerm host keeps stopping") : "Can't reach " + (host.IsLocal() ? std::string("the AgentTerm host") : host.Name()), Style(13).Strong().Wrapped().Aligned(Align::Middle), theme::kText, Px(12));
        if (!host.Reason().empty()) Label(at, host.Reason(), Style(12).Wrapped().Aligned(Align::Middle), theme::kDim, Px(12));
        if (!isRefused && !host.IsLocal()) Label(at, host.Advice(), Style(12).Wrapped().Aligned(Align::Middle), theme::kDim, Px(12));
        const auto button = [&](const std::string& label, std::function<void()> act) {
            const ButtonWords words{.label = label};
            const float width = ButtonWidth(words);
            Button({std::round(at.Center().x - width / 2), at.y, width, ButtonHeight(Size::Usual)}, words, Look::Raised, std::move(act));
            at.CutTop(ButtonHeight(Size::Usual) + Px(12));
        };
        button("Try Again", [this] { Host().TryAgain(); });
        if (host.IsLocal()) return;
        button("Pair Again…", [this] { OpenPanel(Panel::PairComputer); });
        button("Use This PC", [this] { ShowComputer({}); });
    };
    const float width = std::min(Px(520), area.w - Px(40)), height = HeightOf(width, draw);
    Rect at{std::round(area.Center().x - width / 2), std::round(area.y + std::max(Px(20), (area.h - height) / 2)), width, height};
    draw(at);
}

// ---- Menus

void Window::MoveTabBy(const std::string& id, int by) {
    const auto members = Host().Members();
    const auto at = std::find(members.begin(), members.end(), id) - members.begin();
    const auto to = at + by;
    if (size_t(at) >= members.size() || to < 0 || size_t(to) >= members.size()) return;
    // After the next, not before the one behind that: which may be another kind, pinned or not.
    by > 0 ? Host().MoveTabAfter(id, members[size_t(to)]) : Host().MoveTab(id, members[size_t(to)]);
}

void Window::SessionMenu(const SessionInfo& session, Point at, bool isTab) {
    HostModel& host = Host();
    const std::string id = session.LayoutId();
    const auto tabs = host.TabsIn(host.Project());
    std::vector<std::string> members;
    for (const auto& [row, place] : isTab ? tabPlaces_ : rowPlaces_)
        if (const SessionInfo* one = host.Find(row); one && SameIgnoringCase(one->cwd, session.cwd)) members.push_back(row);
    const size_t place = size_t(std::find(members.begin(), members.end(), id) - members.begin());
    const bool isPinned = host.IsPinned(session);
    std::vector<MenuItem> items;
    const auto move = [this, id, members, place](int by) {
        return [this, id, members, place, by] {
            const size_t to = place + size_t(by);
            if (to >= members.size()) return;
            by > 0 ? Host().MoveTabAfter(id, members[to]) : Host().MoveTab(id, members[to]);
        };
    };
    const MenuItem pin{.label = std::string(isPinned ? "Unpin" : "Pin") + (isTab ? " Tab" : ""), .act = With(session, [this, isPinned](const SessionInfo& one) { Host().Pin(one, !isPinned); })};
    if (isTab) items.push_back(pin), items.push_back(MenuItem::Separator());
    items.push_back({.label = isTab ? "Move Left" : "Move Up", .act = move(-1), .keys = isTab ? "Ctrl+Shift+PgUp" : "", .isEnabled = place > 0});
    items.push_back({.label = isTab ? "Move Right" : "Move Down", .act = move(1), .keys = isTab ? "Ctrl+Shift+PgDn" : "", .isEnabled = place + 1 < members.size()});
    if (!isTab) items.push_back(MenuItem::Separator()), items.push_back(pin);
    items.push_back(MenuItem::Separator());
    if (isTab) {
        const auto shown = host.Split().PartShowing(id, host.Members());
        for (const auto& [label, part] : {std::pair("Show on the Left", SplitPart::Main), std::pair("Show on the Right", SplitPart::Right), std::pair("Show Below", SplitPart::Below)})
            items.push_back({.label = label, .act = [this, id, part = part] { Host().ShowIn(id, part); }, .isEnabled = shown != part});
        items.push_back(MenuItem::Separator());
    }
    items.push_back({.label = "End Session", .act = With(session, [this](const SessionInfo& one) { AskToEnd(one); }), .keys = host.Selected() == &session ? "Ctrl+Shift+W" : ""});
    if (isTab) {
        AddCloseItems(items, id);
    }
    OpenMenu({at.x, at.y, 0, 0}, std::move(items), Px(230));
}

std::vector<const SessionInfo*> Window::ThoseToClose(const std::string& keep) {
    auto those = Host().TabsIn(Host().Project());
    std::erase_if(those, [&](const SessionInfo* one) { return one->LayoutId() == keep || Host().IsPinned(*one); });
    return those;
}

void Window::CloseTabs(const std::string& keep) {
    const auto those = ThoseToClose(keep);
    if (those.empty()) return;
    std::vector<std::string> ids;
    for (const SessionInfo* one : those) ids.push_back(one->LayoutId());
    const auto end = [this, ids, keep] {
        // The one that stays comes to the front first, and not whichever was beside those that go.
        if (const SessionInfo* one = Host().Find(keep)) Host().Select(*one);
        for (const std::string& id : ids)
            if (const SessionInfo* one = Host().Find(id)) Host().End(*one);
    };
    if (std::none_of(those.begin(), those.end(), [](const SessionInfo* one) { return one->IsBusy(); })) return end();
    question_ = Question{"End " + std::to_string(those.size()) + (those.size() == 1 ? " session" : " sessions") + " and close every " + (keep.empty() ? "tab?" : "other tab?"), "What is running in the terminals stops.", "End Sessions and Close", end};
    Changed();
}

void Window::FolderMenu(const std::string& path, Point at) {
    const auto& folders = Host().Folders();
    const size_t place = size_t(std::find(folders.begin(), folders.end(), path) - folders.begin());
    if (place >= folders.size()) return;
    std::vector<MenuItem> items;
    if (Host().IsLocal()) {
        items.push_back({.label = "Show in Explorer", .act = [this, path] { ShellExecuteW(window_, L"open", ToPath(path).c_str(), nullptr, nullptr, SW_SHOWNORMAL); }});
        items.push_back(MenuItem::Separator());
    }
    items.push_back({.label = "Move Up", .act = [this, path, before = place > 0 ? folders[place - 1] : std::string()] { Host().MoveFolder(path, before); }, .isEnabled = place > 0});
    std::optional<std::string> after;
    if (place + 2 < folders.size()) after = folders[place + 2];
    items.push_back({.label = "Move Down", .act = [this, path, after] { Host().MoveFolder(path, after); }, .isEnabled = place + 1 < folders.size()});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "Remove from List", .act = [this, path] { Host().RemoveFolder(path); }});
    OpenMenu({at.x, at.y, 0, 0}, std::move(items));
}

void Window::ComputerMenu(const Rect& below) {
    std::vector<MenuItem> items;
    items.push_back({"This PC", [this] { ShowComputer({}); }, remote_ ? icons::kComputer : icons::kCheck});
    if (!paired_.All().empty()) items.push_back(MenuItem::Separator());
    for (const PairedHost& host : paired_.All())
        items.push_back({host.name, [this, id = host.id] { ShowComputer(id); }, remote_ && remote_->Id() == host.id ? icons::kCheck : icons::kLaptop});
    items.push_back(MenuItem::Separator());
    items.push_back({"Pair with Another Computer…", [this] { OpenPanel(Panel::PairComputer); }, icons::kAdd});
    if (!paired_.All().empty())
        items.push_back({.label = "Forget", .act = [this, below] {
            std::vector<MenuItem> names;
            for (const PairedHost& host : paired_.All()) names.push_back({host.name, [this, id = host.id, name = host.name] { AskToForget(id, name); }});
            OpenMenu(below, std::move(names), Px(260));
        }, .keys = "›"});
    OpenMenu(below, std::move(items), Px(260));
}

void Window::AskToForget(const std::string& id, const std::string& name) {
    question_ = Question{"Forget " + name + "?", "Sessions keep running on " + name + ". To use it from here again you pair with it once more.", "Forget", [this, id] {
        if (remote_ && remote_->Id() == id) ShowComputer({});
        if (const std::string problem = paired_.Remove(id); !problem.empty()) Fail(problem);
    }};
    Changed();
}

void Window::AskToEnd(const SessionInfo& session) {
    const auto end = With(session, [this](const SessionInfo& one) { Host().End(one); });
    // A shell with nothing at work in it is as well started again.
    if (!session.IsBusy()) return end();
    question_ = Question{"End " + session.DisplayName() + "?", "The program running in it is stopped.", "End Session", end};
    Changed();
}

}
