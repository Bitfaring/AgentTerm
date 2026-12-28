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

constexpr float kTitleHeight = 44, kStripWidth = 46, kTabsHeight = 37, kStatusHeight = 26, kTerminalPadding = 10;

/// What a session is doing, by a color; nothing when that is not known.
std::optional<Color> StateColor(const SessionInfo& session) {
    if (!session.state) return std::nullopt;
    if (session.state->contains("working")) return theme::kBlue;
    if (session.state->contains("waitingForPermission") || session.state->contains("waitingForAnswer")) return theme::kOrange;
    if (session.state->contains("done")) return theme::kGreen;
    return std::nullopt;
}

icons::AgentLook LookOf(const SessionInfo& session) { return icons::Agent(session.agent ? session.agent : session.typedAgent); }

}

void Window::Draw() {
    hits_.clear();
    placed_.clear();
    hitClip_.reset();
    defaultAct_ = nullptr;
    canvas_->Begin(theme::kChrome);
    RECT client{};
    GetClientRect(window_, &client);
    Rect area{0, 0, float(client.right), float(client.bottom)};
    isTerminalShown_ = false;
    titleBar_ = maximizeButton_ = sideEdge_ = scrollTrack_ = {};
    if (!isFullScreen_) {
        titleBar_ = area.CutTop(Px(kTitleHeight));
        DrawTitleBar(titleBar_);
        DrawStatus(area.CutBottom(Px(kStatusHeight)));
        DrawStrip(area.CutLeft(Px(kStripWidth)));
        if (looks_.showsFolders) {
            // Never more than leaves the terminal the larger part.
            const float width = std::min(Px(float(looks_.foldersWidth)), area.w * 0.45f);
            const Rect side = area.CutLeft(width);
            DrawFolders(side);
            sideEdge_ = {side.Right() - Px(3), side.y, Px(6), side.h};
        }
        DrawTabs(area.CutTop(Px(kTabsHeight)));
    }
    DrawBanners(area);
    const HostModel& host = Host();
    canvas_->Fill(area, theme::kTerminal);
    if (host.State() != HostLink::State::Connected && (host.Sessions().empty() || host.State() == HostLink::State::Refused))
        DrawAway(area);
    else if (host.Selected())
        DrawTerminal(area);
    else
        DrawWelcome(area);
    if (panel_ != Panel::None) DrawPanel();
    if (question_) DrawQuestion();
    if (menu_) DrawMenu();
    DrawTip();
    HideFields();
}

// ---- Widgets

bool Window::IsOver(const Rect& area) const { return (!hitClip_ || hitClip_->Contains(pointer_)) && area.Contains(pointer_) && drag_ == Drag::None; }

void Window::AddHit(Hit hit) {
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

float Window::ButtonWidth(const ButtonWords& words) {
    float width = Px(12) * 2;
    if (words.icon) width += Px(16) + (words.label.empty() ? 0 : Px(7));
    if (!words.label.empty()) width += canvas_->Measure(words.label, Style(13).Strong()).x;
    if (words.hasMenu) width += Px(16);
    return width;
}

void Window::Button(const Rect& at, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled) {
    const bool isOver = isEnabled && IsOver(at);
    Color ground = theme::kRaised, text = theme::kText;
    if (look == Look::Main) ground = theme::kMain, text = Color::Rgb(0xFFFFFF);
    if (look == Look::Destructive) ground = theme::kDestructive, text = Color::Rgb(0xFFFFFF);
    if (look == Look::Away) ground = theme::kAway, text = Color::Rgb(0xFFFFFF);
    if (look != Look::Plain) canvas_->Round(at, Px(6), isEnabled ? ground : ground.Faded(0.4f));
    if (isOver) canvas_->Round(at, Px(6), theme::kHover);
    if (!isEnabled) text = text.Faded(0.4f);
    Rect inside = at.Inset(Px(12), 0);
    if (words.label.empty()) inside = at;
    if (words.icon) {
        const Color color = words.iconColor && isEnabled ? *words.iconColor : text;
        canvas_->Text(words.icon, words.label.empty() && !words.hasMenu ? at : inside.CutLeft(Px(16)), IconStyle(14), color);
        if (!words.label.empty()) inside.CutLeft(Px(7));
    }
    if (words.hasMenu) canvas_->Text(icons::kDown, inside.CutRight(Px(12)), IconStyle(9), text);
    if (words.hasMenu && !words.label.empty()) inside.CutRight(Px(4));
    canvas_->Text(words.label, inside, Style(13).Strong().Aligned(words.icon ? Align::Start : Align::Middle), text);
    if (isEnabled) AddHit({.area = at, .act = std::move(act), .tip = words.tip});
}

void Window::IconButton(const Rect& at, const wchar_t* icon, float size, const std::string& tip, std::function<void()> act, bool isChosen) {
    if (isChosen) canvas_->Round(at, Px(6), theme::kRaised);
    if (IsOver(at)) canvas_->Round(at, Px(6), theme::kHover);
    canvas_->Text(icon, at, IconStyle(size), isChosen || IsOver(at) ? theme::kText : theme::kDim);
    AddHit({.area = at, .act = std::move(act), .tip = tip});
}

void Window::Label(Rect& at, const std::string& text, const TextStyle& style, Color color, float gap) {
    const float height = canvas_->Measure(text, style, at.w).y;
    canvas_->Text(text, at.CutTop(height), style, color);
    at.CutTop(gap);
}

void Window::DrawTip() {
    if (!isTipShown_ || tip_.empty() || drag_ != Drag::None) return;
    const TextStyle style = Style(12).Wrapped();
    const Point size = canvas_->Measure(tip_, style, Px(420));
    RECT client{};
    GetClientRect(window_, &client);
    Rect box{tipAt_.x, tipAt_.y + Px(20), size.x + Px(16), size.y + Px(10)};
    box.x = std::clamp(box.x, Px(4), std::max(Px(4), float(client.right) - box.w - Px(4)));
    if (box.Bottom() > float(client.bottom)) box.y = tipAt_.y - box.h - Px(6);
    canvas_->Shadow(box, Px(5), Px(6));
    canvas_->Round(box, Px(5), theme::kPanel);
    canvas_->Outline(box, Px(5), 1, theme::kEdge);
    canvas_->Text(tip_, box.Inset(Px(8), Px(5)), style, theme::kText);
}

// ---- The bars

void Window::DrawTitleBar(Rect bar) {
    canvas_->Fill(bar, theme::kBar);
    canvas_->Fill({bar.x, bar.Bottom() - 1, bar.w, 1}, theme::kEdge);

    // Windows' own three, as wide as it has them.
    const auto windowButton = [&](const wchar_t* icon, Color over, std::function<void()> act) {
        const Rect at = bar.CutRight(Px(46));
        const bool isOver = at.Contains(pointer_);
        if (isOver) canvas_->Fill(at, over);
        canvas_->Text(icon, at, IconStyle(10), isOver ? Color::Rgb(0xFFFFFF) : theme::kDim);
        if (act) AddHit({.area = at, .act = std::move(act)});
        return at;
    };
    windowButton(icons::kWindowClose, theme::kClose, [this] { PostMessageW(window_, WM_CLOSE, 0, 0); });
    maximizeButton_ = windowButton(IsZoomed(window_) ? icons::kRestore : icons::kMaximize, theme::kHover, nullptr);
    windowButton(icons::kMinimize, theme::kHover, [this] { ShowWindow(window_, SW_MINIMIZE); });

    HostModel& host = Host();
    const bool isConnected = host.State() == HostLink::State::Connected;
    std::vector<const AgentInfo*> agents;
    if (host.Agents())
        for (const AgentInfo& agent : *host.Agents())
            if (agent.path) agents.push_back(&agent);

    ButtonWords computer{.label = host.IsLocal() ? "This PC" : host.Name(), .icon = icons::kComputer, .tip = "Use this PC, or another computer this one is paired with", .hasMenu = true};
    ButtonWords shell{.label = "Shell", .icon = icons::kTerminal, .tip = "Start a shell (Ctrl+Shift+T)"};
    ButtonWords pair{.label = "Pair Device", .icon = icons::kPhone, .tip = "Use this PC's sessions on an iPhone, a Mac or another PC"};
    std::vector<ButtonWords> launch;
    for (const AgentInfo* agent : agents) launch.push_back({.label = agent->name, .icon = icons::Agent(agent->id).icon, .iconColor = icons::Agent(agent->id).color, .tip = "Start " + agent->name});
    const float gap = Px(8), wide = Px(22);
    const auto total = [&] {
        float width = ButtonWidth(computer) + wide + ButtonWidth(shell) + wide + ButtonWidth(pair);
        for (const ButtonWords& one : launch) width += ButtonWidth(one) + gap;
        return width;
    };
    // Narrow, the signs say it; the words are in the tips.
    if (total() > bar.w - Px(24))
        for (ButtonWords& one : launch) one.label.clear();
    if (total() > bar.w - Px(24)) shell.label.clear(), pair.label.clear();
    const float width = total();
    // In the middle of the window, or of what is left of it.
    float x = std::round(std::max(bar.x + Px(12), std::min((bar.x + bar.w + Px(138)) / 2 - width / 2, bar.Right() - width - Px(12))));
    const float height = Px(30), y = std::round(bar.y + (bar.h - height) / 2);
    const auto place = [&](const ButtonWords& words, float after) {
        const Rect at{x, y, std::ceil(ButtonWidth(words)), height};
        x += at.w + after;
        return at;
    };
    const auto divide = [&] { canvas_->Fill({std::round(x - wide / 2), y + Px(7), 1, height - Px(14)}, theme::kEdge); };
    const Rect first = place(computer, wide);
    Button(first, computer, host.IsLocal() ? Look::Main : Look::Away, [this, first] { ComputerMenu(first); });
    divide();
    for (size_t index = 0; index < launch.size(); ++index)
        Button(place(launch[index], gap), launch[index], Look::Raised, [this, id = agents[index]->id] {
            for (const AgentInfo& agent : *Host().Agents())
                if (agent.id == id) return Host().Launch(&agent);
        }, isConnected);
    Button(place(shell, wide), shell, Look::Raised, [this] { Host().Launch(nullptr); }, isConnected);
    divide();
    Button(place(pair, 0), pair, Look::Main, [this] { OpenPanel(Panel::PairDevice); });
}

void Window::DrawStrip(Rect strip) {
    canvas_->Fill(strip, theme::kPlaces);
    canvas_->Fill({strip.Right() - 1, strip.y, 1, strip.h}, theme::kEdge);
    strip = strip.Inset(Px(5), Px(6));
    const float side = Px(36), gap = Px(4);
    const auto next = [&](bool isAtBottom) {
        const Rect at = isAtBottom ? strip.CutBottom(side) : strip.CutTop(side);
        isAtBottom ? strip.CutBottom(gap) : strip.CutTop(gap);
        return at;
    };
    IconButton(next(false), icons::kFolder, 16, looks_.showsFolders ? "Hide the folders" : "Show the folders", [this] {
        looks_.showsFolders = !looks_.showsFolders;
        SavePreferences();
        Changed();
    }, looks_.showsFolders);
    IconButton(next(false), icons::kSearch, 16, "Find in the terminal (Ctrl+Shift+F)", [this] { OpenFind(); });
    IconButton(next(true), icons::kSettings, 16, "Settings (Ctrl+,)", [this] { OpenPanel(Panel::Settings); });
}

void Window::DrawFolders(Rect side) {
    canvas_->Fill(side, theme::kChrome);
    canvas_->Fill({side.Right() - 1, side.y, 1, side.h}, theme::kEdge);
    side.w -= 1;
    HostModel& host = Host();
    Rect head = side.CutTop(Px(37));
    IconButton(head.CutRight(Px(34)).Inset(Px(4), Px(5)), icons::kAdd, 12, "Add a folder", [this] { AddFolder(); });
    canvas_->Text("FOLDERS", head.Inset(Px(14), 0), Style(11).Strong(), theme::kFaint);

    canvas_->Clip(side);
    hitClip_ = side;
    Rect at = side;
    at.y -= foldersScroll_;
    const float start = at.y, rowHeight = Px(30);
    const auto sessionRow = [&](const SessionInfo& session, float indent) {
        const Rect row = at.CutTop(rowHeight).Inset(Px(6), Px(1));
        const bool isChosen = host.Selected() == &session, isOver = IsOver(row);
        if (isChosen) canvas_->Round(row, Px(6), theme::kChosen);
        else if (isOver) canvas_->Round(row, Px(6), theme::kHover);
        const std::string id = session.LayoutId();
        const auto find = [this, id](auto act) {
            for (const SessionInfo& one : Host().Sessions())
                if (one.LayoutId() == id) return act(one);
        };
        AddHit({.area = row, .act = [this, find] { find([this](const SessionInfo& one) { Host().Select(one); }); }, .menu = [this, find](Point point) { find([&](const SessionInfo& one) { SessionMenu(one, point); }); }});
        Rect inside = row.Inset(Px(8), 0);
        inside.CutLeft(indent);
        const auto look = LookOf(session);
        canvas_->Text(look.icon, inside.CutLeft(Px(16)), IconStyle(13), look.color);
        inside.CutLeft(Px(8));
        if (isOver) {
            const Rect close = inside.CutRight(Px(20));
            canvas_->Text(icons::kClose, close, IconStyle(9), IsOver(close) ? theme::kText : theme::kDim);
            AddHit({.area = close, .act = [this, find] { find([this](const SessionInfo& one) { AskToEnd(one); }); }, .tip = "End this session"});
        } else if (const auto state = StateColor(session)) {
            const Rect dot = inside.CutRight(Px(16));
            canvas_->Round({dot.x + Px(5), dot.y + dot.h / 2 - Px(3.5f), Px(7), Px(7)}, Px(3.5f), *state);
        } else if (host.IsPinned(session)) {
            canvas_->Text(icons::kPin, inside.CutRight(Px(16)), IconStyle(10), theme::kFaint);
        }
        canvas_->Text(session.DisplayName(), inside, Style(13), isChosen ? theme::kText : theme::kDim);
    };
    for (const std::string& folder : host.Folders()) {
        const Rect row = at.CutTop(rowHeight).Inset(Px(6), Px(1));
        const bool isOver = IsOver(row);
        if (host.SelectedFolder() == folder) canvas_->Round(row, Px(6), theme::kRaised);
        else if (isOver) canvas_->Round(row, Px(6), theme::kHover);
        AddHit({.area = row, .act = [this, folder] { Host().SelectFolder(folder); }, .menu = [this, folder](Point point) { FolderMenu(folder, point); }, .tip = folder});
        Rect inside = row.Inset(Px(8), 0);
        canvas_->Text(icons::kFolder, inside.CutLeft(Px(16)), IconStyle(13), theme::kDim);
        inside.CutLeft(Px(8));
        if (isOver) {
            const Rect close = inside.CutRight(Px(20));
            canvas_->Text(icons::kClose, close, IconStyle(9), IsOver(close) ? theme::kText : theme::kDim);
            AddHit({.area = close, .act = [this, folder] { Host().RemoveFolder(folder); }, .tip = "Remove from List"});
        }
        canvas_->Text(LastPart(folder), inside, Style(13).Strong(), theme::kText);
        for (const SessionInfo* session : host.TabsIn(folder)) sessionRow(*session, Px(16));
        at.CutTop(Px(4));
    }
    const auto others = host.TabsIn(std::nullopt);
    if (host.Folders().empty() && host.State() == HostLink::State::Connected) {
        at.CutTop(Px(6));
        Rect text = at.Inset(Px(14), 0);
        const float before = text.y;
        Label(text, "No folders yet.\nAdd one to keep its agents together.", Style(12).Wrapped(), theme::kFaint, Px(12));
        at.CutTop(text.y - before);
    }
    if (!others.empty()) {
        canvas_->Text("OTHER", at.CutTop(Px(28)).Inset(Px(14), 0), Style(11).Strong(), theme::kFaint);
        for (const SessionInfo* session : others) sessionRow(*session, 0);
    }
    foldersOverflow_ = std::max(0.0f, at.y - start - side.h);
    if (foldersScroll_ > foldersOverflow_) foldersScroll_ = foldersOverflow_, Post([this] { Changed(); });
    canvas_->Unclip();
    hitClip_.reset();
}

void Window::DrawTabs(Rect strip) {
    canvas_->Fill(strip, theme::kChrome);
    canvas_->Fill({strip.x, strip.Bottom() - 1, strip.w, 1}, theme::kEdge);
    strip = strip.Inset(Px(8), Px(5));
    tabPlaces_.clear();
    HostModel& host = Host();
    const auto tabs = host.Tabs();
    const float gap = Px(4), plus = Px(30), most = Px(220);
    std::vector<float> widths;
    float total = 0;
    for (const SessionInfo* session : tabs) {
        const float width = std::min(most, canvas_->Measure(session->DisplayName(), Style(13)).x + Px(64));
        widths.push_back(width);
        total += width + gap;
    }
    // All of them stay in sight: they share what room there is.
    const float room = strip.w - plus;
    const float part = total > room ? room / total : 1;
    for (size_t index = 0; index < tabs.size(); ++index) {
        const SessionInfo& session = *tabs[index];
        const Rect at{strip.x, strip.y, std::max(Px(10), std::floor(widths[index] * part)), strip.h};
        strip.CutLeft(at.w + std::floor(gap * part));
        const std::string id = session.LayoutId();
        tabPlaces_.emplace_back(id, at);
        const bool isChosen = host.Selected() == &session, isOver = IsOver(at);
        const bool isDragged = drag_ == Drag::Tab && isDragMoved_ && draggedTab_ == id;
        if (isChosen || isDragged) canvas_->Round(at, Px(6), theme::kRaised);
        else if (isOver) canvas_->Round(at, Px(6), theme::kHover);
        const auto find = [this, id](auto act) {
            for (const SessionInfo& one : Host().Sessions())
                if (one.LayoutId() == id) return act(one);
        };
        AddHit({.area = at, .menu = [this, find](Point point) { find([&](const SessionInfo& one) { SessionMenu(one, point); }); }, .tip = session.DisplayName() + "\n" + ShortPath(session.cwd, HomeDirectory()), .tab = id});
        Rect inside = at.Inset(std::min(Px(10), at.w * 0.15f), 0);
        const auto look = LookOf(session);
        const auto state = StateColor(session);
        canvas_->Text(host.IsPinned(session) ? icons::kPin : look.icon, inside.CutLeft(std::min(Px(16), inside.w)), IconStyle(13), look.color);
        if (inside.w > Px(24)) {
            inside.CutLeft(Px(8));
            if (isChosen || isOver) {
                const Rect close = inside.CutRight(Px(18));
                canvas_->Text(icons::kClose, close, IconStyle(9), IsOver(close) ? theme::kText : theme::kDim);
                AddHit({.area = close, .act = [this, find] { find([this](const SessionInfo& one) { AskToEnd(one); }); }, .tip = "End this session"});
            } else if (state) {
                const Rect dot = inside.CutRight(Px(14));
                canvas_->Round({dot.x + Px(5), dot.y + dot.h / 2 - Px(3.5f), Px(7), Px(7)}, Px(3.5f), *state);
            }
            canvas_->Text(session.DisplayName(), inside, Style(13), isChosen ? theme::kText : theme::kDim);
        }
    }
    if (host.State() == HostLink::State::Connected)
        IconButton({strip.x, strip.y, std::min(plus - Px(2), strip.h), strip.h}, icons::kAdd, 12, "Start a shell (Ctrl+Shift+T)", [this] { Host().Launch(nullptr); });
}

void Window::DrawStatus(Rect bar) {
    canvas_->Fill(bar, theme::kChrome);
    canvas_->Fill({bar.x, bar.y, bar.w, 1}, theme::kEdge);
    HostModel& host = Host();
    bar = bar.Inset(Px(14), 0);
    const bool isConnected = host.State() == HostLink::State::Connected;
    const Rect dot = bar.CutLeft(Px(7));
    canvas_->Round({dot.x, dot.y + dot.h / 2 - Px(3.5f), Px(7), Px(7)}, Px(3.5f), isConnected ? theme::kGreen : theme::kOrange);
    bar.CutLeft(Px(8));
    const SessionInfo* session = host.Selected();
    std::string words = isConnected ? session ? ShortPath(session->cwd, host.IsLocal() ? HomeDirectory() : std::string()) : std::string("Connected to ") + host.Name() : (host.State() == HostLink::State::Refused ? "Not connected to " : "Connecting to ") + host.Name() + (host.State() == HostLink::State::Refused ? "" : "…");
    if (session && isConnected) {
        const TermSize size = host.Shown() ? host.Shown()->terminal.Size() : session->size;
        canvas_->Text(std::to_string(size.cols) + " × " + std::to_string(size.rows), bar.CutRight(Px(90)), Style(12).Aligned(Align::End), theme::kFaint);
    }
    canvas_->Text(words, bar, Style(12), theme::kDim);
}

void Window::DrawBanners(Rect& area) {
    HostModel& host = Host();
    const auto banner = [&](const std::string& words, Color color, const std::string& action, std::function<void()> act, std::function<void()> close) {
        const TextStyle style = Style(13).Wrapped();
        const float actionWidth = action.empty() ? 0 : ButtonWidth({.label = action}) + Px(8);
        const float room = area.w - Px(14 + 24 + 14 + 30) - actionWidth;
        const float height = std::max(Px(38), canvas_->Measure(words, style, room).y + Px(20));
        Rect at = area.CutTop(height);
        canvas_->Fill(at, theme::kPanel);
        canvas_->Fill({at.x, at.y, Px(3), at.h}, color);
        canvas_->Fill({at.x, at.Bottom() - 1, at.w, 1}, theme::kEdge);
        at.CutLeft(Px(14));
        canvas_->Text(icons::kWarning, at.CutLeft(Px(24)), IconStyle(14), color);
        if (close) IconButton(at.CutRight(Px(34)).Inset(Px(4), (at.h - Px(26)) / 2), icons::kClose, 10, "Dismiss", std::move(close));
        else at.CutRight(Px(10));
        if (act) Button(at.CutRight(actionWidth).Inset(0, (at.h - Px(28)) / 2), {.label = action}, Look::Raised, std::move(act));
        canvas_->Text(words, {at.x, at.y + (at.h - canvas_->Measure(words, style, room).y) / 2, room, at.h}, style, theme::kText);
    };
    if (!failure_.empty()) banner(failure_, theme::kRed, {}, nullptr, [this] { failure_.clear(); Changed(); });
    for (const PartFailure& failure : host.Failures())
        banner(failure.Headline(host.IsLocal() ? std::nullopt : std::optional(host.Name())) + (failure.Details().empty() ? "" : " " + failure.Details()), theme::kRed, {}, nullptr, [this, id = failure.id] { Host().DismissFailure(id); });
    if (host.State() == HostLink::State::Away && !host.Sessions().empty())
        banner("The connection to " + host.Name() + " was lost and is tried again.", theme::kOrange, "Try Now", [this] { Host().TryAgain(); }, nullptr);
}

// ---- What the window is for

void Window::DrawTerminal(Rect area) {
    HostModel& host = Host();
    OpenTerminal* open = host.Shown();
    const float cellWidth = grid_->CellWidth(), cellHeight = grid_->CellHeight(), padding = Px(kTerminalPadding);
    Rect inside = area.Inset(padding, padding * 0.8f);
    // The whole width is the terminal's: the scroll bar stands in the space beside it.
    const TermSize room{std::max(20, int(inside.w / cellWidth)), std::max(4, int(inside.h / cellHeight))};
    host.SetGrid(room, int(cellWidth), int(cellHeight));
    if (!open) return;
    isTerminalShown_ = true;
    terminalArea_ = area;
    open->terminal.Update();
    const Screen& screen = open->terminal.View();
    const bool isForeign = !open->isDriver;
    shownGrid_ = GridFor(screen, inside);
    Rect drawn{inside.x, inside.y, float(screen.cols) * shownGrid_->CellWidth(), float(screen.rows) * shownGrid_->CellHeight()};
    // In the middle, as something put there: not as this window's own that is too small.
    if (isForeign) drawn.x += std::floor(std::max(0.0f, inside.w - drawn.w) / 2), drawn.y += std::floor(std::max(0.0f, inside.h - drawn.h) / 2);
    gridOrigin_ = {drawn.x, drawn.y};
    canvas_->Clip(area);
    if (isForeign) canvas_->Outline(drawn.Inset(-Px(4)), Px(4), 1, theme::kEdge);
    shownGrid_->Draw(*canvas_, screen, gridOrigin_, {.hasFocus = hasFocus_ && !HasModal(), .isLit = isLit_ || !(screen.cursor && screen.cursor->isBlinking), .composing = composing_});
    canvas_->Unclip();

    if (screen.total > screen.inView && screen.inView > 0) {
        scrollTrack_ = {area.Right() - Px(10), area.y + Px(2), Px(10), area.h - Px(4)};
        const float height = std::max(Px(28), scrollTrack_.h * float(screen.inView) / float(screen.total));
        const float down = (scrollTrack_.h - height) * float(screen.above) / float(screen.total - screen.inView);
        const bool isNear = drag_ == Drag::Scroll || scrollTrack_.Contains(pointer_);
        if (screen.above + screen.inView < screen.total || isNear || area.Contains(pointer_))
            canvas_->Round({scrollTrack_.x + Px(isNear ? 2.0f : 4.0f), scrollTrack_.y + down, Px(isNear ? 6.0f : 4.0f), height}, Px(3), Color::Argb(isNear ? 0x66FFFFFF : 0x30FFFFFF));
    }
    if (isForeign) {
        const std::string words = InUseWords(open->by, open->terminal.Size());
        const ButtonWords take{.label = "Use This Size", .tip = "Make it as large as this window"};
        const float width = canvas_->Measure(words, Style(12)).x + ButtonWidth(take) + Px(30);
        Rect note{area.Right() - width - Px(18), area.Bottom() - Px(48), width, Px(36)};
        canvas_->Shadow(note, Px(8), Px(8));
        canvas_->Round(note, Px(8), theme::kPanel);
        canvas_->Outline(note, Px(8), 1, theme::kEdge);
        Button(note.CutRight(ButtonWidth(take) + Px(4)).Inset(Px(2), Px(4)), take, Look::Raised, [this] { Host().TakeControl(); });
        note.CutLeft(Px(12));
        canvas_->Text(words, note, Style(12), theme::kDim);
    }
    if (isFinding_) DrawFindBar(area);
}

Grid* Window::GridFor(const Screen& screen, const Rect& area) {
    // Another device's size may be larger than this window: all of it is shown, in smaller letters.
    const float fits = std::min(area.w / (float(screen.cols) * grid_->CellWidth()), area.h / (float(screen.rows) * grid_->CellHeight()));
    if (fits >= 1) return grid_.get();
    float size = std::floor(float(looks_.fontSize) * scale_ * fits);
    while (true) {
        if (!smallGrid_ || smallSize_ != size) smallGrid_ = std::make_unique<Grid>(canvas_->Write(), looks_.font, size, 1.0f), smallSize_ = size;
        const bool hasRoom = float(screen.cols) * smallGrid_->CellWidth() <= area.w && float(screen.rows) * smallGrid_->CellHeight() <= area.h;
        if (hasRoom || size <= Px(5)) return smallGrid_.get();
        size -= 1;
    }
}

void Window::DrawFindBar(const Rect& area) {
    Rect bar{area.Right() - Px(400), area.y + Px(10), Px(380), Px(40)};
    canvas_->Shadow(bar, Px(8), Px(8));
    canvas_->Round(bar, Px(8), theme::kPanel);
    canvas_->Outline(bar, Px(8), 1, theme::kEdge);
    AddHit({.area = bar});
    bar = bar.Inset(Px(8), Px(6));
    IconButton(bar.CutRight(Px(28)), icons::kClose, 10, "Close (Esc)", [this] { CloseFind(); });
    IconButton(bar.CutRight(Px(28)), icons::kDown, 11, "Next (Shift+Return)", [this] { if (OpenTerminal* open = Host().Shown()) open->terminal.FindNext(false), Changed(); });
    IconButton(bar.CutRight(Px(28)), icons::kUp, 11, "Previous (Return)", [this] { if (OpenTerminal* open = Host().Shown()) open->terminal.FindNext(true), Changed(); });
    OpenTerminal* open = Host().Shown();
    const auto found = open ? open->terminal.WhatIsFound() : Terminal::Found{};
    const std::string words = FieldText(Field::Find).empty() ? "" : found.count == 0 ? "Not found" : std::to_string(found.chosen) + " of " + std::to_string(found.count);
    canvas_->Text(words, bar.CutRight(Px(84)), Style(12).Aligned(Align::Middle), theme::kDim);
    PlaceField(Field::Find, bar);
}

void Window::DrawWelcome(const Rect& area) {
    HostModel& host = Host();
    const bool hasFolder = host.SelectedFolder().has_value();
    std::vector<const AgentInfo*> agents;
    if (host.Agents())
        for (const AgentInfo& agent : *host.Agents())
            if (agent.path) agents.push_back(&agent);
    const float height = Px(180);
    Rect at{area.x + Px(24), area.y + std::max(Px(20), (area.h - height) / 2), area.w - Px(48), height};
    Label(at, hasFolder ? LastPart(*host.SelectedFolder()) : std::string("AgentTerm"), Style(24).Strong().Wrapped().Aligned(Align::Middle), theme::kText, Px(8));
    Label(at, host.Folders().empty() ? "Add a project folder, then start an agent in it." : hasFolder ? "Start an agent in this folder." : "Choose a folder, then start an agent in it.", Style(14).Wrapped().Aligned(Align::Middle),
        theme::kDim, Px(22));
    struct One {
        ButtonWords words;
        Look look;
        std::function<void()> act;
    };
    std::vector<One> row;
    if (host.Folders().empty()) row.push_back({{.label = "Add Folder…", .icon = icons::kAdd}, Look::Main, [this] { AddFolder(); }});
    for (const AgentInfo* agent : agents)
        row.push_back({{.label = agent->name, .icon = icons::Agent(agent->id).icon, .iconColor = icons::Agent(agent->id).color}, Look::Raised, [this, id = agent->id] {
            for (const AgentInfo& one : *Host().Agents())
                if (one.id == id) return Host().Launch(&one);
        }});
    row.push_back({{.label = "Shell", .icon = icons::kTerminal}, Look::Raised, [this] { Host().Launch(nullptr); }});
    float width = -Px(8);
    for (const One& one : row) width += ButtonWidth(one.words) + Px(8);
    float x = at.x + std::max(0.0f, (at.w - width) / 2);
    Rect line = at.CutTop(Px(34));
    for (const One& one : row) {
        const Rect button{std::round(x), line.y, ButtonWidth(one.words), line.h};
        Button(button, one.words, one.look, one.act, host.State() == HostLink::State::Connected);
        x += button.w + Px(8);
    }
    if (host.Agents() && agents.empty()) {
        at.CutTop(Px(20));
        Label(at, "No agent CLI was found on " + (host.IsLocal() ? std::string("this PC") : host.Name()) + ".", Style(13).Wrapped().Aligned(Align::Middle), theme::kFaint, Px(8));
        const ButtonWords again{.label = "Check Again"};
        Button({std::round(at.Center().x - ButtonWidth(again) / 2), at.y, ButtonWidth(again), Px(28)}, again, Look::Raised, [this] { Host().RefreshAgents(); });
    }
}

void Window::DrawAway(const Rect& area) {
    HostModel& host = Host();
    const bool isRefused = host.State() == HostLink::State::Refused;
    Rect at{area.x + area.w / 2 - std::min(Px(230), area.w / 2 - Px(20)), area.y + std::max(Px(20), area.h / 2 - Px(80)), std::min(Px(460), area.w - Px(40)), Px(200)};
    const std::string title = host.IsLocal() ? isRefused ? "AgentTerm could not start" : "Starting…" : isRefused ? "Not connected to " + host.Name() : "Connecting to " + host.Name() + "…";
    Label(at, title, Style(20).Strong().Wrapped().Aligned(Align::Middle), theme::kText, Px(10));
    if (!host.Reason().empty()) Label(at, host.Reason(), Style(13).Wrapped().Aligned(Align::Middle), theme::kDim, Px(18));
    if (host.IsLocal() && !isRefused) return;
    std::vector<std::pair<ButtonWords, std::function<void()>>> row;
    row.push_back({{.label = "Try Again"}, [this] { Host().TryAgain(); }});
    if (!host.IsLocal()) {
        row.push_back({{.label = "Pair Again…"}, [this] { OpenPanel(Panel::PairComputer); }});
        row.push_back({{.label = "Use This PC"}, [this] { ShowComputer({}); }});
    }
    float width = -Px(8);
    for (const auto& [words, act] : row) width += ButtonWidth(words) + Px(8);
    float x = at.Center().x - width / 2;
    for (const auto& [words, act] : row) {
        Button({std::round(x), at.y, ButtonWidth(words), Px(30)}, words, Look::Raised, act);
        x += ButtonWidth(words) + Px(8);
    }
}

// ---- Menus over them

void Window::SessionMenu(const SessionInfo& session, Point at) {
    const std::string id = session.LayoutId();
    const auto find = [this, id](auto act) {
        return [this, id, act] {
            for (const SessionInfo& one : Host().Sessions())
                if (one.LayoutId() == id) return act(one);
        };
    };
    const auto tabs = Host().Tabs();
    const auto place = std::find(tabs.begin(), tabs.end(), &session) - tabs.begin();
    const bool isPinned = Host().IsPinned(session);
    std::vector<MenuItem> items;
    items.push_back({isPinned ? "Unpin" : "Pin", find([this, isPinned](const SessionInfo& one) { Host().Pin(one, !isPinned); }), isPinned ? icons::kUnpin : icons::kPin});
    items.push_back({.label = "Move Up", .act = [this, id, before = place > 0 ? tabs[size_t(place - 1)]->LayoutId() : std::string()] { Host().MoveTab(id, before); }, .icon = icons::kUpward, .isEnabled = place > 0});
    std::optional<std::string> after;
    if (size_t(place) + 2 < tabs.size()) after = tabs[size_t(place) + 2]->LayoutId();
    items.push_back({.label = "Move Down", .act = [this, id, after] { Host().MoveTab(id, after); }, .icon = icons::kDownward, .isEnabled = size_t(place) + 1 < tabs.size()});
    items.push_back(MenuItem::Separator());
    items.push_back({.label = "End Session", .act = find([this](const SessionInfo& one) { AskToEnd(one); }), .icon = icons::kClose, .keys = "Ctrl+Shift+W"});
    OpenMenu({at.x, at.y, 0, 0}, std::move(items));
}

void Window::FolderMenu(const std::string& path, Point at) {
    const auto& folders = Host().Folders();
    const size_t place = size_t(std::find(folders.begin(), folders.end(), path) - folders.begin());
    if (place >= folders.size()) return;
    std::vector<MenuItem> items;
    if (Host().IsLocal())
        items.push_back({"Show in Explorer", [this, path] { ShellExecuteW(window_, L"open", ToPath(path).c_str(), nullptr, nullptr, SW_SHOWNORMAL); }, icons::kOpen});
    items.push_back({.label = "Move Up", .act = [this, path, before = place > 0 ? folders[place - 1] : std::string()] { Host().MoveFolder(path, before); }, .icon = icons::kUpward, .isEnabled = place > 0});
    std::optional<std::string> after;
    if (place + 2 < folders.size()) after = folders[place + 2];
    items.push_back({.label = "Move Down", .act = [this, path, after] { Host().MoveFolder(path, after); }, .icon = icons::kDownward, .isEnabled = place + 1 < folders.size()});
    items.push_back(MenuItem::Separator());
    items.push_back({"Remove from List", [this, path] { Host().RemoveFolder(path); }, icons::kClose});
    OpenMenu({at.x, at.y, 0, 0}, std::move(items));
}

void Window::ComputerMenu(const Rect& below) {
    std::vector<MenuItem> items;
    items.push_back({"This PC", [this] { ShowComputer({}); }, remote_ ? icons::kComputer : icons::kCheck});
    for (const PairedHost& host : paired_.All())
        items.push_back({host.name, [this, id = host.id] { ShowComputer(id); }, remote_ && remote_->Id() == host.id ? icons::kCheck : icons::kComputer});
    items.push_back(MenuItem::Separator());
    items.push_back({"Pair with Another Computer…", [this] { OpenPanel(Panel::PairComputer); }, icons::kAdd});
    if (remote_)
        items.push_back({"Forget " + remote_->Name() + "…", [this, id = remote_->Id(), name = remote_->Name()] {
            question_ = Question{"Forget " + name + "?", "Sessions keep running on " + name + ". To use it from here again you pair with it once more.", "Forget", [this, id] {
                ShowComputer({});
                if (const std::string problem = paired_.Remove(id); !problem.empty()) Fail(problem);
            }};
            Changed();
        }, icons::kDelete});
    OpenMenu(below, std::move(items), Px(260));
}

void Window::AskToEnd(const SessionInfo& session) {
    const auto end = [this, id = session.LayoutId()] {
        for (const SessionInfo& one : Host().Sessions())
            if (one.LayoutId() == id) return Host().End(one);
    };
    // A shell with nothing at work in it is as well started again.
    if (!session.IsBusy()) return end();
    question_ = Question{"End " + session.DisplayName() + "?", "The program running in it is stopped.", "End Session", end};
    Changed();
}

}
