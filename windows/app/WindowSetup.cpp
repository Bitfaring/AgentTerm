#include <windows.h>

#include <algorithm>
#include <cmath>

#include "Channel.h"
#include "Files.h"
#include "Icons.h"
#include "Text.h"
#include "Window.h"

namespace agentterm {

namespace {

constexpr const char* kSteps[] = {"Welcome", "Reports", "Folders", "Permissions", "Agent Hooks", "iPhone"};
enum Step { kWelcome, kReports, kFolders, kPermissions, kHooks, kPhone, kStepCount };

}

// ---- The onboarding: what the app needs to be set up, a step at a time, each of which can be skipped

void Window::OfferOnboarding() {
    const auto& report = local_->Setup();
    // Once a run of the app, and only where an agent on this PC misses something.
    if (!report || !report->busy.empty() || std::exchange(isOnboardingOffered_, true)) return;
    if (report->NeedsSetup() && !looks_.hidesOnboarding && !Variable("AGENTTERM_NO_ONBOARDING") && !remote_ && !HasModal()) OpenPanel(Panel::Onboarding);
}

void Window::ShowStep(int step) {
    // Reports only while it is to be answered.
    if (step == kReports && !asksReporting_) step += step_ > step ? -1 : 1;
    step_ = std::clamp(step, 0, kStepCount - 1);
    panelScroll_ = 0;
    if (IsAtPermissions()) CheckPermissions();
    if (step_ == kHooks) Host().AskForSetup();
    Changed();
}

bool Window::IsAtPermissions() const { return step_ == kPermissions; }

void Window::FinishOnboarding() {
    if (hidesOnboarding_) looks_.hidesOnboarding = true, SavePreferences();
    ClosePanel();
}

void Window::OnboardingPanel(Rect& at) {
    HostModel& host = Host();
    const auto heading = [&](const std::string& title, const std::string& text) {
        Label(at, title, Style(17).Strong().Wrapped(), theme::kText, Px(10));
        Label(at, text, Style(13).Wrapped(), theme::kDim, Px(14));
    };
    const auto button = [&](const std::string& label, std::function<void()> act, bool isEnabled = true) {
        const ButtonWords words{.label = label};
        Button(at.CutTop(ButtonHeight(Size::Usual)).CutLeft(ButtonWidth(words)), words, Look::Raised, std::move(act), isEnabled);
    };
    switch (step_) {
    case kWelcome:
        Sign(icons::kTerminal, at.CutTop(Px(44)).CutLeft(Px(48)), 44, theme::kDim, theme::kSheet);
        at.CutTop(Px(16));
        Label(at, "Welcome to " + std::string(channel::kAppName), Style(22).Strong().Wrapped(), theme::kText, Px(12));
        Label(at, "A terminal for coding agents. Start Claude Code, Codex, Copilot CLI and Antigravity in your projects, see what each is doing, answer them when they wait for you, and carry on from your iPhone.", Style(13).Wrapped(), theme::kText, Px(12));
        return Label(at, "The next steps set it up. Each can be skipped, and done later in Settings.", Style(13).Wrapped(), theme::kDim);
    case kReports: return ReportingStep(at);
    case kFolders:
        heading("Your projects", "Add the folders of your projects: their agents are kept together, and your iPhone lists them too.");
        if (host.Folders().empty()) Label(at, "No folders yet.", Style(13).Wrapped(), theme::kDim, Px(14));
        for (const std::string& folder : host.Folders()) SignLabel(at, icons::kFolder, ShortPath(folder, host.IsLocal() ? HomeDirectory() : std::string()), 12.5f, theme::kText, theme::kText, Px(6));
        if (!host.Folders().empty()) at.CutTop(Px(8));
        return button("Add Folder…", [this] { AddFolder(); }, host.State() == HostLink::State::Connected);
    case kPermissions: return PermissionSettings(at);
    case kHooks:
        Label(at, "Agent Hooks", Style(17).Strong().Wrapped(), theme::kText, Px(10));
        return AgentList(at);
    case kPhone:
        heading("Your iPhone", "AgentTerm on your iPhone shows your sessions, and lets you answer your agents and start new ones. It reaches this PC directly on the same network, and over Tailscale from anywhere else, by itself.");
        return button("Pair Device…", [this] {
            FinishOnboarding();
            if (remote_) ShowComputer({});
            OpenPanel(Panel::PairDevice);
        });
    default: return;
    }
}

// ---- What is reported to the developer

void Window::ReportStart(const std::optional<CrashNote>& crash) {
    if (crash) reports_.Crashed(crash->code, crash->where, crash->release);
    Report(ReportedEvent::AppOpen());
    // At once, whatever else is: until it is answered nothing is sent.
    if (reports_.ShouldAsk() && !Variable("AGENTTERM_NO_ONBOARDING")) isOnboardingOffered_ = true, OpenPanel(Panel::Onboarding);
}

void Window::Report(const ReportedEvent& event) {
    reports_.Record(event);
    if (reports_.Client() == looks_.reportClient) return;
    looks_.reportClient = reports_.Client();
    SavePreferences();
}

void Window::SetReporting(const ReportingChoices& choices) {
    const bool isAnswer = !reports_.Choices().crashes;
    reports_.SetChoices(choices);
    looks_.reporting = choices;
    looks_.reportClient = reports_.Client();
    SavePreferences();
    // The app was open before it was allowed to say so.
    if (isAnswer) Report(ReportedEvent::AppOpen());
    Changed();
}

void Window::CountPairing() {
    if (panel_ != Panel::PairDevice || isPairingCounted_) return;
    for (const RemoteWayState& way : local_->Ways())
        if (way.way == RemoteWay::Tailscale) isPairingCounted_ = true, Report(ReportedEvent::PairDeviceOpened(way.readiness));
}

void Window::ReportingStep(Rect& at) {
    Rect head = at.CutTop(Px(24));
    Sign(icons::kHand, head.CutLeft(Px(24)), 18, theme::kDim, theme::kDim);
    canvas_->Text(reporting_words::kTitle, head.Inset(Px(6), 0), Style(16).Strong(), theme::kText);
    at.CutTop(Px(10));
    Label(at, reporting_words::kIntro, Style(13).Wrapped(), theme::kDim, Px(14));
    Card(at, [&](Rect& in) { SettingSwitch(in, reporting_words::kCrashTitle, reporting_words::kCrashDetail, {}, offered_.crashes == true, [this](bool isOn) { offered_.crashes = isOn, Changed(); }); });
    Card(at, [&](Rect& in) { SettingSwitch(in, reporting_words::kUsageTitle, reporting_words::kUsageDetail, {}, offered_.usage, [this](bool isOn) { offered_.usage = isOn, Changed(); }); });
    Label(at, reporting_words::kFooter, Style(11.5f).Wrapped(), theme::kDim);
}

void Window::DrawOnboarding() {
    const Rect whole = Whole();
    const float head = Px(54), foot = Px(56), width = std::min(Px(720), whole.w - Px(24)), height = std::min(Px(460) + head + foot, whole.h - Px(24));
    Rect box{std::round((whole.w - width) / 2), std::round((whole.h - height) / 2), width, height};
    DrawSheet(box, whole, true, nullptr);
    // On the window's own ground, as it is what the window will look like.
    canvas_->Round(box, Px(10), theme::kTerminal);
    canvas_->Outline(box, Px(10), 1, theme::kSheetEdge);
    Rect top = box.CutTop(head), bottom = box.CutBottom(foot);
    canvas_->Fill({top.x, top.Bottom() - 1, top.w, 1}, theme::kHairline);
    canvas_->Fill({bottom.x, bottom.y, bottom.w, 1}, theme::kHairline);

    const auto isShown = [this](int step) { return step != kReports || asksReporting_; };
    float used = -Px(18);
    for (int index = 0; index < kStepCount; ++index)
        if (isShown(index)) used += canvas_->Measure(kSteps[index], Style(12).Strong()).x + Px(38);
    float x = std::round(top.Center().x - used / 2);
    for (int index = 0; index < kStepCount; ++index) {
        if (!isShown(index)) continue;
        const bool isNow = index == step_;
        const Rect at{x, std::round(top.Center().y - Px(12)), canvas_->Measure(kSteps[index], Style(12).Strong()).x + Px(20), Px(24)};
        if (isNow || IsOver(at)) canvas_->Round(at, Px(12), Color::White(isNow ? 0.12f : 0.06f));
        canvas_->Text(kSteps[index], at, (isNow ? Style(12).Strong() : Style(12)).Aligned(Align::Middle), isNow ? theme::kText : theme::kDim);
        AddHit({.area = at, .act = [this, index] { ShowStep(index); }, .role = Role::Tab, .name = kSteps[index], .isOn = isNow});
        x = at.Right() + Px(18);
        if (index + 1 < kStepCount) Sign(icons::kRight, {at.Right(), at.y, Px(18), at.h}, 8, theme::kFaint);
    }

    const float padding = Px(24);
    const auto draw = [this](Rect& at) { OnboardingPanel(at); };
    ScrollIn(box, HeightOf(box.w - padding * 2, draw) + padding * 2, panelScroll_, panelOverflow_, [&] {
        Rect at{box.x + padding, box.y + padding - panelScroll_, box.w - padding * 2, 0};
        draw(at);
    });

    Rect row = bottom.Inset(Px(14), 0);
    const bool isLast = step_ == kStepCount - 1;
    const auto next = [this, isLast] {
        // Its Next is the answer: what its switches say is kept.
        if (step_ == kReports) SetReporting(offered_);
        isLast ? FinishOnboarding() : ShowStep(step_ + 1);
    };
    Rect buttons = row;
    ButtonIn(buttons, {.label = isLast ? "Done" : "Next"}, Look::Main, next);
    if (step_ > 0) ButtonIn(buttons, {.label = "Back"}, Look::Raised, [this] { ShowStep(step_ - 1); });
    ButtonIn(buttons, {.label = "Skip"}, Look::Raised, [this] { FinishOnboarding(); });
    Rect hide{row.x, std::round(row.Center().y - Px(10)), Px(200), Px(20)};
    CheckBox(hide, "Don't show this again", hidesOnboarding_, [this](bool isOn) { hidesOnboarding_ = isOn, Changed(); });
    defaultAct_ = next;
}

}
