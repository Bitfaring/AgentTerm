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

constexpr Color kGrayTint = Color::Rgb(0x7C7C82), kGreenTint = Color::Rgb(0x34A853), kIndigoTint = Color::Rgb(0x5E5CE6), kBlueTint = Color::Rgb(0x2F7CF6), kRedTint = Color::Rgb(0xE5484D), kOrangeTint = Color::Rgb(0xF08C1A);
constexpr const wchar_t* kPage = L"https://bitfaring.com/products/agentterm/";
constexpr const wchar_t* kSource = L"https://github.com/Bitfaring/AgentTerm";

const std::string kHooksExplained =
    "AgentTerm starts an agent as you would, with nothing added. Its hooks, in the agent's own configuration, tell AgentTerm what the agent is doing: its state and notifications. Install adds them for all your folders; Remove takes them out. Outside AgentTerm they do nothing.";

/// "After 1 hour", "After 30 minutes".
std::string After(const std::optional<int64_t>& minutes) {
    if (!minutes) return "Never";
    if (*minutes % 60 != 0) return "After " + std::to_string(*minutes) + " minutes";
    const int64_t hours = *minutes / 60;
    return "After " + std::to_string(hours) + (hours == 1 ? " hour" : " hours");
}

}

void Window::DrawSettingsList(Rect side) {
    canvas_->Fill(side, theme::kPanel);
    const Rect head = side.CutTop(Px(36));
    canvas_->Text("SETTINGS", {head.x + Px(14), head.y + Px(6), head.w - Px(28), Px(24)}, Style(11).Strong(), theme::kDim);
    Rect at = side.Inset(Px(8), 0);
    struct Section {
        SettingsTab tab;
        const char* title;
        const wchar_t* sign;
    };
    constexpr Section kSections[] = {
        {SettingsTab::General, "General", icons::kSettings}, {SettingsTab::Shell, "Shell", icons::kTerminal}, {SettingsTab::Speech, "Speech", icons::kMicrophone}, {SettingsTab::Hooks, "Agent Hooks", icons::kPuzzle},
        {SettingsTab::Permissions, "Permissions", icons::kShield}, {SettingsTab::Privacy, "Privacy", icons::kHand}};
    for (const Section& section : kSections) {
        const Rect row = at.CutTop(Px(28));
        at.CutTop(Px(2));
        const bool isChosen = settingsTab_ == section.tab;
        if (isChosen) canvas_->Round(row, Px(7), theme::kChosen);
        else if (IsOver(row)) canvas_->Round(row, Px(7), theme::kHover);
        AddHit({.area = row, .act = [this, tab = section.tab] { ShowSettings(tab); }, .role = Role::Tab, .name = section.title, .isOn = isChosen});
        Rect inside = row.Inset(Px(8), 0);
        const Color color = isChosen ? theme::kText : theme::kDim;
        Sign(section.sign, inside.CutLeft(Px(16)), 14, color);
        inside.CutLeft(Px(8));
        canvas_->Text(section.title, inside, isChosen ? Style(13).Strong() : Style(13), color);
    }
}

void Window::DrawSettings(const Rect& area) {
    canvas_->Fill(area, theme::kTerminal);
    const float width = std::min(Px(settingsTab_ == SettingsTab::Shell ? 772.0f : 632.0f), area.w - Px(48));
    settingsArea_ = area;
    canvas_->Clip(area);
    hitClip_ = area, hitScroll_ = &settingsScroll_;
    Rect at{std::round(settingsTab_ == SettingsTab::Shell ? area.x + Px(24) : area.Center().x - width / 2), area.y + Px(24) - settingsScroll_, width, 0};
    const float start = at.y;
    switch (settingsTab_) {
    case SettingsTab::General: GeneralSettings(at); break;
    case SettingsTab::Shell: ShellSettingsPart(at); break;
    case SettingsTab::Speech: SpeechSettings(at); break;
    case SettingsTab::Hooks: AgentSettings(at); break;
    case SettingsTab::Permissions: PermissionSettings(at); break;
    case SettingsTab::Privacy: PrivacySettings(at); break;
    }
    canvas_->Unclip();
    hitClip_.reset(), hitScroll_ = nullptr;
    settingsOverflow_ = std::max(0.0f, at.y - start + Px(48) - area.h);
    ScrollBar(area, settingsScroll_, settingsOverflow_);
    if (settingsScroll_ > settingsOverflow_) settingsScroll_ = settingsOverflow_, Post([this] { Changed(); });
}

// ---- What they are made of

void Window::SettingsHeader(Rect& at, const wchar_t* sign, Color tint, const std::string& title, const std::string& text) {
    const Rect tile{at.x, at.y, Px(38), Px(38)};
    canvas_->Round(tile, Px(9), tint);
    Sign(sign, tile, 19, Color::Rgb(0xFFFFFF), tint);
    Rect words{at.x + Px(50), at.y, at.w - Px(50), 0};
    Label(words, title, Style(17).Strong().Wrapped(), theme::kText);
    Label(words, text, Style(12).Wrapped(), theme::kDim);
    at.CutTop(std::max(tile.h, words.y - at.y) + Px(14));
}

void Window::Card(Rect& at, const std::function<void(Rect&)>& draw) {
    const float padding = Px(14), height = HeightOf(at.w - padding * 2, draw);
    const Rect card = at.CutTop(height + padding * 2);
    canvas_->Round(card, Px(10), Color::White(0.05f));
    canvas_->Outline(card, Px(10), 1, theme::kHairline);
    Rect inside = card.Inset(padding);
    draw(inside);
    at.CutTop(Px(14));
}

void Window::SettingSwitch(Rect& at, const std::string& label, const std::string& detail, const std::string& help, bool isOn, std::function<void(bool)> act) {
    const Rect all = at;
    Rect words{at.x, at.y, at.w - Px(48), 0};
    // With nothing to do it is one that cannot be changed.
    Label(words, label, Style(13).Wrapped(), act ? theme::kText : theme::kDim, Px(1));
    Label(words, detail, Style(11).Wrapped(), theme::kDim);
    const Rect row = at.CutTop(words.y - all.y);
    Switch(row, isOn, std::move(act), help, label);
}

void Window::CheckBox(Rect& at, const std::string& label, bool isOn, std::function<void(bool)> act) {
    const Rect row = at.CutTop(Px(20));
    const Rect box{row.x, std::round(row.Center().y - Px(7)), Px(14), Px(14)};
    canvas_->Round(box, Px(3.5f), isOn ? theme::kAccent : Color::White(0.14f));
    if (isOn) Sign(icons::kCheck, box, 10, Color::Rgb(0xFFFFFF));
    canvas_->Text(label, {box.Right() + Px(7), row.y, row.w - Px(21), row.h}, Style(12.5f), theme::kText);
    AddHit({.area = row, .act = [act = std::move(act), isOn] { act(!isOn); }, .role = Role::Switch, .name = label, .isOn = isOn});
    at.CutTop(Px(7));
}

void Window::KeepLooks() {
    SavePreferences();
    local_->SetLooks(looks_);
    if (remote_) remote_->SetLooks(looks_);
    RestartBlink();
    Changed();
}

// ---- General

void Window::GeneralSettings(Rect& at) {
    HostModel& host = Host();
    SettingsHeader(at, icons::kSettings, kGrayTint, "General", "How " + std::string(channel::kAppName) + " behaves on this PC.");
    Card(at, [&](Rect& in) {
        SettingSwitch(in, "Stay in the notification area when the window is closed", looks_.staysInTray ? "Closing the window leaves the app in the notification area." : "Closing the window quits the app.",
            "Sessions keep running either way: the host that holds them is a separate program. Quit from the menu of the app's sign there.", looks_.staysInTray, [this](bool isOn) { looks_.staysInTray = isOn, KeepLooks(); });
        if (!local_->StartsAtLogin()) return;
        Line(in, Px(10));
        SettingSwitch(in, "Start the host when you log in", "Your iPhone reaches the PC after a restart, without the app opened.", "Only the host starts, with no window; the app uses it when you open it.", *local_->StartsAtLogin(),
            [this](bool isOn) { local_->SetStartAtLogin(isOn); });
    });
    Card(at, [&](Rect& in) {
        SettingSwitch(in, "Notify when an agent is done or needs you", "A Windows notification, with the app in front or not, at once and at the same moment as on the iPhone.",
            "Every paired device is told too. Answered, opened or dismissed on one, it goes from all of them.", looks_.notifies, [this](bool isOn) { looks_.notifies = isOn, KeepLooks(); });
    });
    if (host.State() == HostLink::State::Connected)
        Card(at, [&](Rect& in) {
            const std::string where = host.IsLocal() ? "the PC" : host.Name();
            SettingSwitch(in, "Keep " + where + " awake while sessions are running", "So agents keep working and your iPhone can reach them.", "Closing the lid still puts " + where + " to sleep. With no session open it sleeps as usual.", host.KeepsAwake(), [this](bool isOn) { Host().SetKeepAwake(isOn); });
            Line(in, Px(12));
            const KeepAwakeOptions& options = host.AwakeOptions();
            const auto set = [this](auto change) {
                KeepAwakeOptions changed = Host().AwakeOptions();
                change(changed);
                Host().SetAwakeOptions(changed);
            };
            Rect row = in.CutTop(Px(27));
            canvas_->Text("Turn off by itself", row, Style(12.5f), theme::kText);
            Choice(row.CutRight(Px(140)), After(options.minutes), [this, set] {
                std::vector<MenuItem> items;
                for (const std::optional<int64_t> minutes : {std::optional<int64_t>(), std::optional<int64_t>(60), std::optional<int64_t>(120), std::optional<int64_t>(240), std::optional<int64_t>(480)})
                    items.push_back({After(minutes), [set, minutes] { set([&](KeepAwakeOptions& one) { one.minutes = minutes; }); }, Host().AwakeOptions().minutes == minutes ? icons::kCheck : nullptr});
                return items;
            }, "Turn off by itself");
            row.CutRight(Px(10));
            if (host.KeepsAwake() && options.until) canvas_->Text("Ends at " + ClockTime(*options.until), row, Style(11.5f).Aligned(Align::End), theme::kDim);
            in.CutTop(Px(9));
            CheckBox(in, "Keep the display on too", options.display, [set](bool isOn) { set([&](KeepAwakeOptions& one) { one.display = isOn; }); });
            CheckBox(in, "Only while " + where + " is plugged in", options.onlyOnPower, [set](bool isOn) { set([&](KeepAwakeOptions& one) { one.onlyOnPower = isOn; }); });
            CheckBox(in, "Only while an agent is working", options.onlyWhileWorking, [set](bool isOn) { set([&](KeepAwakeOptions& one) { one.onlyWhileWorking = isOn; }); });
        });
    Card(at, [&](Rect& in) {
        Rect row = in.CutTop(ButtonHeight(Size::Small));
        ButtonIn(row, {.label = "Source", .icon = icons::kCode, .tip = ToUtf8(kSource)}, Look::Raised, [this] { ShellExecuteW(window_, L"open", kSource, nullptr, nullptr, SW_SHOWNORMAL); }, true, Size::Small);
        ButtonIn(row, {.label = "Project page", .icon = icons::kGlobe, .tip = ToUtf8(kPage)}, Look::Raised, [this] { ShellExecuteW(window_, L"open", kPage, nullptr, nullptr, SW_SHOWNORMAL); }, true, Size::Small);
        const std::string version = std::string(channel::kVersion) + " · protocol " + std::to_string(kProtocolVersion);
        canvas_->Text(version, row, Style(12).Code(), theme::kDim);
        AddHit({.area = row, .menu = CopyMenu(version)});
    });
}

// ---- Speech

void Window::SpeechSettings(Rect& at) {
    SettingsHeader(at, icons::kMicrophone, kIndigoTint, "Speech", "Talk to the terminal, and hear what the agent answers.");
    const auto open = [this](Rect& in, const char* label, const wchar_t* page) {
        in.CutTop(Px(10));
        Rect row = in.CutTop(ButtonHeight(Size::Small));
        ButtonIn(row, {.label = label, .icon = icons::kOpen}, Look::Raised, [this, page] { ShellExecuteW(window_, L"open", page, nullptr, nullptr, SW_SHOWNORMAL); }, true, Size::Small);
    };
    Card(at, [&](Rect& in) {
        Label(in, "Dictation", Style(13).Wrapped(), theme::kText, Px(1));
        Label(in, "The microphone over the terminal opens Windows' voice typing (Windows+H). What you say is typed at the cursor, and Return sends it. It listens for the language of your keyboard, and Windows sends the sound to Microsoft to turn it into text.",
            Style(11).Wrapped(), theme::kDim);
        open(in, "Languages in Windows' Settings", L"ms-settings:regionlanguage");
    });
    Card(at, [&](Rect& in) {
        SettingSwitch(in, "Read Answers Aloud", "When the agent you are looking at is done, its answer is read to you, on the device you are using the session from. Code is left out.",
            "The speaker over the terminal reads the last answer at any time, and stops it.", looks_.readsAnswers, [this](bool isOn) { looks_.readsAnswers = isOn, KeepLooks(); });
        open(in, "Voices in Windows' Settings", L"ms-settings:speech");
    });
}

// ---- Shell

void Window::ShellSettingsPart(Rect& at) {
    HostModel& host = Host();
    SettingsHeader(at, icons::kTerminal, kGreenTint, "Shell", "How " + std::string(channel::kAppName) + " starts a shell, and how terminals look.");
    if (host.State() == HostLink::State::Connected) {
        const auto nameOf = [](const std::string& path) { return LastPart(NormalizedPath(path)); };
        Card(at, [&](Rect& in) {
            Label(in, "Shell", Style(13).Strong().Wrapped(), theme::kText, Px(6));
            Label(in, "The program of each new shell, here and from the iPhone. It does not change a session that runs a command, an agent's.", Style(11).Wrapped(), theme::kDim, Px(8));
            const std::string usual = "Usual shell (" + nameOf(host.LoginShell()) + ")";
            const auto set = [this](std::optional<std::string> program) {
                ShellSettings shell = Host().Shell();
                shell.program = std::move(program);
                Host().SetShell(shell);
                isOtherProgram_ = false;
                DropField(Field::Program);
                Changed();
            };
            const std::string chosen = isOtherProgram_ ? "Other…" : host.Shell().program.value_or(usual);
            Choice(in.CutTop(Px(27)).CutLeft(std::min(in.w, Px(420))), chosen, [this, usual, set] {
                const auto& now = Host().Shell().program;
                std::vector<MenuItem> items;
                items.push_back({usual, [set] { set(std::nullopt); }, now || isOtherProgram_ ? nullptr : icons::kCheck});
                bool isListed = !now;
                for (const std::string& program : Host().Shells()) items.push_back({program, [set, program] { set(program); }, now == program ? icons::kCheck : nullptr}), isListed |= now == program;
                if (!isListed) items.push_back({*now, nullptr, icons::kCheck});
                items.push_back({"Other…", [this] { isOtherProgram_ = true, SetFieldText(Field::Program, Host().Shell().program.value_or("")); }, isOtherProgram_ ? icons::kCheck : nullptr});
                return items;
            }, "Shell");
            if (!isOtherProgram_) return;
            in.CutTop(Px(8));
            Rect row = in.CutTop(Px(32));
            ButtonIn(row, {.label = "Use"}, Look::Raised, [this, set] { set(Trim(FieldText(Field::Program))); }, !Trim(FieldText(Field::Program)).empty());
            PlaceField(Field::Program, row);
        });
        Card(at, [&](Rect& in) {
            Label(in, "Run when a shell opens", Style(13).Strong().Wrapped(), theme::kText, Px(10));
            Label(in, "In your shells", Style(13).Medium().Wrapped(), theme::kText, Px(4));
            Label(in, "Typed at the prompt with Return, as you would: a line a command. Shells that run a command are left alone.", Style(11).Wrapped(), theme::kDim, Px(6));
            if (startupShown_ != host.Shell().startup && !canvas_->IsMuted()) {
                startupShown_ = host.Shell().startup;
                SetFieldText(Field::Startup, ReplaceAll(*startupShown_, "\n", "\r\n"));
            }
            PlaceField(Field::Startup, in.CutTop(Px(64)));
            in.CutTop(Px(6));
            Rect row = in.CutTop(ButtonHeight(Size::Usual));
            const std::string written = ReplaceAll(FieldText(Field::Startup), "\r\n", "\n");
            ButtonIn(row, {.label = "Save"}, Look::Raised, [this] {
                ShellSettings shell = Host().Shell();
                shell.startup = ReplaceAll(FieldText(Field::Startup), "\r\n", "\n");
                Host().SetShell(shell);
            }, written != host.Shell().startup);
        });
    }
    TerminalSettings(at);
}

void Window::TerminalSettings(Rect& at) {
    const float height = Px(27);
    Card(at, [&](Rect& in) {
        Label(in, "Terminal", Style(13).Strong().Wrapped(), theme::kText, Px(4));
        Label(in, "How the terminals look on this PC.", Style(11).Wrapped(), theme::kDim, Px(10));
        const auto row = [&](const std::string& label) {
            Rect line = in.CutTop(height);
            in.CutTop(Px(8));
            canvas_->Text(label, line.CutLeft(Px(96)), Style(13), theme::kText);
            return line;
        };
        Rect line = row("Font");
        Choice(line.CutLeft(std::min(line.w, Px(260))), looks_.font.empty() ? "System monospaced" : looks_.font, [this] {
            std::vector<MenuItem> items;
            items.push_back({"System monospaced", [this] { looks_.font.clear(); DropGrids(); KeepLooks(); }, looks_.font.empty() ? icons::kCheck : nullptr});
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
            for (const std::string& name : names) items.push_back({name, [this, name] { looks_.font = name; DropGrids(); KeepLooks(); }, looks_.font == name ? icons::kCheck : nullptr});
            return items;
        }, "Font");
        line = row("Size");
        const ButtonWords smaller{.label = "Smaller", .tip = "Ctrl+-"}, larger{.label = "Larger", .tip = "Ctrl++"};
        Button(line.CutLeft(ButtonWidth(smaller)), smaller, Look::Raised, [this] { Zoom(-1); }, looks_.fontSize > Preferences::kSmallestFont);
        canvas_->Text(std::to_string(looks_.fontSize) + " pt", line.CutLeft(Px(60)), Style(13).Aligned(Align::Middle), theme::kText);
        Button(line.CutLeft(ButtonWidth(larger)), larger, Look::Raised, [this] { Zoom(1); }, looks_.fontSize < Preferences::kLargestFont);
        line = row("Cursor");
        Rect choices = line.CutLeft(Px(228));
        canvas_->Round(choices, Px(6), Color::White(0.1f));
        const float third = choices.w / 3;
        // Named, as the compiler of Visual Studio 2026 does not take the list in the loop itself here.
        const std::pair<const char*, CursorStyle> styles[] = {{"Block", CursorStyle::Block}, {"Underline", CursorStyle::Underline}, {"Bar", CursorStyle::Bar}};
        for (const auto& [label, style] : styles) {
            const Rect one = choices.CutLeft(third).Inset(Px(2));
            const bool isChosen = looks_.cursor == style;
            if (isChosen) canvas_->Round(one, Px(5), Color::White(0.24f));
            else if (IsOver(one)) canvas_->Round(one, Px(5), theme::kHover);
            canvas_->Text(label, one, Style(12.5f).Aligned(Align::Middle), theme::kText);
            AddHit({.area = one, .act = [this, style = style] { looks_.cursor = style; KeepLooks(); }, .role = Role::Item, .name = "Cursor: " + std::string(label), .isOn = isChosen});
        }
        line.CutLeft(Px(14));
        Rect blinks{line.x, line.y + Px(3), Px(90), 0};
        CheckBox(blinks, "Blinks", looks_.cursorBlinks, [this](bool isOn) { looks_.cursorBlinks = isOn; KeepLooks(); });
        line = in.CutTop(height);
        canvas_->Text("Scrolls back", line.CutLeft(Px(96)), Style(13), theme::kText);
        const auto lines = [](int count) {
            const std::string digits = std::to_string(count);
            return digits.substr(0, digits.size() - 3) + "," + digits.substr(digits.size() - 3) + " lines";
        };
        Choice(line.CutLeft(Px(150)), lines(looks_.scrollback), [this, lines] {
            std::vector<MenuItem> items;
            for (const int count : {5'000, 10'000, 20'000, 50'000, 100'000}) items.push_back({lines(count), [this, count] { looks_.scrollback = count; KeepLooks(); }, looks_.scrollback == count ? icons::kCheck : nullptr});
            return items;
        }, "Scrolls back");
    });
}

// ---- Agent hooks

void Window::AgentSettings(Rect& at) {
    SettingsHeader(at, icons::kPuzzle, kIndigoTint, "Agent Hooks", "What " + std::string(channel::kAppName) + " needs of each agent, in the agent's own configuration.");
    AgentList(at);
    const ButtonWords again{.label = "Show the Onboarding Again"};
    Button(at.CutTop(ButtonHeight(Size::Usual)).CutLeft(ButtonWidth(again)), again, Look::Raised, [this] { OpenPanel(Panel::Onboarding); });
}

void Window::AgentList(Rect& at) {
    HostModel& host = Host();
    Label(at, kHooksExplained, Style(12).Wrapped(), theme::kDim, Px(14));
    const auto& report = host.Setup();
    if (!report) return SignLabel(at, icons::kWorking, host.State() == HostLink::State::Connected ? "Asking the agents…" : "Not connected to the host.", 12, theme::kDim, theme::kDim, Px(14));
    if (!host.IsLocal()) SignLabel(at, icons::kNote, "These are " + host.Name() + "'s agents: Install changes their configuration there.", 11.5f, theme::kDim, theme::kDim, Px(10));
    if (report->NeedsSetup()) {
        Rect row = at.CutTop(ButtonHeight(Size::Usual));
        ButtonIn(row, {.label = "Install for All"}, Look::Main, [this] { Host().RunSetup(std::nullopt, false); }, report->busy.empty());
        at.CutTop(Px(10));
    }
    for (const AgentSetupState& state : report->agents) Card(at, [&](Rect& in) { AgentCard(in, state, std::find(report->busy.begin(), report->busy.end(), state.agent) != report->busy.end()); });
}

void Window::AgentCard(Rect& at, const AgentSetupState& state, bool isBusy) {
    HostModel& host = Host();
    const auto look = icons::Agent(state.agent);
    Rect head = at.CutTop(ButtonHeight(Size::Usual));
    Sign(look.icon, head.CutLeft(Px(20)), 15, look.color);
    head.CutLeft(Px(10));
    if (isBusy) {
        const Rect words = head.CutRight(canvas_->Measure("Working…", Style(11.5f)).x + 1);
        canvas_->Text("Working…", words, Style(11.5f), theme::kDim);
        Spinner({words.x - Px(13), words.Center().y}, 14);
    } else if (state.isInstalled && !state.steps.empty()) {
        const bool isSetUp = state.IsSetUp();
        ButtonIn(head, {.label = isSetUp ? "Install Again" : "Install", .spoken = (isSetUp ? "Install again for " : "Install for ") + state.name}, isSetUp ? Look::Raised : Look::Main, [this, id = state.agent] { Host().RunSetup(id, false); });
        if (state.hooks == true || state.oldServer == true || state.statusLine == true) ButtonIn(head, {.label = "Remove", .spoken = "Remove from " + state.name}, Look::Raised, [this, id = state.agent] { Host().RunSetup(id, true); });
    }
    Read(state.name, head);
    canvas_->Text(state.name, head, Style(13).Strong(), theme::kText);
    at.CutTop(Px(10));
    if (!state.isInstalled) return Label(at, "Not installed on " + ComputerName() + ".", Style(11.5f).Wrapped(), theme::kDim);
    Rect row = at.CutTop(Px(18));
    const auto part = [&](const std::string& title, const std::optional<bool>& is, Color off) {
        Sign(is == true ? icons::kDone : is == false ? icons::kNotAdded : icons::kAsks, row.CutLeft(Px(14)), 12.5f, is == true ? theme::kGreen : off, theme::kPanel);
        row.CutLeft(Px(6));
        Read(title + (is == true ? ", added" : is == false ? ", not added" : ", not known"), row);
        canvas_->Text(title, row.CutLeft(canvas_->Measure(title, Style(12)).x + Px(14)), Style(12), is == true ? theme::kGreen : off);
    };
    part("Hooks", state.hooks, theme::kDim);
    if (state.statusLine) part("Status line", state.statusLine, theme::kDim);
    if (state.sharedServerOff) part(*state.sharedServerOff ? "Shared server off" : "Shared server on", state.sharedServerOff, theme::kOrange);
    const auto& sessions = host.Sessions();
    const auto running = std::find_if(sessions.rbegin(), sessions.rend(), [&](const SessionInfo& one) { return one.AgentId() == state.agent && one.link; });
    if (running != sessions.rend()) at.CutTop(Px(10)), Label(at, "In use now, " + running->DisplayName() + ": " + running->link->Summary() + ".", Style(11.5f).Wrapped(), running->link->hooks == false ? theme::kOrange : theme::kDim);
    if (state.problem) {
        at.CutTop(Px(10));
        const float from = at.y;
        SignLabel(at, icons::kWarning, *state.problem, 11.5f, theme::kOrange, theme::kOrange);
        AddHit({.area = {at.x, from, at.w, at.y - from}, .menu = CopyMenu(*state.problem)});
    }
    if (state.note) at.CutTop(Px(10)), Label(at, *state.note, Style(11.5f).Wrapped(), theme::kDim);
    if (!host.IsLocal()) return;
    const auto commands = [&](const std::string& heading, const std::vector<AgentSetupStep>& steps) {
        if (steps.empty()) return;
        at.CutTop(Px(12));
        Label(at, heading, Style(11).Strong().Wrapped(), theme::kDim, Px(6));
        for (const AgentSetupStep& step : steps) Label(at, step.title, Style(11).Wrapped(), theme::kDim, Px(3)), CommandBox(at, step.command), at.CutTop(Px(6));
    };
    commands("Or run in a terminal:", state.steps);
    commands("To take them out:", state.removeSteps);
}

// ---- Permissions and privacy

void Window::PermissionSettings(Rect& at) {
    SettingsHeader(at, icons::kShield, kBlueTint, "Permissions", "What Windows asks of you before " + std::string(channel::kAppName) + " can do it.");
    struct Row {
        const wchar_t* sign;
        Color tint;
        std::string title, purpose, status;
        bool isAllowed;
        std::string action;
        std::function<void()> act;
    };
    const auto open = [this](const wchar_t* page) { return [this, page] { ShellExecuteW(window_, L"open", page, nullptr, nullptr, SW_SHOWNORMAL); }; };
    std::vector<Row> rows;
    const auto words = [](const std::optional<bool>& is) { return !is ? std::string() : *is ? std::string("Allowed") : std::string("Not allowed"); };
    rows.push_back({icons::kBell, kRedTint, "Notifications", "Tells you when an agent is done, asks something or needs your permission, on this device and your others at the same moment.", words(canNotify_), canNotify_ == true, "Settings", open(L"ms-settings:notifications")});
    rows.push_back({icons::kWifi, kBlueTint, "Windows Firewall", "Lets the devices you paired reach this PC, from your own network and Tailscale only.", !isAllowed_ ? "Checking…" : *isAllowed_ ? "Allowed" : "Not allowed", isAllowed_ == true,
        isAllowed_ == false ? isAllowing_ ? "Waiting…" : "Allow" : "Settings", isAllowed_ == false ? std::function<void()>([this] { if (!isAllowing_) AllowDevices(); }) : open(L"windowsdefender://network/")});
    rows.push_back({icons::kMicrophone, kOrangeTint, "Microphone", "For agents that listen to you. Windows asks for it once for all desktop apps.", "", false, "Settings", open(L"ms-settings:privacy-microphone")});
    rows.push_back({icons::kCamera, kGreenTint, "Camera", "Only when a program in a session uses the camera.", "", false, "Settings", open(L"ms-settings:privacy-webcam")});
    Card(at, [&](Rect& in) {
        for (size_t index = 0; index < rows.size(); ++index) {
            const Row& row = rows[index];
            if (index > 0) Line(in, Px(9));
            const bool isMain = row.action == "Allow";
            const ButtonWords words{.label = row.action, .spoken = row.action == "Settings" ? row.title + " settings" : row.action + " " + row.title};
            const float room = in.w - Px(42) - ButtonWidth(words) - Px(10);
            Rect text{in.x + Px(42), in.y, room, 0};
            const float title = canvas_->Measure(row.title, Style(13).Medium()).x;
            const Rect name = text.CutTop(Px(20));
            Read(row.title + (row.status.empty() ? "" : ", " + row.status), name);
            canvas_->Text(row.title, name, Style(13).Medium(), theme::kText);
            if (!row.status.empty()) {
                const Color color = row.isAllowed ? theme::kGreen : theme::kDim;
                const Rect pill{name.x + title + Px(8), name.y + Px(2), canvas_->Measure(row.status, Style(10.5f).Medium()).x + Px(25), Px(16)};
                canvas_->Round(pill, Px(8), color.Faded(0.14f));
                canvas_->Round({pill.x + Px(7), pill.Center().y - Px(3), Px(6), Px(6)}, Px(3), color);
                canvas_->Text(row.status, {pill.x + Px(17), pill.y, pill.w - Px(17), pill.h}, Style(10.5f).Medium(), color);
            }
            text.CutTop(Px(2));
            Label(text, row.purpose, Style(11.5f).Wrapped(), theme::kDim);
            Rect whole = in.CutTop(std::max(Px(34), text.y - in.y));
            const Rect tile{whole.x, std::round(whole.Center().y - Px(15)), Px(30), Px(30)};
            canvas_->Round(tile, Px(7), row.tint);
            Sign(row.sign, tile, 16, Color::Rgb(0xFFFFFF), row.tint);
            ButtonIn(whole, words, isMain ? Look::Main : Look::Raised, row.act);
        }
    });
    SignLabel(at, icons::kNote, "What an agent does, it does as you: Windows asks for an administrator's consent where a program needs it.", 11.5f, theme::kDim, theme::kDim);
}

void Window::PrivacySettings(Rect& at) {
    SettingsHeader(at, icons::kHand, kBlueTint, "Privacy", "What " + std::string(channel::kAppName) + " reports to its developer. Your terminals and prompts are never part of it.");
    // Off in a build with nobody to report to, whatever is kept.
    const bool isAvailable = reports_.IsAvailable();
    const ReportingChoices& choices = reports_.Choices();
    const auto set = [&](auto change) {
        return isAvailable ? std::function<void(bool)>([this, change](bool isOn) {
            ReportingChoices changed = reports_.Choices();
            change(changed, isOn);
            SetReporting(changed);
        }) : nullptr;
    };
    Card(at, [&](Rect& in) { SettingSwitch(in, reporting_words::kCrashTitle, reporting_words::kCrashDetail, {}, isAvailable && choices.crashes == true, set([](ReportingChoices& one, bool isOn) { one.crashes = isOn; })); });
    Card(at, [&](Rect& in) { SettingSwitch(in, reporting_words::kUsageTitle, reporting_words::kUsageDetail, {}, isAvailable && choices.usage, set([](ReportingChoices& one, bool isOn) { one.usage = isOn; })); });
    if (!isAvailable) SignLabel(at, icons::kNote, reporting_words::kUnavailable, 11.5f, theme::kDim, theme::kDim, Px(14));
    Card(at, [&](Rect& in) {
        Label(in, "Its log", Style(13).Strong().Wrapped(), theme::kText, Px(6));
        Label(in, "What the app and its host did is written in files on this PC, without what is in your sessions.", Style(12).Wrapped(), theme::kDim, Px(10));
        const ButtonWords show{.label = "Show in Explorer"};
        Button(in.CutTop(ButtonHeight(Size::Usual)).CutLeft(ButtonWidth(show)), show, Look::Raised, [this] { ShellExecuteW(window_, L"open", StateDirectory().c_str(), nullptr, nullptr, SW_SHOWNORMAL); });
    });
}

}
