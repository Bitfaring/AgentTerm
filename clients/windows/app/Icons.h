#pragma once
#include <optional>
#include <string>

#include "Agents.h"
#include "Theme.h"

/// Signs. Most are of "Segoe Fluent Icons", which "Segoe MDL2 Assets" has at the same places. Those
/// that have to look as on the Mac and the iPhone are the app's own, at places no font has:
/// `Window::Sign` draws either.
namespace agentterm::icons {
inline constexpr wchar_t kFirstOwn = 0xF8D0, kLastOwn = 0xF8FF;
inline constexpr const wchar_t* kTerminal = L"\uF8D0";
inline constexpr const wchar_t* kSparkle = L"\uF8D1";
inline constexpr const wchar_t* kCode = L"\uF8D2";
inline constexpr const wchar_t* kCompass = L"\uF8D3";
inline constexpr const wchar_t* kAirplane = L"\uF8D4";
inline constexpr const wchar_t* kFolder = L"\uF8D5";
inline constexpr const wchar_t* kComputer = L"\uF8D6";
inline constexpr const wchar_t* kLaptop = L"\uF8D7";
inline constexpr const wchar_t* kQr = L"\uF8D8";
inline constexpr const wchar_t* kUpDown = L"\uF8D9";
inline constexpr const wchar_t* kDone = L"\uF8DA";
inline constexpr const wchar_t* kNeedsLeave = L"\uF8DB";
inline constexpr const wchar_t* kAsks = L"\uF8DC";
inline constexpr const wchar_t* kWorking = L"\uF8DD";
inline constexpr const wchar_t* kNote = L"\uF8DE";
inline constexpr const wchar_t* kAlert = L"\uF8DF";
inline constexpr const wchar_t* kMissing = L"\uF8E0";
inline constexpr const wchar_t* kLinked = L"\uF8E1";
inline constexpr const wchar_t* kSplitRight = L"\uF8E2";
inline constexpr const wchar_t* kSplitBelow = L"\uF8E3";
inline constexpr const wchar_t* kInstall = L"\uF8E4";
inline constexpr const wchar_t* kWarning = L"\uF8E5";
inline constexpr const wchar_t* kNotAdded = L"\uF8E6";

inline constexpr const wchar_t* kPhone = L"\uE8EA";
inline constexpr const wchar_t* kTablet = L"\uE70A";
inline constexpr const wchar_t* kDown = L"\uE70D";
inline constexpr const wchar_t* kUp = L"\uE70E";
inline constexpr const wchar_t* kRight = L"\uE76C";
inline constexpr const wchar_t* kUpward = L"\uE74A";
inline constexpr const wchar_t* kDownward = L"\uE74B";
inline constexpr const wchar_t* kAdd = L"\uE710";
inline constexpr const wchar_t* kSettings = L"\uE713";
inline constexpr const wchar_t* kClose = L"\uE711";
inline constexpr const wchar_t* kWindowClose = L"\uE8BB";
inline constexpr const wchar_t* kMinimize = L"\uE921";
inline constexpr const wchar_t* kMaximize = L"\uE922";
inline constexpr const wchar_t* kRestore = L"\uE923";
inline constexpr const wchar_t* kPin = L"\uE840";
inline constexpr const wchar_t* kUnpin = L"\uE77A";
inline constexpr const wchar_t* kSearch = L"\uE721";
inline constexpr const wchar_t* kMicrophone = L"\uE720";
inline constexpr const wchar_t* kSpeaker = L"\uE767";
inline constexpr const wchar_t* kStop = L"\uE71A";
inline constexpr const wchar_t* kCheck = L"\uE73E";
inline constexpr const wchar_t* kCopy = L"\uE8C8";
inline constexpr const wchar_t* kPaste = L"\uE77F";
inline constexpr const wchar_t* kDelete = L"\uE74D";
inline constexpr const wchar_t* kShield = L"\uEA18";
inline constexpr const wchar_t* kOpen = L"\uE8A7";
inline constexpr const wchar_t* kPuzzle = L"\uEA86";
inline constexpr const wchar_t* kPrivacy = L"\uE72E";
inline constexpr const wchar_t* kHand = L"\uF8E7";
inline constexpr const wchar_t* kStopped = L"\uF8E8";
inline constexpr const wchar_t* kInterrupted = L"\uF8E9";
inline constexpr const wchar_t* kWifi = L"\uE701";
inline constexpr const wchar_t* kGlobe = L"\uE774";
inline constexpr const wchar_t* kRefresh = L"\uE72C";
inline constexpr const wchar_t* kBell = L"\uEA8F";
inline constexpr const wchar_t* kCamera = L"\uE722";
inline constexpr const wchar_t* kUnreachable = L"\uEB55";

struct Look {
    const wchar_t* icon;
    Color color;
};
/// The mark of what an agent does, as on the Mac and the iPhone.
inline Look Of(AgentMark mark) {
    switch (mark) {
    case AgentMark::Working: return {kWorking, theme::kBlue};
    case AgentMark::Permission: return {kNeedsLeave, theme::kOrange};
    case AgentMark::Asking: return {kAsks, theme::kOrange};
    case AgentMark::Done: break;
    case AgentMark::Stopped: return {kStopped, theme::kRed};
    case AgentMark::Interrupted: return {kInterrupted, theme::kDim};
    }
    return {kDone, theme::kGreen};
}
/// How each agent is shown: one accent color and one sign, as on the Mac and the iPhone.
inline Look Agent(const std::string& agent) {
    if (agent == "claude") return {kSparkle, theme::kClaude};
    if (agent == "codex") return {kCode, theme::kCodex};
    if (agent == "agy") return {kCompass, theme::kAntigravity};
    if (agent == "copilot") return {kAirplane, theme::kCopilot};
    return {kTerminal, theme::kShell};
}

/// The device that decides a session's size, or is paired, by its kind; none for a computer or one
/// that is not known, as in the other apps.
inline const wchar_t* Device(const std::optional<std::string>& kind) {
    return kind == "iphone" ? kPhone : kind == "ipad" ? kTablet : nullptr;
}
}
