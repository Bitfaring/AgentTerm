#include "AwakeKeeper.h"

#include <algorithm>

namespace agentterm {

namespace {
constexpr int64_t kMostMinutes = 7 * 24 * 60;

std::optional<double> UntilIn(const std::optional<int64_t>& minutes) {
    return minutes ? std::optional(Now() + double(*minutes) * 60) : std::nullopt;
}

bool IsOnPower() {
    SYSTEM_POWER_STATUS power;
    // Not known, as on a desktop PC: on power.
    return !GetSystemPowerStatus(&power) || power.ACLineStatus != 0;
}
}

void AwakeKeeper::Restore(bool isOn, const KeepAwakeOptions& options) {
    isOn_ = isOn;
    options_ = options;
}

bool AwakeKeeper::Set(bool isOn) {
    if (isOn == isOn_) return false;
    isOn_ = isOn;
    options_.until = isOn ? UntilIn(options_.minutes) : std::nullopt;
    Apply();
    return true;
}

bool AwakeKeeper::Set(KeepAwakeOptions options) {
    if (options.minutes) options.minutes = *options.minutes > 0 ? std::optional(std::min(*options.minutes, kMostMinutes)) : std::nullopt;
    // When the hold ends is the host's to say.
    options.until = !isOn_ ? std::nullopt : options.minutes != options_.minutes ? UntilIn(options.minutes) : options_.until;
    if (options == options_) return false;
    options_ = options;
    Apply();
    return true;
}

void AwakeKeeper::Apply() {
    Update();
    LookAgainWhenDue();
    events_.changed();
}

bool AwakeKeeper::IsNeeded(const std::vector<SessionInfo>& sessions, const KeepAwakeOptions& options) {
    if (!options.onlyWhileWorking) return !sessions.empty();
    return std::any_of(sessions.begin(), sessions.end(), [](const SessionInfo& info) { return info.Mark() == AgentMark::Working; });
}

void AwakeKeeper::Update() {
    if (isOn_ && options_.until && *options_.until <= Now()) {
        isOn_ = false;
        options_.until.reset();
        events_.changed();
    }
    const bool isWanted = isOn_ && IsNeeded(events_.sessions(), options_) && (!options_.onlyOnPower || IsOnPower());
    if (Hold(isWanted, options_.display) || !isWanted) {
        if (refusal_ && isWanted) events_.heldAgain(*refusal_);
        refusal_.reset();
    } else if (!refusal_) {
        const PartFailure failure = PartFailure::Make("keepAwake", std::nullopt, "Windows would not hold it, so the PC may sleep while sessions run. AgentTerm asks again every few seconds.");
        refusal_ = failure.id;
        events_.refused(failure);
    }
}

bool AwakeKeeper::Hold(bool isWanted, bool withDisplay) {
    if (isWanted && !request_) {
        REASON_CONTEXT reason{};
        reason.Version = POWER_REQUEST_CONTEXT_VERSION;
        reason.Flags = POWER_REQUEST_CONTEXT_SIMPLE_STRING;
        wchar_t words[] = L"AgentTerm's sessions are running";
        reason.Reason.SimpleReasonString = words;
        request_ = PowerCreateRequest(&reason);
        if (request_ == INVALID_HANDLE_VALUE) request_ = nullptr;
    }
    if (!request_) return !isWanted;
    const auto set = [&](POWER_REQUEST_TYPE type, bool isHeld, bool& holds) {
        if (isHeld == holds) return;
        if (isHeld ? PowerSetRequest(request_, type) : PowerClearRequest(request_, type)) holds = isHeld;
    };
    set(PowerRequestSystemRequired, isWanted, holdsSystem_);
    set(PowerRequestDisplayRequired, isWanted && withDisplay, holdsDisplay_);
    return holdsSystem_ == isWanted;
}

void AwakeKeeper::LookAgainWhenDue() {
    if (!isOn_ || !options_.until) return;
    const double left = std::max(0.0, *options_.until - Now()) + 0.05;
    loop_.After(std::chrono::milliseconds(int64_t(left * 1000)), [this] { Update(); });
}

void AwakeKeeper::LetGo() {
    if (request_) CloseHandle(request_);
    request_ = nullptr;
    holdsSystem_ = holdsDisplay_ = false;
}

}
