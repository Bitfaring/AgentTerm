#pragma once
#include <optional>
#include <string>

#include "Theme.h"

/// Signs of "Segoe Fluent Icons", which "Segoe MDL2 Assets" has at the same places.
namespace agentterm::icons {
inline constexpr const wchar_t* kTerminal = L"\uE756";
inline constexpr const wchar_t* kAgent = L"\uE99A";
inline constexpr const wchar_t* kCode = L"\uE943";
inline constexpr const wchar_t* kRocket = L"\uE7C8";
inline constexpr const wchar_t* kAirplane = L"\uE709";
inline constexpr const wchar_t* kComputer = L"\uE977";
inline constexpr const wchar_t* kPhone = L"\uE8EA";
inline constexpr const wchar_t* kDown = L"\uE70D";
inline constexpr const wchar_t* kUp = L"\uE70E";
inline constexpr const wchar_t* kUpward = L"\uE74A";
inline constexpr const wchar_t* kDownward = L"\uE74B";
inline constexpr const wchar_t* kAdd = L"\uE710";
inline constexpr const wchar_t* kFolder = L"\uE8B7";
inline constexpr const wchar_t* kSettings = L"\uE713";
inline constexpr const wchar_t* kClose = L"\uE711";
inline constexpr const wchar_t* kWindowClose = L"\uE8BB";
inline constexpr const wchar_t* kMinimize = L"\uE921";
inline constexpr const wchar_t* kMaximize = L"\uE922";
inline constexpr const wchar_t* kRestore = L"\uE923";
inline constexpr const wchar_t* kPin = L"\uE718";
inline constexpr const wchar_t* kUnpin = L"\uE77A";
inline constexpr const wchar_t* kSearch = L"\uE721";
inline constexpr const wchar_t* kCheck = L"\uE73E";
inline constexpr const wchar_t* kWarning = L"\uE7BA";
inline constexpr const wchar_t* kCopy = L"\uE8C8";
inline constexpr const wchar_t* kPaste = L"\uE77F";
inline constexpr const wchar_t* kDelete = L"\uE74D";
inline constexpr const wchar_t* kShield = L"\uEA18";
inline constexpr const wchar_t* kOpen = L"\uE8A7";
inline constexpr const wchar_t* kDot = L"\uE915";

struct AgentLook {
    const wchar_t* icon;
    Color color;
};
/// How each agent is shown: one accent color and one sign, as on the Mac and the iPhone.
inline AgentLook Agent(const std::optional<std::string>& agent) {
    if (agent == "claude") return {kAgent, theme::kOrange};
    if (agent == "codex") return {kCode, theme::kGreen};
    if (agent == "agy") return {kRocket, theme::kBlue};
    if (agent == "copilot") return {kAirplane, theme::kPurple};
    return {kTerminal, theme::kDim};
}
}
