#include <windows.h>

#include <commctrl.h>
#include <shobjidl.h>
#include <windowsx.h>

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

std::wstring HostProgram() { return (ProgramDirectory() / "agenttermd.exe").wstring(); }

/// "4:55"
std::string Minutes(double seconds) {
    const int left = std::max(0, int(seconds));
    const std::string rest = std::to_string(left % 60);
    return std::to_string(left / 60) + (rest.size() < 2 ? ":0" : ":") + rest;
}

}

// ---- Panels in front of the window

void Window::OpenPanel(Panel panel) {
    if (panel_ != Panel::None) ClosePanel();
    panel_ = panel;
    panelScroll_ = 0;
    menu_.reset();
    if (panel == Panel::PairDevice) {
        justPaired_.clear();
        isCopied_ = false;
        allowProblem_.clear();
        knownDevices_.clear();
        for (const DeviceInfo& device : local_->Devices()) knownDevices_.push_back(device.id);
        local_->CheckWays();
        local_->AskForCode();
        CheckFirewall();
    }
    if (panel == Panel::PairComputer) pairProblem_.clear();
    if (panel == Panel::AddFolder) Host().Browse(std::nullopt);
    if (panel == Panel::Settings) SetFieldText(Field::Startup, ReplaceAll(Host().Shell().startup, "\n", "\r\n"));
    Changed();
}

void Window::ClosePanel() {
    KeepStartup();
    // A code nobody is looking at is good for nobody.
    if (panel_ == Panel::PairDevice) local_->DropCode();
    pairing_.reset();
    panel_ = Panel::None;
    DropField(Field::Link);
    DropField(Field::Startup);
    SetFocus(window_);
    Changed();
}

void Window::KeepStartup() {
    if (panel_ != Panel::Settings) return;
    ShellSettings shell = Host().Shell();
    const std::string startup = ReplaceAll(FieldText(Field::Startup), "\r\n", "\n");
    if (startup == shell.startup || Host().State() != HostLink::State::Connected) return;
    shell.startup = startup;
    Host().SetShell(shell);
}

void Window::DrawPanel() {
    RECT client{};
    GetClientRect(window_, &client);
    const Rect whole{0, 0, float(client.right), float(client.bottom)};
    canvas_->Fill(whole, theme::kShade);
    hits_.clear();
    AddHit({.area = whole, .act = [this] { ClosePanel(); }});
    // What is under it is drawn, and out of reach but for moving and closing the window.
    AddHit({.area = {whole.w - Px(46), 0, Px(46), Px(44)}, .act = [this] { PostMessageW(window_, WM_CLOSE, 0, 0); }});

    const float width = std::min(Px(panel_ == Panel::Settings ? 540.0f : 460.0f), whole.w - Px(24)), padding = Px(24);
    const float most = whole.h - Px(48);
    // As high as what was in it the last time it was drawn; drawn again at once when that changed.
    const float footer = Px(32), aboveFooter = Px(16);
    const float height = std::min(most, panelHeight_ + aboveFooter + footer + padding * 2);
    const Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    canvas_->Shadow(box, Px(10), Px(16));
    canvas_->Round(box, Px(10), theme::kPanel);
    canvas_->Outline(box, Px(10), 1, theme::kEdge);
    AddHit({.area = box});

    Rect at = box.Inset(padding);
    panelFooter_ = {at.x, at.Bottom() - footer, at.w, footer};
    // What is long scrolls between the edge and the buttons, which stay in sight.
    const Rect inside{box.x, at.y, box.w, panelFooter_.y - aboveFooter - at.y};
    canvas_->Clip(inside);
    hitClip_ = inside;
    at.y -= panelScroll_;
    const float start = at.y;
    switch (panel_) {
    case Panel::PairDevice: PairDevicePanel(at); break;
    case Panel::Settings: SettingsPanel(at); break;
    case Panel::PairComputer: PairComputerPanel(at); break;
    case Panel::AddFolder: AddFolderPanel(at); break;
    case Panel::None: break;
    }
    const float used = at.y - start;
    panelOverflow_ = std::max(0.0f, used - inside.h);
    const float scroll = std::clamp(panelScroll_, 0.0f, panelOverflow_);
    if (used != panelHeight_ || scroll != panelScroll_) {
        panelHeight_ = used, panelScroll_ = scroll;
        Post([this] { Changed(); });
    }
}

void Window::DrawQuestion() {
    RECT client{};
    GetClientRect(window_, &client);
    const Rect whole{0, 0, float(client.right), float(client.bottom)};
    canvas_->Fill(whole, theme::kShade);
    hits_.clear();
    placed_.clear();
    const float width = std::min(Px(400), whole.w - Px(24)), padding = Px(22);
    const TextStyle title = Style(16).Strong().Wrapped(), text = Style(13).Wrapped();
    const float room = width - padding * 2;
    const float height = canvas_->Measure(question_->title, title, room).y + Px(8) + canvas_->Measure(question_->text, text, room).y + Px(20) + Px(32) + padding * 2;
    const Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    canvas_->Shadow(box, Px(10), Px(16));
    canvas_->Round(box, Px(10), theme::kPanel);
    canvas_->Outline(box, Px(10), 1, theme::kEdge);
    const auto cancel = [this] { question_.reset(); Changed(); };
    AddHit({.area = whole, .act = cancel});
    AddHit({.area = box});
    Rect at = box.Inset(padding);
    Label(at, question_->title, title, theme::kText, Px(8));
    Label(at, question_->text, text, theme::kDim, Px(20));
    Rect row = at.CutTop(Px(32));
    const auto act = [this] {
        const auto work = std::move(question_->act);
        question_.reset();
        work();
        Changed();
    };
    const ButtonWords yes{.label = question_->action}, no{.label = "Cancel"};
    Button(row.CutRight(ButtonWidth(yes)), yes, Look::Destructive, act);
    row.CutRight(Px(8));
    Button(row.CutRight(ButtonWidth(no)), no, Look::Raised, cancel);
    defaultAct_ = act;
}

void Window::OpenMenu(const Rect& below, std::vector<MenuItem> items, float width) {
    menu_ = Menu{below, width, std::move(items)};
    Changed();
}

void Window::DrawMenu() {
    RECT client{};
    GetClientRect(window_, &client);
    const Rect whole{0, 0, float(client.right), float(client.bottom)};
    Menu& menu = *menu_;
    const float rowHeight = Px(32), lineHeight = Px(9), padding = Px(5);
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
    box.x = std::round(std::clamp(box.x, Px(8), whole.w - width - Px(8)));
    if (box.Bottom() > whole.h - Px(8)) box.y = std::max(Px(8), menu.below.h > 0 && menu.below.y - box.h - Px(4) > 0 ? menu.below.y - box.h - Px(4) : whole.h - Px(8) - box.h);
    hits_.clear();
    placed_.clear();
    AddHit({.area = whole, .act = [this] { menu_.reset(); Changed(); }, .menu = [this](Point) { menu_.reset(); Changed(); }});
    canvas_->Shadow(box, Px(8), Px(10));
    canvas_->Round(box, Px(8), theme::kPanel);
    canvas_->Outline(box, Px(8), 1, theme::kEdge);
    AddHit({.area = box});
    canvas_->Clip(box.Inset(0, Px(2)));
    hitClip_ = box;
    Rect at = box.Inset(padding);
    at.y -= menu.scroll;
    for (size_t index = 0; index < menu.items.size(); ++index) {
        const MenuItem& item = menu.items[index];
        if (item.isSeparator) {
            const Rect line = at.CutTop(lineHeight);
            canvas_->Fill({line.x, std::round(line.Center().y), line.w, 1}, theme::kEdge);
            continue;
        }
        Rect row = at.CutTop(rowHeight);
        if (item.isEnabled && IsOver(row)) canvas_->Round(row, Px(5), theme::kHover);
        if (item.isEnabled)
            AddHit({.area = row, .act = [this, index] {
                const auto act = menu_->items[index].act;
                menu_.reset();
                if (act) act();
                Changed();
            }});
        const Color text = item.isEnabled ? theme::kText : theme::kFaint.Faded(0.6f);
        row = row.Inset(Px(10), 0);
        if (hasIcons) {
            if (item.icon) canvas_->Text(item.icon, Rect(row).CutLeft(Px(16)), IconStyle(13), item.icon == icons::kCheck ? theme::kGreen : item.isEnabled ? theme::kDim : text);
            row.CutLeft(Px(26));
        }
        if (!item.keys.empty()) canvas_->Text(item.keys, row, Style(12).Aligned(Align::End), theme::kFaint);
        canvas_->Text(item.label, row, Style(13), text);
    }
    canvas_->Unclip();
    hitClip_.reset();
}

Rect Window::PanelFooter() {
    canvas_->Unclip();
    hitClip_.reset();
    return panelFooter_;
}

void Window::DoneFooter() {
    Rect row = PanelFooter();
    const ButtonWords done{.label = "Done"};
    Button(row.CutRight(ButtonWidth(done)), done, Look::Main, [this] { ClosePanel(); });
    if (panel_ != Panel::Settings) defaultAct_ = [this] { ClosePanel(); };
    else canvas_->Text(std::string(channel::kAppName) + " " + std::string(channel::kVersion), row, Style(12), theme::kFaint);
}

// ---- What is in them

void Window::Switch(const Rect& row, bool isOn, std::function<void(bool)> act) {
    const Rect track{row.Right() - Px(34), std::round(row.Center().y - Px(9)), Px(34), Px(18)};
    canvas_->Round(track, Px(9), isOn ? theme::kBlue : theme::kRaised);
    const float knob = Px(12);
    canvas_->Round({isOn ? track.Right() - knob - Px(3) : track.x + Px(3), track.y + Px(3), knob, knob}, knob / 2, isOn ? theme::kTerminal : theme::kDim);
    AddHit({.area = row, .act = [act = std::move(act), isOn] { act(!isOn); }});
}

Rect Window::SettingRow(Rect& at, const std::string& label, const std::string& note) {
    const float labelWidth = at.w * 0.62f;
    const float noteHeight = note.empty() ? 0 : canvas_->Measure(note, Style(12).Wrapped(), at.w - Px(60)).y;
    Rect row = at.CutTop(Px(38) + noteHeight);
    if (note.empty()) {
        canvas_->Text(label, {row.x, row.y, labelWidth, row.h}, Style(13), theme::kText);
    } else {
        canvas_->Text(label, {row.x, row.y + Px(6), row.w - Px(60), Px(20)}, Style(13), theme::kText);
        canvas_->Text(note, {row.x, row.y + Px(26), row.w - Px(60), noteHeight}, Style(12).Wrapped(), theme::kFaint);
    }
    return row;
}

void Window::Choice(const Rect& at, const std::string& label, std::function<std::vector<MenuItem>()> items) {
    canvas_->Round(at, Px(5), theme::kRaised);
    if (IsOver(at)) canvas_->Round(at, Px(5), theme::kHover);
    Rect inside = at.Inset(Px(10), 0);
    canvas_->Text(icons::kDown, inside.CutRight(Px(14)), IconStyle(9), theme::kDim);
    canvas_->Text(label, inside, Style(13), theme::kText);
    AddHit({.area = at, .act = [this, at, items = std::move(items)] { OpenMenu(at, items(), at.w); }});
}

void Window::PairDevicePanel(Rect& at) {
    HostModel& host = *local_;
    Label(at, "Pair Device", Style(17).Strong().Wrapped(), theme::kText, Px(8));
    if (host.State() != HostLink::State::Connected) {
        Label(at, "Waiting for AgentTerm's background part to start.", Style(13).Wrapped(), theme::kDim);
        return DoneFooter();
    }
    // A new device in the list took the code.
    for (const DeviceInfo& device : host.Devices()) {
        if (std::find(knownDevices_.begin(), knownDevices_.end(), device.id) != knownDevices_.end()) continue;
        knownDevices_.push_back(device.id);
        justPaired_ = device.name;
        Post([this] { local_->DropCode(); Changed(); });
    }
    const auto middleButton = [&](const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled = true) {
        const float width = ButtonWidth(words);
        const Rect row = at.CutTop(Px(32));
        Button({std::round(row.Center().x - width / 2), row.y, width, row.h}, words, look, std::move(act), isEnabled);
    };
    const auto link = host.PairingLink();
    const double left = host.CodeEnds() - Now();
    if (isAllowed_ == false) {
        Label(at, "Windows keeps other devices from reaching this PC until you allow it. AgentTerm then answers only devices you paired, and only from your own network and Tailscale.", Style(13).Wrapped(), theme::kDim, Px(16));
        middleButton({.label = isAllowing_ ? "Waiting for your answer…" : "Allow in Windows Firewall…", .icon = icons::kShield}, Look::Main, [this] { AllowDevices(); }, !isAllowing_);
        at.CutTop(Px(8));
        Label(at, allowProblem_.empty() ? "Windows asks for an administrator's consent." : allowProblem_, Style(12).Wrapped().Aligned(Align::Middle), allowProblem_.empty() ? theme::kFaint : theme::kRed, Px(18));
    } else if (!isAllowed_) {
        Label(at, "Looking at Windows Firewall…", Style(13).Wrapped(), theme::kDim, Px(18));
    } else if (!justPaired_.empty()) {
        Label(at, "Paired with " + justPaired_ + ".", Style(14).Wrapped(), theme::kGreen, Px(14));
        middleButton({.label = "Pair Another Device"}, Look::Raised, [this] { justPaired_.clear(); isCopied_ = false; local_->AskForCode(); Changed(); });
        at.CutTop(Px(18));
    } else if (!link && host.HasCode()) {
        Label(at, "This PC can be reached in none of the ways below. Turn one on, or connect to a network, then try again.", Style(13).Wrapped(), theme::kOrange, Px(14));
        middleButton({.label = "Try Again"}, Look::Raised, [this] { local_->CheckWays(); });
        at.CutTop(Px(18));
    } else if (!link || left <= 0) {
        Label(at, host.HasCode() ? "The code is no longer good." : "Making a code…", Style(13).Wrapped(), theme::kDim, Px(14));
        if (host.HasCode()) middleButton({.label = "New Code"}, Look::Main, [this] { isCopied_ = false; local_->AskForCode(); });
        at.CutTop(Px(18));
    } else {
        Label(at, "On an iPhone, open AgentTerm and scan this code. On a Mac or another PC, copy the link and paste it under “Pair with Another Mac” or “Pair with Another Computer”.", Style(13).Wrapped(), theme::kDim, Px(14));
        if (const auto code = deskhub::EncodeQr(*link)) {
            const int border = 3, modules = code->size + border * 2;
            const float module = std::max(1.0f, std::floor(Px(232) / float(modules))), side = module * float(modules);
            const Rect paper{std::round(at.Center().x - side / 2), std::round(at.y), side, side};
            canvas_->Round(paper, Px(6), Color::Rgb(0xFFFFFF));
            canvas_->Context()->SetAntialiasMode(D2D1_ANTIALIAS_MODE_ALIASED);
            for (int y = 0; y < code->size; ++y)
                for (int x = 0; x < code->size; ++x)
                    if (code->Dark(x, y)) canvas_->Fill({paper.x + float(x + border) * module, paper.y + float(y + border) * module, module, module}, Color::Rgb(0x000000));
            canvas_->Context()->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            at.CutTop(side + Px(10));
        }
        Label(at, "The code works once, for " + Minutes(left) + ".", Style(12).Wrapped().Aligned(Align::Middle), theme::kFaint, Px(10));
        middleButton({.label = isCopied_ ? "Copied" : "Copy Link", .icon = isCopied_ ? icons::kCheck : icons::kCopy}, Look::Raised, [this] {
            if (const auto now = local_->PairingLink()) PutInClipboard(*now), isCopied_ = true;
            Changed();
        });
        at.CutTop(Px(18));
    }
    WaysPart(at);
    DevicesPart(at);
    DoneFooter();
}

void Window::WaysPart(Rect& at) {
    if (local_->Ways().empty()) return;
    Label(at, "REACHED BY", Style(11).Strong().Wrapped(), theme::kFaint, Px(2));
    for (const RemoteWayState& way : local_->Ways()) {
        const bool isLocalWay = way.way == RemoteWay::Local;
        std::string note = "On";
        if (!way.on) note = "Off";
        else if (way.readiness == "ready") note = "At " + way.host.value_or("");
        else if (way.readiness == "notInstalled") note = "Tailscale is not installed on this PC. With it the PC is reached from anywhere.";
        else if (way.readiness == "needsLogin") note = "Tailscale is not signed in on this PC.";
        else note = isLocalWay ? "This PC is on no network." : "Tailscale is not connected on this PC.";
        const Rect row = SettingRow(at, isLocalWay ? "The same network" : "Tailscale", note);
        Switch(row, way.on, [this, one = way.way](bool isOn) { local_->TurnWay(one, isOn); });
    }
    at.CutTop(Px(14));
}

void Window::DevicesPart(Rect& at) {
    const auto& devices = local_->Devices();
    if (devices.empty()) return;
    Label(at, "PAIRED DEVICES", Style(11).Strong().Wrapped(), theme::kFaint, Px(2));
    for (const DeviceInfo& device : devices) {
        Rect row = SettingRow(at, device.name, device.isConnected ? "Connected" : device.lastSeenAt ? "Last seen " + When(*device.lastSeenAt, Now()) : "Paired " + When(device.pairedAt, Now()));
        const ButtonWords remove{.label = "Remove…"};
        Button(row.CutRight(ButtonWidth(remove)).Inset(0, (row.h - Px(28)) / 2), remove, Look::Raised, [this, id = device.id, name = device.name] {
            question_ = Question{"Remove “" + name + "”?", "It can no longer reach this PC, and has to be paired again to come back.", "Remove", [this, id] { local_->RemoveDevice(id); }};
            Changed();
        });
    }
    at.CutTop(Px(14));
}

void Window::CheckFirewall() {
    // A test has addresses within this PC, which no firewall stands before.
    if (Variable("AGENTTERM_LOCAL_ADDRESS")) {
        isAllowed_ = true;
        return;
    }
    isAllowed_.reset();
    // Windows takes its time to say it.
    std::thread([this] {
        const bool isAllowed = firewall::IsAllowed(HostProgram());
        Post([this, isAllowed] {
            isAllowed_ = isAllowed;
            Changed();
        });
    }).detach();
}

void Window::AllowDevices() {
    isAllowing_ = true;
    Changed();
    std::thread([this] {
        const std::string problem = firewall::AskToAllow(HostProgram());
        const bool isAllowed = firewall::IsAllowed(HostProgram());
        Post([this, problem, isAllowed] {
            isAllowing_ = false;
            isAllowed_ = isAllowed;
            allowProblem_ = isAllowed ? std::string() : problem.empty() ? "It was not allowed." : problem;
            if (isAllowed) local_->CheckWays();
            Changed();
        });
    }).detach();
}

void Window::SettingsPanel(Rect& at) {
    HostModel& host = Host();
    Label(at, "Settings", Style(17).Strong().Wrapped(), theme::kText, Px(14));
    const float control = Px(220), height = Px(30);
    const auto right = [&](const Rect& row, float width) { return Rect{row.Right() - width, std::round(row.Center().y - height / 2), width, height}; };
    const auto keep = [this] {
        SavePreferences();
        local_->SetLooks(looks_);
        if (remote_) remote_->SetLooks(looks_);
        RestartBlink();
        Changed();
    };

    Label(at, "TERMINAL", Style(11).Strong().Wrapped(), theme::kFaint, Px(2));
    Rect row = SettingRow(at, "Font");
    Choice(right(row, control), looks_.font.empty() ? "Default" : looks_.font, [this, keep] {
        std::vector<MenuItem> items;
        items.push_back({"Default", [this, keep] { looks_.font.clear(); DropGrids(); keep(); }, looks_.font.empty() ? icons::kCheck : nullptr});
        std::vector<std::string> names;
        LOGFONTW all{};
        all.lfCharSet = DEFAULT_CHARSET;
        const HDC paper = GetDC(window_);
        EnumFontFamiliesExW(paper, &all, [](const LOGFONTW* font, const TEXTMETRICW*, DWORD, LPARAM into) -> int {
            // Its name for the drawing is the family's; "@" is for writing downward.
            if ((font->lfPitchAndFamily & 3) == FIXED_PITCH && font->lfFaceName[0] != L'@' && font->lfCharSet != SYMBOL_CHARSET) reinterpret_cast<std::vector<std::string>*>(into)->push_back(ToUtf8(font->lfFaceName));
            return 1;
        }, LPARAM(&names), 0);
        ReleaseDC(window_, paper);
        std::sort(names.begin(), names.end());
        names.erase(std::unique(names.begin(), names.end()), names.end());
        for (const std::string& name : names) items.push_back({name, [this, keep, name] { looks_.font = name; DropGrids(); keep(); }, looks_.font == name ? icons::kCheck : nullptr});
        return items;
    });
    row = SettingRow(at, "Size");
    Rect stepper = right(row, Px(120));
    canvas_->Round(stepper, Px(5), theme::kRaised);
    Button(stepper.CutLeft(Px(36)), {.label = "–", .tip = "Smaller (Ctrl+−)"}, Look::Plain, [this] { Zoom(-1); });
    Button(stepper.CutRight(Px(36)), {.label = "+", .tip = "Larger (Ctrl++)"}, Look::Plain, [this] { Zoom(1); });
    canvas_->Text(std::to_string(looks_.fontSize), stepper, Style(13).Aligned(Align::Middle), theme::kText);
    row = SettingRow(at, "Cursor");
    Rect choices = right(row, control);
    canvas_->Round(choices, Px(5), theme::kRaised);
    const float third = choices.w / 3;
    for (const auto& [label, style] : {std::pair("Block", CursorStyle::Block), std::pair("Underline", CursorStyle::Underline), std::pair("Bar", CursorStyle::Bar)}) {
        const Rect one = choices.CutLeft(third).Inset(Px(2));
        const bool isChosen = looks_.cursor == style;
        if (isChosen) canvas_->Round(one, Px(4), theme::kBlue);
        else if (IsOver(one)) canvas_->Round(one, Px(4), theme::kHover);
        canvas_->Text(label, one, Style(13).Aligned(Align::Middle), isChosen ? theme::kTerminal : theme::kText);
        AddHit({.area = one, .act = [this, keep, style] { looks_.cursor = style; keep(); }});
    }
    row = SettingRow(at, "Blinks");
    Switch(row, looks_.cursorBlinks, [this, keep](bool isOn) { looks_.cursorBlinks = isOn; keep(); });
    row = SettingRow(at, "Scrolls back");
    Choice(right(row, control), std::to_string(looks_.scrollback) + " lines", [this, keep] {
        std::vector<MenuItem> items;
        for (const int lines : {1'000, 5'000, 10'000, 50'000, 100'000}) items.push_back({std::to_string(lines) + " lines", [this, keep, lines] { looks_.scrollback = lines; keep(); }, looks_.scrollback == lines ? icons::kCheck : nullptr});
        return items;
    });
    at.CutTop(Px(16));

    if (host.State() == HostLink::State::Connected) {
        Label(at, host.IsLocal() ? "SHELL" : "SHELL ON " + host.Name(), Style(11).Strong().Wrapped(), theme::kFaint, Px(2));
        const auto nameOf = [](const std::string& path) { return LastPart(NormalizedPath(path)); };
        row = SettingRow(at, "New shells run");
        const std::string usual = "Default (" + nameOf(host.LoginShell()) + ")";
        Choice(right(row, control), host.Shell().program ? nameOf(*host.Shell().program) : usual, [this, usual, nameOf] {
            const auto set = [this](std::optional<std::string> program) {
                ShellSettings shell = Host().Shell();
                shell.program = std::move(program);
                Host().SetShell(shell);
            };
            const auto& chosen = Host().Shell().program;
            std::vector<MenuItem> items;
            items.push_back({usual, [set] { set(std::nullopt); }, chosen ? nullptr : icons::kCheck});
            for (const std::string& program : Host().Shells()) items.push_back({program, [set, program] { set(program); }, chosen == program ? icons::kCheck : nullptr});
            return items;
        });
        Label(at, "Run when a shell opens, a line a command. Shells that run a command are left alone.", Style(12).Wrapped(), theme::kFaint, Px(6));
        PlaceField(Field::Startup, at.CutTop(Px(64)), true);
        at.CutTop(Px(18));

        Label(at, host.IsLocal() ? "THIS PC" : host.Name(), Style(11).Strong().Wrapped(), theme::kFaint, Px(2));
        if (host.StartsAtLogin()) Switch(SettingRow(at, "Start at login", "The sessions can be reached from your devices without opening AgentTerm first."), *host.StartsAtLogin(), [this](bool isOn) { Host().SetStartAtLogin(isOn); });
        Switch(SettingRow(at, "Keep awake", "It does not go to sleep by itself, so that your devices can reach it."), host.KeepsAwake(), [this](bool isOn) { Host().SetKeepAwake(isOn); });
        if (host.KeepsAwake()) {
            const auto set = [this](auto change) {
                return [this, change](bool isOn) {
                    KeepAwakeOptions options = Host().AwakeOptions();
                    change(options, isOn);
                    Host().SetAwakeOptions(options);
                };
            };
            Switch(SettingRow(at, "The screen too"), host.AwakeOptions().display, set([](KeepAwakeOptions& options, bool isOn) { options.display = isOn; }));
            Switch(SettingRow(at, "Only on power"), host.AwakeOptions().onlyOnPower, set([](KeepAwakeOptions& options, bool isOn) { options.onlyOnPower = isOn; }));
        }
    }
    DoneFooter();
}

void Window::PairComputerPanel(Rect& at) {
    Label(at, "Pair with Another Computer", Style(17).Strong().Wrapped(), theme::kText, Px(8));
    Label(at, "On the other computer, open AgentTerm and choose Pair Device. Copy the link shown under the code and paste it here. This PC then shows that computer's sessions and folders, as the iPhone app does.", Style(13).Wrapped(), theme::kDim, Px(14));
    PlaceField(Field::Link, at.CutTop(Px(34)));
    at.CutTop(Px(8));
    Label(at, "Both have to be on the same network, or both on Tailscale.", Style(12).Wrapped(), theme::kFaint, Px(10));
    const bool isTrying = pairing_ && pairing_->State() == HostLink::State::Connecting;
    std::string problem = pairProblem_;
    if (pairing_ && !isTrying && pairing_->State() != HostLink::State::Connected) problem = "Could not pair with " + pairing_->Name() + ". " + pairing_->Reason();
    if (!problem.empty()) Label(at, problem, Style(13).Wrapped(), theme::kRed, Px(10));
    if (isTrying) Label(at, "Pairing with " + pairing_->Name() + "…", Style(13).Wrapped(), theme::kBlue, Px(10));
    Rect row = PanelFooter();
    const ButtonWords pair{.label = "Pair"}, cancel{.label = "Cancel"};
    const auto act = [this] { PairComputer(FieldText(Field::Link)); };
    Button(row.CutRight(ButtonWidth(pair)), pair, Look::Main, act, !isTrying);
    row.CutRight(Px(8));
    Button(row.CutRight(ButtonWidth(cancel)), cancel, Look::Raised, [this] { ClosePanel(); });
    if (!isTrying) defaultAct_ = act;
}

void Window::AddFolder() {
    if (!Host().IsLocal()) return OpenPanel(Panel::AddFolder);
    ComPtr<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) return OpenPanel(Panel::AddFolder);
    dialog->SetOptions(FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
    dialog->SetTitle(L"Add a Folder");
    dialog->SetOkButtonLabel(L"Add This Folder");
    if (FAILED(dialog->Show(window_))) return;
    ComPtr<IShellItem> chosen;
    wchar_t* path = nullptr;
    if (FAILED(dialog->GetResult(&chosen)) || FAILED(chosen->GetDisplayName(SIGDN_FILESYSPATH, &path))) return Fail("That folder could not be added.");
    local_->AddFolder(NormalizedPath(ToUtf8(path)));
    CoTaskMemFree(path);
}

void Window::AddFolderPanel(Rect& at) {
    HostModel& host = Host();
    Label(at, "Add a Folder on " + (host.IsLocal() ? std::string("This PC") : host.Name()), Style(17).Strong().Wrapped(), theme::kText, Px(8));
    const auto& listing = host.Directory();
    if (!listing) {
        Label(at, "Loading the folders…", Style(13).Wrapped(), theme::kDim, Px(200));
    } else {
        Label(at, listing->path, Style(13).Wrapped(), theme::kDim, Px(8));
        const auto folder = [&](const std::string& name, const wchar_t* icon, const std::string& path) {
            Rect row = at.CutTop(Px(30));
            if (IsOver(row)) canvas_->Round(row, Px(5), theme::kHover);
            AddHit({.area = row, .act = [this, path] { panelScroll_ = 0; Host().Browse(path); }});
            row = row.Inset(Px(8), 0);
            canvas_->Text(icon, row.CutLeft(Px(16)), IconStyle(13), theme::kDim);
            row.CutLeft(Px(8));
            canvas_->Text(name, row, Style(13), theme::kText);
        };
        if (listing->parent) folder("Enclosing Folder", icons::kUpward, *listing->parent);
        for (const std::string& name : listing->folders) folder(name, icons::kFolder, listing->path.ends_with('/') ? listing->path + name : listing->path + "/" + name);
        if (listing->folders.empty()) Label(at, "No folders in here.", Style(13).Wrapped(), theme::kFaint, Px(8));
        at.CutTop(Px(12));
    }
    Rect row = PanelFooter();
    const ButtonWords add{.label = "Add This Folder"}, cancel{.label = "Cancel"};
    Button(row.CutRight(ButtonWidth(add)), add, Look::Main, [this] {
        if (const auto& now = Host().Directory()) Host().AddFolder(now->path);
        ClosePanel();
    }, listing.has_value());
    row.CutRight(Px(8));
    Button(row.CutRight(ButtonWidth(cancel)), cancel, Look::Raised, [this] { ClosePanel(); });
}

// ---- Text fields

LRESULT CALLBACK Window::FieldReceive(HWND field, UINT message, WPARAM first, LPARAM second, UINT_PTR id, DWORD_PTR self) {
    Window& window = *reinterpret_cast<Window*>(self);
    const bool isMultiline = GetWindowLongPtrW(field, GWL_STYLE) & ES_MULTILINE;
    if (message == WM_KEYDOWN) {
        const bool isShift = GetKeyState(VK_SHIFT) < 0;
        if (first == VK_ESCAPE) {
            Field(id) == Field::Find ? window.CloseFind() : window.ClosePanel();
            return 0;
        }
        if (first == VK_RETURN && Field(id) == Field::Find) {
            if (OpenTerminal* open = window.Host().Shown()) open->terminal.FindNext(!isShift);
            window.Changed();
            return 0;
        }
        if (first == VK_RETURN && !isMultiline) {
            if (window.defaultAct_) Act(window.defaultAct_);
            return 0;
        }
    }
    // A single line beeps at Return and Escape otherwise.
    if (message == WM_CHAR && (first == VK_ESCAPE || (first == VK_RETURN && !isMultiline))) return 0;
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
        const bool isMultiline = field == Field::Startup;
        handle = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | (isMultiline ? ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN : ES_AUTOHSCROLL), 0, 0, 10, 10, window_, nullptr, nullptr, nullptr);
        SendMessageW(handle, WM_SETFONT, WPARAM(fieldFont_), FALSE);
        SetWindowSubclass(handle, FieldReceive, UINT_PTR(field), DWORD_PTR(this));
        SendMessageW(handle, EM_SETLIMITTEXT, 32 * 1024, 0);
        // Not in the middle of drawing.
        if (!isMultiline) Post([handle = handle] { SetFocus(handle); });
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

void Window::PlaceField(Field field, const Rect& at, bool) {
    canvas_->Round(at, Px(5), theme::kField);
    canvas_->Outline(at, Px(5), 1, GetFocus() == FieldWindow(field) && GetFocus() ? theme::kBlue : theme::kEdge);
    if (!FieldWindow(field)) SetFieldText(field, {});
    // Windows draws over what is around it, so it is left out where it would not fit whole.
    if (hitClip_ && (at.y < hitClip_->y || at.Bottom() > hitClip_->Bottom())) return;
    placed_.push_back(field);
    const HWND handle = FieldWindow(field);
    const bool isMultiline = field == Field::Startup;
    const float line = Px(18);
    const Rect inside = isMultiline ? at.Inset(Px(8), Px(6)) : Rect{at.x + Px(8), std::round(at.Center().y - line / 2), at.w - Px(16), line};
    RECT now{};
    GetWindowRect(handle, &now);
    MapWindowPoints(nullptr, window_, reinterpret_cast<POINT*>(&now), 2);
    const RECT wanted{LONG(inside.x), LONG(inside.y), LONG(inside.x) + LONG(inside.w), LONG(inside.y) + LONG(inside.h)};
    if (EqualRect(&now, &wanted) && IsWindowVisible(handle)) return;
    Post([this, field, wanted] {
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
