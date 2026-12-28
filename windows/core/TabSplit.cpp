#include "TabSplit.h"

#include <algorithm>

namespace agentterm {

namespace {
bool Contains(const TabSplit::Members& members, const std::string& item) { return !item.empty() && std::find(members.begin(), members.end(), item) != members.end(); }
constexpr const char* kPartNames[] = {"main", "right", "below"};
}

std::vector<SplitPart> TabSplit::Parts(const Members& members) const {
    std::vector<SplitPart> parts = {SplitPart::Main};
    if (Contains(members, right_)) parts.push_back(SplitPart::Right);
    if (Contains(members, below_)) parts.push_back(SplitPart::Below);
    return parts;
}

bool TabSplit::Has(SplitPart part, const Members& members) const {
    const auto parts = Parts(members);
    return std::find(parts.begin(), parts.end(), part) != parts.end();
}

std::string TabSplit::Tab(SplitPart part, const Members& members) const {
    const std::string right = Contains(members, right_) ? right_ : std::string(), below = Contains(members, below_) ? below_ : std::string();
    if (part == SplitPart::Right) return right;
    if (part == SplitPart::Below) return below;
    const auto isOther = [&](const std::string& item) { return item == right || item == below; };
    if (Contains(members, main_) && !isOther(main_)) return main_;
    const auto found = std::find_if_not(members.begin(), members.end(), isOther);
    return found == members.end() ? std::string() : *found;
}

std::optional<SplitPart> TabSplit::PartShowing(const std::string& item, const Members& members) const {
    for (const SplitPart part : Parts(members))
        if (Tab(part, members) == item) return part;
    return std::nullopt;
}

SplitPart TabSplit::FocusedPart(const Members& members) const { return Has(focus_, members) ? focus_ : SplitPart::Main; }

std::string TabSplit::Free(const Members& members) const {
    const auto found = std::find_if(members.begin(), members.end(), [&](const std::string& item) { return !PartShowing(item, members); });
    return found == members.end() ? std::string() : *found;
}

void TabSplit::Set(SplitPart part, std::string item) {
    Of(part) = std::move(item);
    std::erase_if(waits_, [part](const Wait& wait) { return wait.part == part; });
}

void TabSplit::Place(const std::string& item, const Members& members) {
    if (TakeNew(item, members)) return;
    if (const auto part = PartShowing(item, members)) {
        focus_ = *part;
        if (part == SplitPart::Main) main_ = item;
        return;
    }
    focus_ = FocusedPart(members);
    Set(focus_, item);
}

bool TabSplit::Show(const std::string& item, SplitPart part, const Members& members) {
    if (!Contains(members, item)) return false;
    const std::string before = Tab(part, members);
    if (const auto from = PartShowing(item, members); from && *from != part) {
        if (!before.empty()) {
            Set(*from, before);
        } else if (from == SplitPart::Main) {
            std::string free = Free(members);
            if (free.empty()) return false;
            main_ = std::move(free);
        } else {
            Set(*from, {});
        }
    }
    Set(part, item);
    focus_ = part;
    return true;
}

std::string TabSplit::TurnOn(SplitPart part, const Members& members, int64_t request) {
    std::string shown = Has(part, members) ? Tab(part, members) : std::string();
    if (shown.empty()) {
        shown = Free(members);
        if (shown.empty()) {
            std::erase_if(waits_, [part](const Wait& wait) { return wait.part == part; });
            waits_.push_back({part, request, {}});
            return {};
        }
        // The left keeps what it shows, picked or not.
        main_ = Tab(SplitPart::Main, members);
        Set(part, shown);
    }
    focus_ = part;
    return shown;
}

void TabSplit::TurnOff(SplitPart part) {
    if (part == SplitPart::Main) return;
    Set(part, {});
    if (focus_ == part) focus_ = SplitPart::Main;
}

void TabSplit::SetAcross(double share) { across_ = std::clamp(share, 0.15, 0.85); }
void TabSplit::SetDown(double share) { down_ = std::clamp(share, 0.15, 0.9); }

bool TabSplit::Launched(int64_t request, const std::string& shell) {
    for (Wait& wait : waits_)
        if (wait.request == request && wait.shell.empty()) return wait.shell = shell, true;
    return false;
}

void TabSplit::StopWaiting(int64_t request) {
    std::erase_if(waits_, [request](const Wait& wait) { return wait.request == request; });
}

bool TabSplit::TakeNew(const std::string& item, const Members& members) {
    if (!Contains(members, item) || PartShowing(item, members)) return false;
    const auto found = std::find_if(waits_.begin(), waits_.end(), [&](const Wait& wait) { return wait.shell == item; });
    if (found == waits_.end()) return false;
    const SplitPart part = found->part;
    Set(part, item);
    focus_ = part;
    return true;
}

void TabSplit::Tidy(const Members& members, const std::string& next) {
    if (!right_.empty() && !Contains(members, right_)) Set(SplitPart::Right, {});
    if (!below_.empty() && !Contains(members, below_)) Set(SplitPart::Below, {});
    // A copy: one that is taken leaves the list.
    for (const Wait& wait : std::vector<Wait>(waits_))
        if (!wait.shell.empty()) TakeNew(wait.shell, members);
    std::erase_if(waits_, [](const Wait& wait) { return !wait.shell.empty(); });
    if (!Contains(members, main_)) main_ = Contains(members, next) && next != right_ && next != below_ ? next : std::string();
    if (Tab(SplitPart::Main, members).empty() && !(right_.empty() && below_.empty())) {
        const SplitPart from = right_.empty() ? SplitPart::Below : SplitPart::Right;
        std::string moved = Of(from);
        Set(from, {});
        main_ = std::move(moved);
    }
    focus_ = FocusedPart(members);
}

void to_json(Json& json, const TabSplit& value) {
    json = {{"focus", kPartNames[int(value.focus_)]}, {"across", value.across_}, {"down", value.down_}};
    if (!value.main_.empty()) json["main"] = value.main_;
    if (!value.right_.empty()) json["right"] = value.right_;
    if (!value.below_.empty()) json["below"] = value.below_;
}

void from_json(const Json& json, TabSplit& value) {
    value = TabSplit(json.value("main", std::string()), json.value("right", std::string()), json.value("below", std::string()));
    const std::string focus = json.value("focus", std::string(kPartNames[0]));
    for (int part = 0; part < 3; ++part)
        if (focus == kPartNames[part]) value.focus_ = SplitPart(part);
    value.SetAcross(json.value("across", value.across_));
    value.SetDown(json.value("down", value.down_));
}

}
