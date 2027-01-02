#include <windows.h>

#include <algorithm>
#include <cmath>

#include "Files.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr float kGutter = 6, kSides = 14, kTop = 10, kBottom = 8, kUsageHeight = 46;
/// A terminal shown in another device's size, off the edges of its part.
constexpr float kForeignGap = 20;

Color UsedColor(double percent) { return percent >= 90 ? theme::kRed : percent >= 70 ? theme::kAmber : theme::kText; }

std::string Percent(double part) { return std::to_string(int(std::lround(std::clamp(part, 0.0, 9.99) * 100))) + "%"; }

std::string ServiceOf(const std::string& agent) {
    if (agent == "claude") return "Anthropic";
    if (agent == "codex") return "ChatGPT";
    if (agent == "copilot") return "GitHub";
    if (agent == "agy") return "Google";
    return "the service";
}

std::string UpperCased(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](char letter) { return letter >= 'a' && letter <= 'z' ? char(letter - 32) : letter; });
    return text;
}

}

const Window::Pane* Window::PaneAt(Point at) const {
    const auto found = std::find_if(panes_.begin(), panes_.end(), [&](const Pane& pane) { return pane.terminal.Contains(at); });
    return found == panes_.end() ? nullptr : &*found;
}

const Window::Pane* Window::FrontPane() const {
    const HostModel& host = remote_ ? *remote_ : *local_;
    const SessionInfo* front = host.Selected();
    if (!front) return nullptr;
    const auto found = std::find_if(panes_.begin(), panes_.end(), [&](const Pane& pane) { return pane.session == front->LayoutId(); });
    return found == panes_.end() ? nullptr : &*found;
}

// ---- The parts

void Window::DrawPanes(Rect area) {
    HostModel& host = Host();
    const auto members = host.Members();
    const TabSplit split = host.Split();
    const auto parts = split.Parts(members);
    const float gutter = Px(kGutter);
    splitArea_ = area;
    // It belongs to one terminal: with another in front it is of no use.
    if (isFinding_ && (!host.Selected() || host.Selected()->LayoutId() != findIn_)) Post([this] {
        if (const SessionInfo* front = Host().Selected(); !front || front->LayoutId() != findIn_) CloseFind();
    });
    std::vector<std::string> onShow;
    const auto draw = [&](SplitPart part, const Rect& place) {
        const std::string id = split.Tab(part, members);
        onShow.push_back(id);
        DrawPane(part, id, place);
        // The one with the keyboard is told apart, when there is another.
        if (parts.size() > 1 && split.FocusedPart(members) == part) canvas_->Outline(place, 0, Px(2), theme::kAccent.Faded(0.85f));
    };
    if (split.Has(SplitPart::Below, members)) {
        const float top = std::floor((area.h - gutter) * float(split.Down()));
        Rect rest = area;
        area = rest.CutTop(top);
        const Rect line = rest.CutTop(gutter);
        DrawGutter(line, false);
        downEdge_ = line.Inset(0, -Px(3));
        draw(SplitPart::Below, rest);
    }
    if (split.Has(SplitPart::Right, members)) {
        const Rect left = area.CutLeft(std::floor((area.w - gutter) * float(split.Across())));
        const Rect line = area.CutLeft(gutter);
        DrawGutter(line, true);
        acrossEdge_ = line.Inset(-Px(3), 0);
        draw(SplitPart::Main, left);
        draw(SplitPart::Right, area);
    } else {
        draw(SplitPart::Main, area);
    }
    host.SetOnShow(std::move(onShow));
}

void Window::DrawGutter(const Rect& at, bool isAcross) {
    canvas_->Fill(at, theme::kGutter);
    const Color edge = Color::White(0.1f);
    const Point middle = at.Center();
    if (isAcross) {
        canvas_->Fill({at.x, at.y, 1, at.h}, edge), canvas_->Fill({at.Right() - 1, at.y, 1, at.h}, edge);
        canvas_->Round({std::round(middle.x - Px(1)), middle.y - Px(14), Px(2), Px(28)}, Px(1), Color::White(0.35f));
    } else {
        canvas_->Fill({at.x, at.y, at.w, 1}, edge), canvas_->Fill({at.x, at.Bottom() - 1, at.w, 1}, edge);
        canvas_->Round({middle.x - Px(14), std::round(middle.y - Px(1)), Px(28), Px(2)}, Px(1), Color::White(0.35f));
    }
}

void Window::DrawPane(SplitPart part, const std::string& id, Rect area) {
    HostModel& host = Host();
    Pane pane{.part = part, .session = id, .whole = area};
    canvas_->Fill(area, theme::kTerminal);
    const SessionInfo* session = host.Find(id);
    if (!session) {
        // The shell launched for it has not come yet.
        Loading("session " + id, "Loading the session…", area, std::nullopt);
        panes_.push_back(pane);
        return;
    }
    if (!session->AgentId().empty()) DrawUsageBand(*session, area.CutBottom(Px(kUsageHeight)));
    const float cellWidth = grid_->CellWidth(), cellHeight = grid_->CellHeight();
    const TermSize room{std::max(20, int((area.w - Px(kSides * 2)) / cellWidth)), std::max(4, int((area.h - Px(kTop + kBottom)) / cellHeight))};
    host.Follow(id, room, int(cellWidth), int(cellHeight));
    OpenTerminal* open = host.ShownIn(id);
    if (!open) return;
    // Sized by another device, but as it would be here: nothing to say.
    pane.isForeign = !open->isDriver && open->terminal.Size() != room;
    DrawTerminal(*open, pane, area);
    panes_.push_back(pane);
    AddControl({.role = Role::Terminal, .name = "Terminal, " + session->DisplayName(), .value = id, .isOn = host.Selected() == session, .area = pane.terminal});
    if (isFinding_ && findIn_ == id) DrawFindBar(pane.terminal);
}

void Window::DrawTerminal(OpenTerminal& open, Pane& pane, Rect area) {
    if (pane.isForeign) {
        Rect line = area.CutTop(Px(34));
        canvas_->Fill(line, theme::kPanel);
        canvas_->Fill({line.x, line.Bottom() - 1, line.w, 1}, theme::kHairline);
        line = line.Inset(Px(12), 0);
        if (const wchar_t* sign = icons::Device(open.by ? open.by->kind : std::nullopt)) Sign(sign, line.CutLeft(Px(14)), 13, theme::kDim), line.CutLeft(Px(8));
        ButtonIn(line, {.label = "Use This Size"}, Look::Raised, [this, id = pane.session] { Host().TakeControl(id); }, true, Size::Small);
        canvas_->Text(InUseWords(open.by, open.terminal.Size()), line, Style(12), theme::kText);
    }
    pane.terminal = area;
    open.terminal.Update();
    LimitHold(open);
    if (open.terminal.IsSearchBehind()) Move(100);
    const Screen& screen = open.terminal.View();
    canvas_->Fill(area, screen.ground);
    Rect inside{area.x + Px(kSides), area.y + Px(kTop), area.w - Px(kSides * 2), area.h - Px(kTop + kBottom)};
    if (pane.isForeign) inside = area.Inset(Px(kForeignGap));
    pane.grid = GridFor(screen, inside);
    Rect drawn{inside.x, inside.y, float(screen.cols) * pane.grid->CellWidth(), float(screen.rows) * pane.grid->CellHeight()};
    canvas_->Clip(area);
    if (pane.isForeign) {
        // In the middle, as something put there: not as this window's own that is too small.
        drawn.x += std::floor(std::max(0.0f, inside.w - drawn.w) / 2), drawn.y += std::floor(std::max(0.0f, inside.h - drawn.h) / 2);
        const Rect frame = drawn.Inset(-Px(10));
        canvas_->Fill(area, Color::Argb(0x6B000000));
        canvas_->Round(frame, Px(10), screen.ground);
        canvas_->Outline(frame, Px(10), 1, Color::White(0.22f));
    }
    pane.origin = {drawn.x, drawn.y + float(screen.shift)};
    const bool isBetweenRows = screen.shift > 0;
    if (isBetweenRows) canvas_->Clip({area.x, drawn.y, area.w, pane.isForeign ? drawn.h : area.Bottom() - drawn.y});
    const bool isFront = Host().Selected() && Host().Selected()->LayoutId() == pane.session;
    pane.grid->Draw(*canvas_, screen, pane.origin,
        {.hasFocus = isFront && hasFocus_ && !HasModal(), .isLit = !isFront || isLit_ || !(screen.cursor && screen.cursor->isBlinking), .composing = isFront ? composing_ : std::wstring(), .isComposingMarked = PRIMARYLANGID(LOWORD(GetKeyboardLayout(0))) != LANG_VIETNAMESE});
    if (isBetweenRows) canvas_->Unclip();
    canvas_->Unclip();
    // Its earlier output is on its way: a terminal racing through that says less than a word.
    if (open.isReplaying) Loading("session " + open.layoutId, "Loading the session…", area, theme::kTerminal.Faded(0.92f));

    if (screen.total > screen.inView && screen.inView > 0) {
        pane.scrollTrack = {area.Right() - Px(10), area.y + Px(2), Px(10), area.h - Px(4)};
        const float height = std::max(Px(28), pane.scrollTrack.h * float(screen.inView) / float(screen.total));
        const float down = (pane.scrollTrack.h - height) * (float(screen.above) - float(screen.shift) / pane.grid->CellHeight()) / float(screen.total - screen.inView);
        const bool isNear = IsPointerIn(pane.scrollTrack) || (drag_ == Drag::Scroll && isFront), isOver = IsPointerIn(area);
        if (screen.above + screen.inView < screen.total || isNear || isOver)
            canvas_->Round({pane.scrollTrack.x + Px(isNear ? 2.0f : 4.0f), pane.scrollTrack.y + down, Px(isNear ? 6.0f : 4.0f), height}, Px(3), Color::Argb(isNear ? 0x66FFFFFF : 0x30FFFFFF));
    }
}

void Window::LimitHold(OpenTerminal& open) {
    if (!open.terminal.IsHeld()) return void(holds_.erase(open.layoutId));
    auto& [count, since] = holds_[open.layoutId];
    if (count == open.terminal.Holds()) return;
    count = open.terminal.Holds(), since = GetTickCount64();
    // One that runs already looks at this one too.
    if (!std::exchange(isHoldTimed_, true)) SetTimer(window_, kHoldTimer, kLongestHold, nullptr);
}

void Window::EndHolds() {
    const ULONGLONG now = GetTickCount64();
    // A timer may come a tick early.
    constexpr ULONGLONG kTick = 16;
    std::erase_if(holds_, [&](const auto& hold) {
        OpenTerminal* open = Host().ShownIn(hold.first);
        if (!open) return true;
        if (now - hold.second.second + kTick < kLongestHold) return false;
        open->terminal.EndHold();
        return true;
    });
    isHoldTimed_ = !holds_.empty();
    if (isHoldTimed_) SetTimer(window_, kHoldTimer, kLongestHold / 5, nullptr);
    Changed();
}

Grid* Window::GridFor(const Screen& screen, const Rect& area) {
    // Another device's size may be larger than this window: all of it is shown, in smaller letters.
    const float fits = std::min(area.w / (float(screen.cols) * grid_->CellWidth()), area.h / (float(screen.rows) * grid_->CellHeight()));
    if (fits >= 1) return grid_.get();
    float size = std::max(Px(4), std::floor(float(looks_.fontSize) * scale_ * fits));
    // Every size on the way as a window is made smaller is not kept.
    if (smallGrids_.size() > 8 && panes_.empty()) smallGrids_.clear();
    while (true) {
        auto& grid = smallGrids_[size];
        if (!grid) grid = std::make_unique<Grid>(canvas_->Write(), looks_.font, size, 1.0f);
        const bool hasRoom = float(screen.cols) * grid->CellWidth() <= area.w && float(screen.rows) * grid->CellHeight() <= area.h;
        if (hasRoom || size <= Px(5)) return grid.get();
        size -= 1;
    }
}

void Window::DrawFindBar(const Rect& area) {
    const float width = std::min(Px(380), area.w - Px(20));
    Rect bar{area.Right() - width - Px(14), area.y + Px(10), width, Px(40)};
    findBar_ = bar;
    canvas_->Shadow(bar, Px(8), Px(8));
    canvas_->Round(bar, Px(8), theme::kSheet);
    canvas_->Outline(bar, Px(8), 1, theme::kSheetEdge);
    AddHit({.area = bar});
    bar = bar.Inset(Px(8), Px(6));
    IconButton(bar.CutRight(Px(28)), icons::kClose, 10, "Close (Esc)", [this] { CloseFind(); });
    IconButton(bar.CutRight(Px(28)), icons::kDown, 11, "Later (Shift+Return)", [this] { if (OpenTerminal* open = Front()) open->terminal.FindNext(false), Changed(); });
    IconButton(bar.CutRight(Px(28)), icons::kUp, 11, "Earlier (Return)", [this] { if (OpenTerminal* open = Front()) open->terminal.FindNext(true), Changed(); });
    OpenTerminal* open = Host().Shown();
    const auto found = open ? open->terminal.WhatIsFound() : Terminal::Found{};
    const std::string words = FieldText(Field::Find).empty() ? "" : found.count == 0 ? "None" : (found.chosen ? std::to_string(found.chosen) + " of " : "") + std::to_string(found.count);
    canvas_->Text(words, bar.CutRight(Px(84)), Style(12).Aligned(Align::Middle), theme::kDim);
    PlaceField(Field::Find, bar);
}

// ---- What the agent has used

void Window::DrawMeter(const Rect& at, double part, double used) {
    canvas_->Round(at, at.h / 2, Color::White(0.12f));
    const float width = std::max(Px(2), at.w * float(std::clamp(part, 0.0, 1.0)));
    canvas_->Round({at.x, at.y, width, at.h}, at.h / 2, used >= 70 ? UsedColor(used) : theme::kMeter);
}

void Window::DrawUsageBand(const SessionInfo& session, Rect band) {
    HostModel& host = Host();
    canvas_->Fill(band, theme::kPanel);
    canvas_->Fill({band.x, band.y, band.w, 1}, theme::kHairline);
    band.y += 1, band.h -= 1;
    const std::string agent = session.AgentId(), name = host.AgentName(agent);
    const auto look = icons::Agent(agent);
    const auto divide = [&](Rect& at) { canvas_->Fill({at.x, std::round(at.Center().y - Px(12)), 1, Px(24)}, theme::kHairline), at.CutLeft(1); };

    if (session.link) {
        Rect mark = band.CutRight(Px(40));
        divide(mark);
        const auto& hooks = session.link->hooks;
        Sign(!hooks ? icons::kWorking : *hooks ? icons::kLinked : icons::kAlert, mark, 14, !hooks ? theme::kDim : *hooks ? theme::kGreen : theme::kOrange);
        AddHit({.area = mark, .act = [this, mark, id = session.id] { OpenPopover(mark, Px(300), [this, id](Rect& at) { LinkDetails(at, id); }); }, .tip = session.link->Summary(), .role = Role::Button, .name = session.link->Summary()});
    }

    struct Cell {
        std::string label, value;
        double fill = 0, used = 0;
        std::string note;
    };
    std::vector<Cell> cells;
    const double now = Now();
    const auto& usage = session.usage;
    Cell context{.label = "Context", .value = "–", .note = usage && usage->contextWindow ? "of " + ShortTokens(*usage->contextWindow) : ""};
    if (usage && usage->contextTokens) {
        if (const auto fraction = usage->ContextFraction()) context.value = Percent(*fraction), context.fill = *fraction, context.used = *fraction * 100;
        else context.value = ShortTokens(*usage->contextTokens), context.note = "tokens";
    }
    cells.push_back(context);
    const AccountUsage* account = host.Account(agent);
    const auto reset = [&](const std::optional<double>& at) { return at ? ShortReset(*at, now) : std::string(); };
    if (account && !account->groups.empty() && !account->groups.front().limits.empty()) {
        for (const AccountLimit& limit : account->groups.front().limits)
            cells.push_back({limit.shortTitle, account->PercentText(limit), (account->showsRemaining ? limit.LeftPercent() : limit.usedPercent) / 100, limit.usedPercent, reset(limit.resetsAt)});
    } else if (usage) {
        for (const UsageLimit& limit : usage->limits) {
            const double left = std::max(0.0, 100 - limit.usedPercent);
            cells.push_back({limit.Label(), Percent(left / 100) + " left", left / 100, limit.usedPercent, reset(limit.resetsAt)});
        }
    }

    AddHit({.area = band, .act = [this, band, id = session.id] {
        Host().RefreshAccounts();
        OpenPopover({band.x + Px(8), band.y, Px(380), band.h}, Px(380), [this, id](Rect& at) { UsageDetails(at, id); });
    }, .tip = "Show the account's usage", .role = Role::Button, .name = "Usage"});
    Sign(icons::kUp, band.CutRight(Px(38)), 9.5f, theme::kFaint);
    band.CutLeft(Px(14));
    Sign(look.icon, band.CutLeft(Px(13)), 12.5f, look.color);
    band.CutLeft(Px(6));
    const std::string model = usage ? usage->ModelLine(name) : name;
    const float modelWidth = std::min(band.w, canvas_->Measure(model, Style(12).Medium()).x + 1);
    canvas_->Text(model, band.CutLeft(modelWidth), Style(12).Medium(), theme::kText.Faded(0.9f));
    band.CutLeft(Px(14));
    // As many as there is room for, whole; how many are left out is said.
    const float cellWidth = Px(132 + 28) + 1;
    const size_t fits = std::min(cells.size(), size_t(std::max(0.0f, band.w / cellWidth)));
    for (size_t index = 0; index < fits; ++index) {
        const Cell& cell = cells[index];
        divide(band);
        Rect inside = band.CutLeft(cellWidth - 1).Inset(Px(14), 0);
        const Rect words{inside.x, inside.y + Px(9), inside.w, Px(15)};
        canvas_->Text(cell.label, words, Style(10.5f), theme::kDim);
        canvas_->Text(cell.value, words, Style(11.5f).Medium().Aligned(Align::End), UsedColor(cell.used));
        Rect foot{inside.x, words.Bottom() + Px(3), inside.w, Px(13)};
        if (!cell.note.empty()) {
            const float width = canvas_->Measure(cell.note, Style(10)).x + 1;
            canvas_->Text(cell.note, foot.CutRight(width), Style(10), theme::kFaint);
            foot.CutRight(Px(6));
        }
        DrawMeter({foot.x, std::round(foot.Center().y - Px(1.5f)), foot.w, Px(3)}, cell.fill, cell.used);
    }
    if (fits < cells.size()) band.CutLeft(Px(8)), canvas_->Text("+" + std::to_string(cells.size() - fits), band, Style(11).Medium(), theme::kFaint);
}

void Window::UsageDetails(Rect& at, SessionId id) {
    HostModel& host = Host();
    const SessionInfo* session = host.Find(id);
    if (!session) return Label(at, "The session is over.", Style(12).Wrapped(), theme::kDim);
    const std::string agent = session->AgentId();
    const auto look = icons::Agent(agent);
    const AccountUsage* account = host.Account(agent);
    const double now = Now();
    Rect head = at.CutTop(Px(22));
    Sign(look.icon, head.CutLeft(Px(16)), 15, look.color, theme::kSheet);
    head.CutLeft(Px(8));
    IconButton(head.CutRight(Px(24)), icons::kRefresh, 12, "Ask again", [this] { Host().RefreshAccounts(); });
    const std::string name = host.AgentName(agent);
    canvas_->Text(name, head.CutLeft(canvas_->Measure(name, Style(13).Strong()).x + Px(9)), Style(13).Strong(), theme::kText);
    if (account && account->plan) {
        const Rect pill{head.x, head.y + Px(2), canvas_->Measure(*account->plan, Style(11).Medium()).x + Px(15), Px(18)};
        canvas_->Round(pill, Px(9), Color::White(0.08f));
        canvas_->Text(*account->plan, pill, Style(11).Medium().Aligned(Align::Middle), theme::kDim);
    }
    const auto section = [&](const std::string& title) { at.CutTop(Px(16)), Label(at, UpperCased(title), Style(10.5f).Strong().Wrapped(), theme::kDim, Px(8)); };
    const auto fact = [&](const std::string& label, const std::string& value) {
        const Rect row = at.CutTop(Px(20));
        Read(label + ", " + value, row);
        canvas_->Text(label, row, Style(12), theme::kDim);
        canvas_->Text(value, row, Style(12).Aligned(Align::End), theme::kText);
        at.CutTop(Px(3));
    };
    const auto meter = [&](const std::string& title, const std::string& text, double used, double fill, const std::string& caption) {
        const Rect row = at.CutTop(Px(18));
        Read(title + ", " + text, row);
        canvas_->Text(title, row, Style(12), theme::kText);
        canvas_->Text(text, row, Style(12).Medium().Aligned(Align::End), UsedColor(used));
        at.CutTop(Px(4));
        DrawMeter(at.CutTop(Px(6)), fill, used);
        at.CutTop(Px(4));
        if (!caption.empty()) Label(at, caption, Style(11).Wrapped(), theme::kDim);
        at.CutTop(Px(9));
    };
    if (const auto& usage = session->usage; usage && (usage->model || usage->contextTokens)) {
        section("This session");
        if (usage->model) fact("Model", *usage->model);
        if (usage->effort) fact("Thinking", *usage->effort);
        if (usage->contextTokens) {
            const auto fraction = usage->ContextFraction();
            if (fraction) meter("Context", Percent(*fraction) + " used", *fraction * 100, *fraction, ShortTokens(*usage->contextTokens) + " of " + ShortTokens(*usage->contextWindow) + " tokens");
            else fact("Context", ShortTokens(*usage->contextTokens) + " tokens");
        }
    }
    if (account) {
        for (size_t index = 0; index < account->groups.size(); ++index) {
            const AccountUsageGroup& group = account->groups[index];
            section(group.title.value_or(index == 0 ? "Account limits" : "More limits"));
            if (group.note) Label(at, *group.note, Style(11).Wrapped(), theme::kDim, Px(8));
            for (const AccountLimit& limit : group.limits) {
                std::string caption = limit.detail.value_or("");
                if (limit.resetsAt) caption += (caption.empty() ? "" : " · ") + LongReset(*limit.resetsAt, now);
                meter(limit.title, account->PercentText(limit), limit.usedPercent, (account->showsRemaining ? limit.LeftPercent() : limit.usedPercent) / 100, caption);
            }
        }
        if (!account->notes.empty()) {
            section("Account");
            for (const AccountUsageNote& note : account->notes) fact(note.label, note.value);
        }
        at.CutTop(Px(8));
        if (account->problem) SignLabel(at, icons::kWarning, *account->problem, 11, theme::kAmber, theme::kAmber, Px(8));
        Label(at, "From " + ServiceOf(agent) + ", " + When(account->fetchedAt, now) + ".", Style(10).Wrapped(), theme::kFaint);
    } else if (session->usage && !session->usage->limits.empty()) {
        section("Account limits");
        for (const UsageLimit& limit : session->usage->limits) {
            const double left = std::max(0.0, 100 - limit.usedPercent);
            meter(limit.Label() + " limit", Percent(left / 100) + " left", limit.usedPercent, left / 100, limit.resetsAt ? LongReset(*limit.resetsAt, now) : "");
        }
    } else {
        at.CutTop(Px(14));
        Label(at, "The account's limits are not known yet.", Style(12).Wrapped(), theme::kDim);
    }
}

void Window::LinkDetails(Rect& at, SessionId id) {
    HostModel& host = Host();
    const SessionInfo* session = host.Find(id);
    if (!session || !session->link) return Label(at, "The agent is not running.", Style(12).Wrapped(), theme::kDim);
    const auto& hooks = session->link->hooks;
    Label(at, session->link->Summary(), Style(13).Strong().Wrapped(), theme::kText, Px(10));
    const Rect row = at.CutTop(Px(20));
    canvas_->Text("Hooks", row, Style(12), theme::kDim);
    canvas_->Text(!hooks ? "Checking…" : *hooks ? "Heard" : "Not heard", row, Style(12).Medium().Aligned(Align::End), !hooks ? theme::kDim : *hooks ? theme::kGreen : theme::kOrange);
    if (hooks == false) {
        at.CutTop(Px(8));
        Label(at, "No hook event received after the first message. If the agent has responded, check Agent Hooks in Settings on the computer it runs on.", Style(12).Wrapped(), theme::kDim, Px(8));
        Label(at, "Settings > Agent Hooks on " + ComputerName() + " adds them to the agent's own configuration.", Style(12).Wrapped(), theme::kDim, Px(10));
        const ButtonWords open{.label = "Agent Hooks…"};
        Button(at.CutTop(ButtonHeight(Size::Small)).CutLeft(ButtonWidth(open, Size::Small)), open, Look::Raised, [this] { popover_.reset(), ShowSettings(SettingsTab::Hooks); }, true, Size::Small);
    }
    if (!session->agent) at.CutTop(Px(8)), Label(at, host.AgentName(session->AgentId()) + ", started by hand in this shell.", Style(11).Wrapped(), theme::kDim);
}

// ---- What agents told

void Window::DrawNotices(const Rect& area) {
    // They come from above and go there, and those under them make room.
    constexpr float kSlides = 200;
    const auto& all = Host().Notices().All();
    const auto isIn = [](const auto& those, uint64_t id) { return std::any_of(those.begin(), those.end(), [id](const auto& one) { return one.notice.id == id; }); };
    const ULONGLONG now = GetTickCount64();
    BOOL moves = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &moves, 0);
    for (auto& [shown, y] : drawnNotices_)
        if (moves && !isIn(all, shown.notice.id)) goingNotices_.push_back({shown, y, now});
    drawnNotices_.clear(), noticePlaces_.clear();
    std::erase_if(goingNotices_, [&](const GoingNotice& one) { return float(now - one.since) >= kSlides || isIn(all, one.shown.notice.id); });
    const float width = std::min(Px(560), area.w - Px(24)), x = std::round(area.Center().x - width / 2), 
                // The bar one finds with stays free: it is being typed in.
                top = std::max(area.y, findBar_.Bottom()) + Px(10);
    for (const GoingNotice& one : goingNotices_) {
        const float part = float(now - one.since) / kSlides;
        canvas_->Fade(1 - part);
        Rect at{x, top + one.y - part * Px(40), width, 0};
        // On its way out it answers to nothing any more.
        const size_t hits = hits_.size(), controls = controls_.size();
        DrawNotice(one.shown, at);
        hits_.resize(hits);
        controls_.erase(controls_.begin() + ptrdiff_t(controls), controls_.end());
        canvas_->Fade(1);
        Move(10);
    }
    if (all.empty()) {
        openNotices_.clear(), noticesScroll_ = 0;
        return;
    }
    std::erase_if(openNotices_, [&](const auto& one) { return !isIn(all, one.first); });
    std::vector<float> places;
    float height = 0;
    for (const auto& shown : all) places.push_back(height), height += NoticeHeight(shown, width) + Px(8);
    const float most = std::max(Px(80), area.h * 0.7f);
    noticesArea_ = {x, top, width, std::min(height, most)};
    noticesOverflow_ = std::max(0.0f, height - most);
    noticesScroll_ = std::clamp(noticesScroll_, 0.0f, noticesOverflow_);
    if (noticesOverflow_ > 0) canvas_->Clip(noticesArea_), hitClip_ = noticesArea_;
    for (size_t index = 0; index < all.size(); ++index) {
        const std::string name = "notice " + std::to_string(all[index].notice.id);
        const float y = Eased(name, places[index] - Px(40), places[index], kSlides);
        canvas_->Fade(Eased(name + " shown", 0, 1, kSlides));
        Rect at{x, top + y - noticesScroll_, width, 0};
        DrawNotice(all[index], at);
        canvas_->Fade(1);
        drawnNotices_.emplace_back(all[index], y - noticesScroll_);
    }
    if (noticesOverflow_ > 0) canvas_->Unclip(), hitClip_.reset(), ScrollBar(noticesArea_, noticesScroll_, noticesOverflow_);
}

void Window::DrawNotice(const FloatingNotices::Shown& shown, Rect& at) {
    const AgentNotice& notice = shown.notice;
    const bool isDone = notice.state.kind == AgentState::Kind::Done, isMuted = canvas_->IsMuted();
    const Color color = isDone ? theme::kGreen : theme::kOrange;
    const wchar_t* sign = isDone ? icons::kDone : notice.state.kind == AgentState::Kind::Asking ? icons::kAsks : icons::kNeedsLeave;
    const TextStyle title = Style(12).Medium(), text = Style(11).Wrapped();
    const auto opened = openNotices_.find(notice.id);
    const bool isOpened = opened != openNotices_.end();

    // What it can be answered with stands at the right of what it says, as on the Mac.
    const ButtonWords dismiss{.label = "Dismiss", .spoken = "Dismiss, " + notice.name}, open{.label = "Open", .spoken = "Open " + notice.name};
    const ButtonWords more{.label = isOpened ? "Show Less" : "Show All", .tip = isOpened ? "Show the end of what the agent said" : "Show all of what the agent said"};
    const float gap = Px(8), count = Px(26), sides = Px(12), signs = Px(24);
    float buttons = ButtonWidth(dismiss, Size::Small) + gap + ButtonWidth(open, Size::Small);
    if (shown.goes) buttons += count + gap;
    const auto roomWith = [&](bool hasMore) { return std::max(Px(120), at.w - sides * 2 - signs - gap - buttons - (hasMore ? ButtonWidth(more, Size::Small) + gap : 0)); };
    const float line = canvas_->Measure("A", text).y;
    const auto height = [&](const std::string& words, float width) { return words.empty() ? 0 : canvas_->Measure(words, text, width).y; };
    const bool isCut = notice.IsDetailCut() || height(notice.Full(), roomWith(false)) > line * 6.5f;
    const float room = roomWith(isCut);
    std::string words = isOpened || !isCut ? notice.Full() : "…" + notice.Detail();
    // Its end is where an agent comes to the point, so it is the beginning that is left out.
    for (size_t kept = Length(notice.Detail()); !isOpened && kept > 20 && height(words, room) > line * 6.5f;) words = "…" + Suffix(notice.Detail(), kept = kept * 9 / 10);
    const float whole = height(words, room);
    const float detail = isOpened ? std::min(whole, Px(220)) : whole;
    const Rect card = at.CutTop(Px(9) * 2 + std::max(ButtonHeight(Size::Small), Px(18) + (detail > 0 ? detail + Px(2) : 0)));
    canvas_->Shadow(card, Px(10), Px(8));
    if (!isMuted) covers_.push_back(card);
    canvas_->Round(card, Px(10), theme::kPanel);
    canvas_->Round(card, Px(10), color.Faded(0.14f));
    canvas_->Outline(card, Px(10), 1, color.Faded(0.45f));
    const auto show = [this, id = notice.session] {
        if (const SessionInfo* session = Host().Find(id)) ShowPlace(Place::Sessions, false), Host().Select(*session);
    };
    const std::string headline = notice.name + " " + notice.Why();
    if (!isMuted) noticePlaces_.emplace_back(notice.id, card), IsPointerIn(card);
    // What it says can be copied: it cannot be marked, as everything here is drawn.
    AddHit({.area = card, .act = show, .menu = CopyMenu(words.empty() ? headline : notice.Full())});
    Read(headline + (words.empty() ? "" : ". " + words), card);

    Rect inside = card.Inset(sides, Px(9));
    Sign(sign, {inside.x, inside.y, Px(15), Px(18)}, 14, color);
    inside.CutLeft(signs);
    const Rect head{inside.x, inside.y, room, Px(18)};
    canvas_->Text(CutMiddle(headline, title, room), head, title, theme::kText);
    if (canvas_->Measure(headline, title).x > room) AddHit({.area = head, .act = show, .menu = CopyMenu(notice.Full()), .tip = headline});
    if (detail > 0) {
        const Rect said{inside.x, head.Bottom() + Px(2), room, detail};
        float scroll = 0;
        if (isOpened && !isMuted) {
            OpenNotice& kept = opened->second;
            kept.area = said, kept.overflow = std::max(0.0f, whole - detail);
            scroll = kept.scroll = std::clamp(kept.scroll, 0.0f, kept.overflow);
        }
        canvas_->Clip(said);
        canvas_->Text(words, {said.x, said.y - scroll, room, whole + line}, text, theme::kDim);
        canvas_->Unclip();
    }
    Rect row{inside.x, inside.y, card.Right() - sides - inside.x, ButtonHeight(Size::Small)};
    ButtonIn(row, dismiss, Look::Raised, [this, id = notice.id] { Host().DismissNotice(id); }, true, Size::Small);
    ButtonIn(row, open, Look::Raised, show, true, Size::Small);
    if (shown.goes) {
        const int left = std::max(0, int(std::ceil(*shown.goes - Now())));
        const Rect seconds = row.CutRight(count);
        canvas_->Text(std::to_string(left) + "s", seconds, Style(11).Aligned(Align::End), theme::kDim);
        AddHit({.area = seconds, .act = show, .tip = "Closes in " + std::to_string(left) + (left == 1 ? " second" : " seconds")});
        row.CutRight(gap);
    }
    if (isCut)
        ButtonIn(row, more, Look::Raised, [this, id = notice.id] {
            if (!openNotices_.erase(id)) openNotices_[id] = {};
            Changed();
        }, true, Size::Small);
    if (shown.goes) {
        // How long it still stays, running out along its foot.
        const float left = float(std::clamp((*shown.goes - Now()) / Host().Notices().Stays(), 0.0, 1.0));
        canvas_->Round({card.x + Px(10), card.Bottom() - Px(3), (card.w - Px(20)) * left, Px(2)}, Px(1), color.Faded(0.7f));
    }
}

}
