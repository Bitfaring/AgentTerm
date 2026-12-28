#include <windows.h>

#include <shellapi.h>
#include <shobjidl.h>

#include <algorithm>
#include <cmath>
#include <thread>

#include "Channel.h"
#include "Files.h"
#include "Firewall.h"
#include "Icons.h"
#include "QrCode.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr float kTitleHeight = 48, kWindowButton = 46;
/// The well that rows of a panel stand in.
constexpr Color kWell = Color::Argb(0x38000000);

std::wstring HostProgram() { return (ProgramDirectory() / "agenttermd.exe").wstring(); }

/// "4:55"
std::string Minutes(double seconds) {
    const int left = std::max(0, int(std::ceil(seconds)));
    const std::string rest = std::to_string(left % 60);
    return std::to_string(left / 60) + (rest.size() < 2 ? ":0" : ":") + rest;
}

}

// ---- What stands in front of the window

void Window::OpenPanel(Panel panel) {
    if (panel_ != Panel::None) ClosePanel();
    panel_ = panel;
    panelScroll_ = 0;
    menu_.reset();
    popover_.reset();
    focused_.clear();
    if (panel == Panel::Onboarding) hidesOnboarding_ = false, asksReporting_ = reports_.ShouldAsk(), offered_ = {.usage = true, .crashes = true}, ShowStep(0);
    if (panel == Panel::PairDevice) {
        pairingSeconds_ = 0;
        isPairingCounted_ = false;
        justPaired_.clear();
        allowProblem_.clear();
        knownDevices_.clear();
        for (const DeviceInfo& device : local_->Devices()) knownDevices_.push_back(device.id);
        local_->CheckWays();
        local_->AskForCode();
        CheckFirewall();
    }
    if (panel == Panel::PairComputer) pairProblem_.clear();
    if (panel == Panel::AddFolder) Host().Browse(std::nullopt);
    if (panel == Panel::Install) hasLookedAgain_ = false;
    Changed();
}

void Window::ClosePanel() {
    // A code nobody is looking at is good for nobody.
    if (panel_ == Panel::PairDevice) local_->DropCode();
    pairing_.reset();
    panel_ = Panel::None;
    focused_.clear();
    DropField(Field::Link);
    SetFocus(window_);
    Changed();
}

void Window::DrawSheet(const Rect& box, const Rect& whole, bool hasShade, std::function<void()> beside) {
    if (hasShade) canvas_->Fill(whole, theme::kShade);
    hits_.clear();
    placed_.clear();
    controls_.clear();
    const std::function<void(Point)> menu = [beside](Point) { beside(); };
    AddHit({.area = whole, .act = std::move(beside), .menu = hasShade ? nullptr : menu, .isInstant = true});
    // What is under it is drawn, and out of reach but for closing the window.
    if (hasShade) AddHit({.area = {whole.w - Px(kWindowButton), 0, Px(kWindowButton), Px(kTitleHeight)}, .act = [this] { PostMessageW(window_, WM_CLOSE, 0, 0); }});
    canvas_->Shadow(box, Px(10), Px(hasShade ? 16.0f : 10.0f));
    canvas_->Round(box, Px(10), theme::kSheet);
    canvas_->Outline(box, Px(10), 1, theme::kSheetEdge);
    AddHit({.area = box});
}

void Window::DrawPanel() {
    if (panel_ == Panel::Onboarding) return DrawOnboarding();
    const Rect whole = Whole();
    constexpr float kWidths[] = {0, 620, 460, 440, 540};
    const bool isFolders = panel_ == Panel::AddFolder;
    const float padding = Px(panel_ == Panel::PairDevice ? 28.0f : isFolders ? 18.0f : 22.0f), above = Px(isFolders ? 14.0f : 18.0f);
    const float width = std::min(Px(kWidths[size_t(panel_)]), whole.w - Px(24)), room = width - padding * 2;
    const float buttons = ButtonHeight(Size::Usual);
    // What it is stays in sight, whatever is scrolled under it.
    const auto title = [this](Rect& at) { PanelTitle(at); };
    const float head = HeightOf(room, title);
    const auto draw = [this](Rect& at) {
        switch (panel_) {
        case Panel::PairDevice: return PairDevicePanel(at);
        case Panel::PairComputer: return PairComputerPanel(at);
        case Panel::AddFolder: return AddFolderPanel(at);
        case Panel::Install: return InstallPanel(at);
        case Panel::Onboarding: case Panel::None: return;
        }
    };
    const float used = HeightOf(room, draw);
    // As large with few folders in it as with many.
    const float height = std::min(whole.h - Px(48), isFolders ? Px(420) : head + used + above + buttons + padding * 2);
    const Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    // A click beside it is no way out: what was typed or shown would go by a slip.
    DrawSheet(box, whole, true, nullptr);
    // What is long scrolls between the edge and the buttons, which stay in sight.
    Rect heading{box.x + padding, box.y + padding, room, head};
    title(heading);
    const Rect inside{box.x, box.y + padding + head, box.w, height - head - padding * 2 - above - buttons};
    if (isFolders)
        for (const float line : {inside.y, inside.Bottom()}) canvas_->Fill({box.x, std::round(line), box.w, 1}, theme::kHairline);
    if (isFolders && !Host().Directory()) Loading("folders", "Loading the folders…", inside, std::nullopt, [this] { Host().Browse(std::nullopt); });
    ScrollIn(inside, used, panelScroll_, panelOverflow_, [&] {
        Rect at{box.x + padding, inside.y - panelScroll_, room, used};
        draw(at);
    });
    PanelButtons({box.x + padding, inside.Bottom() + above, room, buttons});
}

void Window::PanelTitle(Rect& at) {
    switch (panel_) {
    case Panel::PairDevice: return Label(at, "Pair a Device", Style(18).Strong().Wrapped().Aligned(Align::Middle), theme::kText, Px(18));
    case Panel::PairComputer: return Label(at, "Pair with Another Computer", Style(17).Strong().Wrapped(), theme::kText, Px(10));
    case Panel::AddFolder: {
        Label(at, "Add a Folder on " + ComputerName(), Style(15).Strong().Wrapped(), theme::kText, Px(4));
        const auto& listing = Host().Directory();
        const TextStyle path = Style(11).Code();
        const Rect line = at.CutTop(Px(16));
        if (listing) Read(listing->path, line), canvas_->Text(CutStart(listing->path, path, line.w), line, path, theme::kDim);
        return void(at.CutTop(Px(10)));
    }
    case Panel::Install: {
        const std::string name = "Install " + Host().AgentName(installing_);
        const auto look = icons::Agent(installing_);
        Rect head = at.CutTop(Px(24));
        Read(name, head);
        Sign(look.icon, head.CutLeft(Px(20)), 19, look.color, theme::kSheet);
        head.CutLeft(Px(10));
        canvas_->Text(name, head, Style(16).Strong(), theme::kText);
        return void(at.CutTop(Px(14)));
    }
    case Panel::Onboarding: case Panel::None: return;
    }
}

void Window::DrawPopover() {
    const Rect whole = Whole();
    const float padding = Px(18), width = std::min(popover_->width, whole.w - Px(16));
    const auto draw = popover_->draw;
    const float used = HeightOf(width - padding * 2, draw) + padding * 2, height = std::min(whole.h - Px(16), used);
    const Rect above = popover_->above;
    Rect box{std::round(std::clamp(above.Center().x - width / 2, Px(8), std::max(Px(8), whole.w - width - Px(8)))), std::round(std::max(Px(8), above.y - height - Px(6))), width, height};
    DrawSheet(box, whole, false, [this] { popover_.reset(), Changed(); });
    ScrollIn(box, used, popover_->scroll, popover_->overflow, [&] {
        Rect at = box.Inset(padding);
        at.y -= popover_->scroll;
        draw(at);
    });
}

void Window::DrawQuestion() {
    const Rect whole = Whole();
    const float width = std::min(Px(400), whole.w - Px(24)), padding = Px(22);
    const auto draw = [this](Rect& at) {
        Label(at, question_->title, Style(15).Strong().Wrapped(), theme::kText, Px(8));
        Label(at, question_->text, Style(12).Wrapped(), theme::kDim, Px(20));
    };
    const float height = HeightOf(width - padding * 2, draw) + ButtonHeight(Size::Usual) + padding * 2;
    const Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    const auto cancel = [this] { question_.reset(); Changed(); };
    DrawSheet(box, whole, true, nullptr);
    Rect at = box.Inset(padding);
    draw(at);
    Rect row = at.CutTop(ButtonHeight(Size::Usual));
    const auto act = [this] {
        const auto work = std::move(question_->act);
        question_.reset();
        work();
        Changed();
    };
    ButtonIn(row, {.label = question_->action}, question_->isDestructive ? Look::Destructive : Look::Main, act);
    ButtonIn(row, {.label = "Cancel"}, Look::Raised, cancel);
    defaultAct_ = question_->isDestructive ? nullptr : std::function<void()>(act);
}

void Window::DrawFailure() {
    const Rect whole = Whole();
    const float width = std::min(Px(400), whole.w - Px(24)), padding = Px(22);
    const auto draw = [this](Rect& at) {
        Label(at, "AgentTerm", Style(15).Strong().Wrapped(), theme::kText, Px(8));
        Label(at, failure_, Style(12).Wrapped(), theme::kDim, Px(20));
    };
    const float height = HeightOf(width - padding * 2, draw) + ButtonHeight(Size::Usual) + padding * 2;
    const Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    DrawSheet(box, whole, true, nullptr);
    Rect at = box.Inset(padding);
    draw(at);
    Rect row = at.CutTop(ButtonHeight(Size::Usual));
    const auto close = [this] { failure_.clear(), Changed(); };
    ButtonIn(row, {.label = "OK"}, Look::Main, close);
    defaultAct_ = close;
}

void Window::DrawMenu() {
    const Rect whole = Whole();
    Menu& menu = *menu_;
    const float rowHeight = Px(28), lineHeight = Px(9), padding = Px(5);
    float width = std::max(menu.width, Px(180)), height = 0;
    bool hasIcons = false;
    for (const MenuItem& item : menu.items) {
        height += item.isSeparator ? lineHeight : rowHeight;
        hasIcons |= item.icon != nullptr;
        width = std::max(width, canvas_->Measure(item.label, Style(13)).x + (item.keys.empty() ? 0 : canvas_->Measure(item.keys, Style(12)).x + Px(24)) + Px(66));
    }
    width = std::min(width, whole.w - Px(16));
    const float most = whole.h - Px(16);
    menu.overflow = std::max(0.0f, height + padding * 2 - most);
    menu.scroll = std::clamp(menu.scroll, 0.0f, menu.overflow);
    Rect box{menu.below.x, menu.below.Bottom() + Px(4), width, std::min(most, height + padding * 2)};
    box.x = std::round(std::clamp(box.x, Px(8), std::max(Px(8), whole.w - width - Px(8))));
    if (box.Bottom() > whole.h - Px(8)) box.y = std::max(Px(8), menu.below.h > 0 && menu.below.y - box.h - Px(4) > 0 ? menu.below.y - box.h - Px(4) : whole.h - Px(8) - box.h);
    DrawSheet(box, whole, false, [this] { menu_.reset(); Changed(); });
    if (std::exchange(menu.isFollowing, false) && menu.chosen >= 0) {
        float top = padding;
        for (size_t index = 0; index < size_t(menu.chosen); ++index) top += menu.items[index].isSeparator ? lineHeight : rowHeight;
        menu.scroll = std::clamp(menu.scroll, std::max(0.0f, top + rowHeight + padding - box.h), std::max(0.0f, top - padding));
    }
    canvas_->Clip(box.Inset(0, Px(2)));
    hitClip_ = box;
    Rect at = box.Inset(padding);
    at.y -= menu.scroll;
    for (size_t index = 0; index < menu.items.size(); ++index) {
        const MenuItem& item = menu.items[index];
        if (item.isSeparator) {
            const Rect line = at.CutTop(lineHeight);
            canvas_->Fill({line.x + Px(8), std::round(line.Center().y), line.w - Px(16), 1}, Color::White(0.12f));
            continue;
        }
        Rect row = at.CutTop(rowHeight);
        const bool isOver = item.isEnabled && (menu.chosen >= 0 ? menu.chosen == int(index) : IsOver(row));
        if (isOver) canvas_->Round(row, Px(5), theme::kAccent);
        if (item.isEnabled)
            AddHit({.area = row, .act = [this, index] { ChooseItem(index); }, .role = Role::Item, .name = item.label, .isOn = item.icon == icons::kCheck || menu.chosen == int(index)});
        const Color text = !item.isEnabled ? theme::kFaint : isOver ? Color::Rgb(0xFFFFFF) : theme::kText;
        row = row.Inset(Px(10), 0);
        if (hasIcons) {
            if (item.icon) Sign(item.icon, Rect(row).CutLeft(Px(16)), 13, isOver ? text : theme::kDim, theme::kSheet);
            row.CutLeft(Px(24));
        }
        if (!item.keys.empty()) canvas_->Text(item.keys, row, Style(12).Aligned(Align::End), isOver ? text : theme::kFaint);
        canvas_->Text(item.label, row, Style(13), text);
    }
    canvas_->Unclip();
    hitClip_.reset();
}

/// What stands at the foot of a panel, the last of them at the right.
void Window::PanelButtons(Rect row) {
    HostModel& host = Host();
    const auto close = [this] { ClosePanel(); };
    switch (panel_) {
    case Panel::PairDevice: {
        const ButtonWords done{.label = "Done"};
        const float width = ButtonWidth(done);
        Button({std::round(row.Center().x - width / 2), row.y, width, row.h}, done, Look::Main, close);
        defaultAct_ = close;
        return;
    }
    case Panel::PairComputer: {
        const bool isTrying = pairing_ && pairing_->State() == HostLink::State::Connecting, canPair = !isTrying && !Trim(FieldText(Field::Link)).empty();
        const auto pair = [this] { PairComputer(FieldText(Field::Link)); };
        ButtonIn(row, {.label = "Pair"}, Look::Main, pair, canPair);
        ButtonIn(row, {.label = "Cancel"}, Look::Raised, close);
        if (canPair) defaultAct_ = pair;
        return;
    }
    case Panel::AddFolder: {
        const auto add = [this] {
            if (const auto& now = Host().Directory()) Host().AddFolder(now->path);
            ClosePanel();
        };
        ButtonIn(row, {.label = "Add This Folder"}, Look::Main, add, host.Directory().has_value());
        ButtonIn(row, {.label = "Cancel"}, Look::Raised, close);
        if (host.Directory()) defaultAct_ = add;
        return;
    }
    case Panel::Install: {
        const AgentInfo* agent = nullptr;
        if (host.Agents())
            for (const AgentInfo& one : *host.Agents())
                if (one.id == installing_) agent = &one;
        const auto guide = InstallGuide::For(installing_, host.AgentName(installing_), host.IsWindows());
        const ButtonWords shut{.label = "Close"};
        Button(row.CutLeft(ButtonWidth(shut)), shut, Look::Raised, close);
        if (agent && agent->path) {
            const auto start = [this, id = installing_] {
                ClosePanel();
                if (Host().Agents())
                    for (const AgentInfo& one : *Host().Agents())
                        if (one.id == id) return Start(&one);
            };
            ButtonIn(row, {.label = "Start " + agent->name}, Look::Main, start);
            defaultAct_ = start;
            return;
        }
        if (!guide) return;
        const auto install = [this, guide = *guide] {
            ClosePanel();
            ShowPlace(Place::Sessions, false);
            Host().LaunchTyped("Install " + guide.name, guide.command);
        };
        ButtonIn(row, {.label = "Install in a New Shell", .tip = "Open a shell on " + ComputerName() + " with the command typed in, not run: press Return there to run it"}, Look::Main, install, host.State() == HostLink::State::Connected);
        if (host.State() == HostLink::State::Connected) defaultAct_ = install;
        ButtonIn(row, {.label = "Look Again", .tip = "Look for " + guide->name + " on " + ComputerName() + " again, once it is installed"}, Look::Raised, [this] { hasLookedAgain_ = true, Host().RefreshAgents(), Changed(); }, !host.IsLookingForAgents());
        return;
    }
    case Panel::Onboarding: case Panel::None: return;
    }
}

// ---- Pairing a device with this PC

void Window::PairDevicePanel(Rect& at) {
    HostModel& host = *local_;
    if (host.State() != HostLink::State::Connected) return Label(at, "Starting the AgentTerm host…", Style(13).Wrapped().Aligned(Align::Middle), theme::kDim, Px(8));
    // It cannot be reached at an address of its own: a code shown now may pair nothing.
    for (const PartFailure& failure : host.Failures()) {
        if (failure.part != "listener") continue;
        SignLabel(at, icons::kWarning, failure.Headline() + " " + failure.Details(), 12, theme::kOrange, theme::kOrange, Px(14));
        break;
    }
    // A new device in the list took the code.
    for (const DeviceInfo& device : host.Devices()) {
        if (std::find(knownDevices_.begin(), knownDevices_.end(), device.id) != knownDevices_.end()) continue;
        knownDevices_.push_back(device.id);
        justPaired_ = device.name;
        Post([this] { local_->DropCode(); Changed(); });
    }
    const auto centred = [&](const std::string& text, const TextStyle& style, Color color, float gap) { Label(at, text, style.Wrapped().Aligned(Align::Middle), color, gap); };
    const auto button = [&](const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled = true) {
        const float width = ButtonWidth(words);
        const Rect row = at.CutTop(ButtonHeight(Size::Usual));
        Button({std::round(row.Center().x - width / 2), row.y, width, row.h}, words, look, std::move(act), isEnabled);
    };
    const auto link = host.PairingLink();
    if (!justPaired_.empty()) {
        at.CutTop(Px(8));
        Sign(icons::kDone, at.CutTop(Px(44)), 44, theme::kGreen, theme::kSheet);
        at.CutTop(Px(14));
        centred(justPaired_ + " is paired", Style(13).Strong(), theme::kText, Px(6));
        centred("It can now open this PC's sessions. The code it used no longer works.", Style(12), theme::kDim, Px(14));
        button({.label = "Pair Another Device"}, Look::Raised, [this] { justPaired_.clear(); local_->AskForCode(); Changed(); });
    } else if (isAllowed_ == false) {
        Sign(icons::kShield, at.CutTop(Px(40)), 34, theme::kDim);
        at.CutTop(Px(10));
        centred("Windows keeps other devices from reaching this PC", Style(13).Strong(), theme::kText, Px(6));
        centred("Allow it once. AgentTerm answers only devices you paired, and only from your own network and Tailscale.", Style(12), theme::kDim, Px(14));
        button({.label = isAllowing_ ? "Waiting for your answer…" : "Allow in Windows Firewall…"}, Look::Main, [this] { AllowDevices(); }, !isAllowing_);
        at.CutTop(Px(8));
        centred(allowProblem_.empty() ? "Windows asks for an administrator's consent." : allowProblem_, Style(11), allowProblem_.empty() ? theme::kFaint : theme::kOrange, 0);
    } else if (!isAllowed_) {
        centred("Looking at Windows Firewall…", Style(12), theme::kDim, 0);
    } else if (!link && host.HasCode()) {
        Sign(icons::kUnreachable, at.CutTop(Px(40)), 34, theme::kDim);
        at.CutTop(Px(10));
        centred("No device can reach this PC now", Style(13).Strong(), theme::kText, Px(6));
        centred("Connect this PC to a network, or turn on a way below. The pairing code appears here by itself.", Style(12), theme::kDim, 0);
    } else if (!link || host.CodeEnds() <= Now()) {
        // A new one takes the place of one that is no longer good, by itself.
        if (host.HasCode() && !canvas_->IsMuted()) Post([this] { if (panel_ == Panel::PairDevice && local_->HasCode() && local_->CodeEnds() <= Now()) local_->AskForCode(); });
        centred("Making a code…", Style(12), theme::kDim, 0);
    } else {
        CodePart(at, *link);
    }
    // Done with: how a device gets here is of no more use.
    if (justPaired_.empty()) at.CutTop(Px(18)), WaysPart(at);
    DevicesPart(at);
}

void Window::CodePart(Rect& at, const std::string& link) {
    const float picture = Px(220), border = Px(14), side = picture + border * 2, gap = Px(24);
    // Beside each other, or in a narrow window one under the other.
    const bool isWide = at.w >= side + gap + Px(200);
    Rect left{at.x, at.y, isWide ? side : at.w, 0}, right = isWide ? Rect{at.x + side + gap, at.y, at.w - side - gap, 0} : Rect{};
    if (qr_.first != link) qr_ = {link, deskhub::EncodeQr(link)};
    if (const auto& code = qr_.second; code && !canvas_->IsMuted()) {
        const Rect paper{std::round(left.Center().x - side / 2), std::round(left.y), side, side};
        canvas_->Round(paper, Px(14), Color::Rgb(0xFFFFFF));
        const float module = std::max(1.0f, std::floor(picture / float(code->size))), all = module * float(code->size);
        const Point from{std::round(paper.Center().x - all / 2), std::round(paper.Center().y - all / 2)};
        canvas_->Context()->SetAntialiasMode(D2D1_ANTIALIAS_MODE_ALIASED);
        for (int y = 0; y < code->size; ++y)
            for (int x = 0; x < code->size; ++x)
                if (code->Dark(x, y)) canvas_->Fill({from.x + float(x) * module, from.y + float(y) * module, module, module}, Color::Rgb(0x000000));
        canvas_->Context()->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    }
    left.CutTop(side + Px(10));
    Label(left, "This code works once and expires in " + Minutes(local_->CodeEnds() - Now()) + ".", Style(12).Medium().Wrapped().Aligned(Align::Middle), theme::kText);
    if (!isWide) right = {at.x, left.y + Px(16), at.w, 0};

    bool isLocalOn = false, isTailscaleOn = false;
    for (const RemoteWayState& way : local_->Ways())
        if (way.on && way.readiness == "ready") (way.way == RemoteWay::Local ? isLocalOn : isTailscaleOn) = true;
    const auto step = [&](const std::string& number, const std::string& text) {
        const Rect mark{right.x, right.y, Px(20), Px(20)};
        canvas_->Round(mark, Px(10), Color::White(0.08f));
        canvas_->Text(number, mark, Style(11).Strong().Aligned(Align::Middle), theme::kText);
        Rect words{right.x + Px(30), right.y + Px(1), right.w - Px(30), 0};
        Label(words, text, Style(12.5f).Wrapped(), theme::kText);
        right.CutTop(std::max(Px(20), words.y - right.y) + Px(12));
    };
    step("1", "On an iPhone, open AgentTerm and scan this code. On another computer, copy the link and paste it under Pair with Another Computer, or on a Mac under Pair with Another Mac.");
    step("2", !isLocalOn ? std::string("That device needs Tailscale, signed in to the same account.")
                         : std::string("On the same network nothing else is needed. The first time, let AgentTerm there use the local network. ") +
                (isTailscaleOn ? "Anywhere else, that device needs Tailscale signed in to the same account; AgentTerm switches by itself." : "To connect from anywhere, see Tailscale below."));
    const bool isCopied = WasCopied(link);
    const ButtonWords copy{.label = isCopied ? "Copied" : "Copy Pairing Link", .icon = isCopied ? icons::kCheck : icons::kCopy, .tip = "Copy the link to paste into \"Enter a pairing link\" on the iPhone, or into another computer's AgentTerm"};
    const ButtonWords again{.label = "New Code", .tip = "Replace this code. The old one stops working at once."};
    Rect row = right.CutTop(ButtonHeight(Size::Usual));
    Button(row.CutLeft(ButtonWidth(copy)), copy, Look::Raised, [this] { if (const auto now = local_->PairingLink()) CopyFrom(*now); });
    row.CutLeft(Px(10));
    if (row.w < ButtonWidth(again)) right.CutTop(Px(8)), row = right.CutTop(ButtonHeight(Size::Usual));
    Button(row.CutLeft(ButtonWidth(again)), again, Look::Raised, [this] { local_->AskForCode(); });
    at.CutTop(std::max(left.y, right.y) - at.y + Px(16));
    SignLabel(at, icons::kPrivacy, "The code stops working when this window closes. Until then, whoever has it can pair a device with this PC.", 11.5f, theme::kDim, theme::kDim);
}

void Window::WaysPart(Rect& at) {
    const auto& ways = local_->Ways();
    if (ways.empty()) return;
    Label(at, "WAYS TO THIS PC", Style(10.5f).Strong().Wrapped(), theme::kDim, Px(6));
    const auto draw = [&](Rect& inside) {
        for (size_t index = 0; index < ways.size(); ++index) {
            const RemoteWayState& way = ways[index];
            const bool isLocal = way.way == RemoteWay::Local, isReady = way.on && way.readiness == "ready";
            const std::string reach = isLocal ? "On the same Wi-Fi or wired network" : "From anywhere";
            std::string detail = "Not connected on this PC";
            if (!way.on) detail = "Off";
            else if (isReady) detail = reach + " · " + way.host.value_or("");
            else if (isLocal) detail = "This PC is not on a local network";
            else if (way.readiness == "notInstalled") detail = reach + ". Install Tailscale on both devices and sign in to the same account.";
            else if (way.readiness == "needsLogin") detail = "Sign in to it on this PC";
            if (index > 0) canvas_->Fill({inside.x + Px(34), inside.y, inside.w - Px(34), 1}, theme::kHairline);
            const bool canOpen = !isLocal && way.on && !isReady;
            const ButtonWords open{.label = way.readiness == "notInstalled" ? "Get" : "Open"};
            const float side = Px(32 + 10 + 8) + (canOpen ? ButtonWidth(open, Size::Small) + Px(8) : 0);
            const float room = inside.w - Px(35) - side, height = canvas_->Measure(detail, Style(10.5f).Wrapped(), room).y;
            const Rect row = inside.CutTop(Px(14) + Px(18) + height);
            Sign(isLocal ? icons::kWifi : icons::kGlobe, {row.x + Px(10), row.y, Px(16), row.h}, 14, isReady ? theme::kGreen : theme::kDim);
            Read(WayName(way.way) + ", " + detail, row);
            if (isReady && way.host) AddHit({.area = row, .menu = CopyMenu(*way.host)});
            canvas_->Text(WayName(way.way), {row.x + Px(35), row.y + Px(6), room, Px(18)}, Style(12.5f), theme::kText);
            canvas_->Text(detail, {row.x + Px(35), row.y + Px(24), room, height}, Style(10.5f).Wrapped(), theme::kDim);
            Rect controls = row.Inset(Px(10), 0);
            Switch(controls.CutRight(Px(32)), way.on, [this, one = way.way](bool isOn) { local_->TurnWay(one, isOn); },
                "Whether devices reach this PC over " + WayName(way.way) + ". Only paired ones get an answer, and all of it is encrypted. Turned off, those connected that way are disconnected.", WayName(way.way));
            controls.CutRight(Px(8));
            if (canOpen)
                ButtonIn(controls, open, Look::Raised, [this, isMissing = way.readiness == "notInstalled"] {
                    const std::filesystem::path program = ToPath(Variable("ProgramFiles").value_or("C:/Program Files") + "/Tailscale/tailscale-ipn.exe");
                    ShellExecuteW(window_, L"open", isMissing ? L"https://tailscale.com/download/windows" : program.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                }, true, Size::Small);
        }
    };
    canvas_->Round({at.x, at.y, at.w, HeightOf(at.w, draw)}, Px(9), kWell);
    draw(at);
}

void Window::DevicesPart(Rect& at) {
    const auto& devices = local_->Devices();
    if (devices.empty()) return;
    at.CutTop(Px(18));
    Label(at, "PAIRED DEVICES (" + std::to_string(devices.size()) + ")", Style(10.5f).Strong().Wrapped(), theme::kDim, Px(6));
    const auto draw = [&](Rect& inside) {
        for (size_t index = 0; index < devices.size(); ++index) {
            const DeviceInfo& device = devices[index];
            if (index > 0) canvas_->Fill({inside.x + Px(34), inside.y, inside.w - Px(34), 1}, theme::kHairline);
            const Rect row = inside.CutTop(Px(46));
            Sign(icons::Device(device.kind.value_or("iphone")), {row.x + Px(10), row.y, Px(16), row.h}, 14, device.isConnected ? theme::kGreen : theme::kDim);
            Rect rest = row.Inset(Px(10), 0);
            ButtonIn(rest, {.label = "Remove…", .tip = "Take this device's access away. It has to be paired again to come back.", .spoken = "Remove " + device.name}, Look::Raised, [this, id = device.id, name = device.name] {
                question_ = Question{"Remove “" + name + "”?", "It can no longer reach this PC, and has to be paired again to come back.", "Remove", [this, id] { local_->RemoveDevice(id); }};
                Changed();
            }, true, Size::Small);
            const float room = rest.w - Px(25);
            canvas_->Text(device.name, {row.x + Px(35), row.y + Px(6), room, Px(18)}, Style(12.5f), theme::kText);
            const std::string seen = device.isConnected ? "Connected now" : device.lastSeenAt ? "Last connected " + When(*device.lastSeenAt, Now()) : "Has not connected since it was paired";
            Read(device.name + ", " + seen, row);
            canvas_->Text(seen, {row.x + Px(35), row.y + Px(24), room, Px(15)}, Style(10.5f), theme::kDim);
        }
    };
    canvas_->Round({at.x, at.y, at.w, HeightOf(at.w, draw)}, Px(9), kWell);
    draw(at);
}

void Window::CheckFirewall() {
    // A test has addresses within this PC, which no firewall stands before.
    if (Variable("AGENTTERM_LOCAL_ADDRESS")) {
        isAllowed_ = true;
        return;
    }
    if (std::exchange(isCheckingFirewall_, true)) return;
    // Windows takes its time to say it.
    std::thread([this, post = Box()] {
        const bool isAllowed = firewall::IsAllowed(HostProgram());
        post([this, isAllowed] {
            isCheckingFirewall_ = false;
            if (std::exchange(isAllowed_, isAllowed) != isAllowed) Changed();
        });
    }).detach();
}

void Window::CheckPermissions() {
    CheckFirewall();
    const auto now = notifications_ ? notifications_->IsAllowed() : std::nullopt;
    if (std::exchange(canNotify_, now) != now) Changed();
}

void Window::AllowDevices() {
    isAllowing_ = true;
    Changed();
    std::thread([this, post = Box()] {
        const std::string problem = firewall::AskToAllow(HostProgram());
        const bool isAllowed = firewall::IsAllowed(HostProgram());
        post([this, problem, isAllowed] {
            isAllowing_ = false;
            isAllowed_ = isAllowed;
            allowProblem_ = isAllowed ? std::string() : problem.empty() ? "It was not allowed." : problem;
            if (isAllowed) local_->CheckWays();
            Changed();
        });
    }).detach();
}

// ---- Pairing this PC with another computer

void Window::PairComputerPanel(Rect& at) {
    Label(at, "On the other computer, open AgentTerm and choose Pair Device. Copy the link shown under the code and paste it here. This PC then shows that computer's sessions and folders, as the iPhone app does.", Style(12).Wrapped(), theme::kDim, Px(14));
    PlaceField(Field::Link, at.CutTop(Px(32)));
    at.CutTop(Px(14));
    const bool isTrying = pairing_ && pairing_->State() == HostLink::State::Connecting;
    std::string problem = pairProblem_;
    if (pairing_ && !isTrying && pairing_->State() != HostLink::State::Connected) problem = "Could not pair with " + pairing_->Name() + ". " + pairing_->Reason();
    if (!problem.empty()) SignLabel(at, icons::kWarning, problem, 12, theme::kOrange, theme::kOrange, Px(14));
    if (isTrying) SignLabel(at, icons::kWorking, "Pairing with " + pairing_->Name() + "…", 12, theme::kDim, theme::kDim, Px(14));
    Label(at, "Both have to be on the same network, or both on Tailscale.", Style(11).Wrapped(), theme::kFaint);
}

// ---- Adding a folder

void Window::AddFolder() {
    if (!Host().IsLocal()) return OpenPanel(Panel::AddFolder);
    ComPtr<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) return OpenPanel(Panel::AddFolder);
    dialog->SetOptions(FOS_PICKFOLDERS | FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
    dialog->SetTitle(L"Choose project folders to work in");
    dialog->SetOkButtonLabel(L"Add");
    if (FAILED(dialog->Show(window_))) return;
    ComPtr<IShellItemArray> chosen;
    DWORD count = 0;
    if (FAILED(dialog->GetResults(&chosen)) || FAILED(chosen->GetCount(&count))) return Fail("That folder could not be added.");
    for (DWORD index = 0; index < count; ++index) {
        ComPtr<IShellItem> one;
        wchar_t* path = nullptr;
        if (FAILED(chosen->GetItemAt(index, &one)) || FAILED(one->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
            Fail("That folder could not be added.");
            continue;
        }
        AddFolderAt(ToUtf8(path), index == 0);
        CoTaskMemFree(path);
    }
}

void Window::AddFolderAt(const std::string& path, bool isChosen) { local_->AddFolder(NormalizedPath(path), isChosen); }

void Window::AddFolderPanel(Rect& at) {
    const auto& listing = Host().Directory();
    if (!listing) return;
    at.CutTop(Px(6));
    const auto folder = [&](const std::string& name, const wchar_t* sign, const std::string& path) {
        Rect row = at.CutTop(Px(28));
        if (IsOver(row)) canvas_->Round(row, Px(6), theme::kHover);
        AddHit({.area = row, .act = [this, path] { panelScroll_ = 0; Host().Browse(path); }, .role = Role::Button, .name = name});
        row = row.Inset(Px(8), 0);
        Sign(sign, row.CutLeft(Px(18)), 13, theme::kDim, theme::kSheet);
        row.CutLeft(Px(8));
        Sign(icons::kRight, row.CutRight(Px(12)), 9, theme::kFaint);
        canvas_->Text(name, row, Style(13), theme::kText);
    };
    if (listing->parent) folder("Enclosing Folder", icons::kUpward, *listing->parent);
    for (const std::string& name : listing->folders) folder(name, icons::kFolder, listing->path.ends_with('/') ? listing->path + name : listing->path + "/" + name);
    if (listing->folders.empty()) at.CutTop(Px(10)), Label(at, "No folders in here.", Style(12).Wrapped(), theme::kFaint);
    at.CutTop(Px(6));
}

// ---- Installing an agent

void Window::CommandBox(Rect& at, const std::string& command) {
    const bool isCopied = WasCopied(command);
    const ButtonWords copy{.label = isCopied ? "Copied" : "Copy"};
    const float room = at.w - Px(28) - ButtonWidth(copy, Size::Small), height = canvas_->Measure(command, Style(11.5f).Code().Wrapped(), room).y;
    const Rect box = at.CutTop(std::max(height, ButtonHeight(Size::Small)) + Px(18));
    canvas_->Round(box, Px(7), kWell);
    canvas_->Outline(box, Px(7), 1, theme::kHairline);
    Rect inside = box.Inset(Px(10), 0);
    ButtonIn(inside, copy, Look::Raised, [this, command] { CopyFrom(command); }, true, Size::Small);
    canvas_->Text(command, {inside.x, std::round(box.Center().y - height / 2), room, height}, Style(11.5f).Code().Wrapped(), theme::kText);
}

void Window::InstallPanel(Rect& at) {
    HostModel& host = Host();
    const std::string name = host.AgentName(installing_);
    const auto guide = InstallGuide::For(installing_, name, host.IsWindows());
    if (!guide) return Label(at, "How " + name + " is installed is not known.", Style(13).Wrapped(), theme::kDim);
    Label(at, name + " is not installed on " + ComputerName() + ". Run its maker's install command in a terminal there, then look for it again.", Style(13).Wrapped(), theme::kText, Px(14));
    CommandBox(at, guide->command);
    if (guide->alternative) {
        at.CutTop(Px(14));
        Label(at, host.IsWindows() ? "Or with WinGet:" : "Or with Homebrew:", Style(12).Wrapped(), theme::kDim, Px(8));
        CommandBox(at, *guide->alternative);
    }
    at.CutTop(Px(14));
    if (guide->needs) Label(at, *guide->needs, Style(12).Wrapped(), theme::kDim, Px(14));
    const std::string docs = "How its maker says to install it";
    const Rect link{at.x, at.y, canvas_->Measure(docs, Style(12)).x, Px(18)};
    canvas_->Text(docs, link, Style(12), theme::kMeter);
    if (IsOver(link)) canvas_->Fill({link.x, link.Bottom() - Px(1), link.w, 1}, theme::kMeter);
    AddHit({.area = link, .act = [this, address = guide->docs] { ShellExecuteW(window_, L"open", ToWide(address).c_str(), nullptr, nullptr, SW_SHOWNORMAL); }, .tip = guide->docs, .role = Role::Link, .name = docs});
    at.CutTop(link.h);
    bool isFound = false;
    if (host.Agents())
        for (const AgentInfo& one : *host.Agents()) isFound |= one.id == installing_ && one.path;
    if (!isFound && !hasLookedAgain_) return;
    at.CutTop(Px(14));
    if (isFound) SignLabel(at, icons::kDone, name + " is installed.", 13, theme::kGreen, theme::kGreen);
    else if (host.IsLookingForAgents()) SignLabel(at, icons::kWorking, "Looking for " + name + "…", 12, theme::kDim, theme::kDim);
    else Label(at, name + " is still not found. It is looked for where your PATH says: a command that changed your PATH counts once a new shell starts.", Style(12).Wrapped(), theme::kDim);
}

}
