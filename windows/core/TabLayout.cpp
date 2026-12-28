#include "TabLayout.h"

#include <algorithm>

namespace agentterm {

bool TabLayout::Has(const std::string& id) const {
    return std::find(order_.begin(), order_.end(), id) != order_.end();
}

void TabLayout::Sync(const std::vector<std::string>& live, const std::function<bool(const std::string&)>& owns) {
    std::set<std::string> existing(live.begin(), live.end());
    for (const auto& id : order_)
        if (!owns(id)) existing.insert(id);
    std::erase_if(order_, [&](const std::string& id) { return !existing.contains(id); });
    for (const auto& id : live)
        if (!Has(id)) order_.push_back(id);
    std::erase_if(pinned_, [&](const std::string& id) { return !existing.contains(id); });
    Normalize();
}

void TabLayout::MoveBefore(const std::string& id, const std::optional<std::string>& target) {
    if (!Has(id) || id == target) return;
    std::erase(order_, id);
    const auto at = target ? std::find(order_.begin(), order_.end(), *target) : order_.end();
    if (at != order_.end()) {
        order_.insert(at, id);
        Adopt(id, *target);
    } else {
        order_.push_back(id);
        pinned_.erase(id);
    }
    Normalize();
}

void TabLayout::MoveAfter(const std::string& id, const std::string& target) {
    if (id == target || !Has(target) || !Has(id)) return;
    std::erase(order_, id);
    order_.insert(std::find(order_.begin(), order_.end(), target) + 1, id);
    Adopt(id, target);
    Normalize();
}

void TabLayout::SetPinned(const std::string& id, bool isPinned) {
    if (!Has(id)) return;
    if (isPinned) {
        pinned_.insert(id);
    } else {
        pinned_.erase(id);
        // Right after the pinned tabs, where it was in view.
        std::erase(order_, id);
        order_.insert(order_.begin() + std::count_if(order_.begin(), order_.end(), [&](const auto& one) { return IsPinned(one); }), id);
    }
    Normalize();
}

void TabLayout::Adopt(const std::string& id, const std::string& other) {
    if (pinned_.contains(other))
        pinned_.insert(id);
    else
        pinned_.erase(id);
}

void TabLayout::Normalize() {
    std::stable_partition(order_.begin(), order_.end(), [&](const std::string& id) { return IsPinned(id); });
}

void to_json(Json& json, const TabLayout& value) {
    json = {{"order", value.order_}, {"pinned", value.pinned_}};
}

void from_json(const Json& json, TabLayout& value) {
    json.at("order").get_to(value.order_);
    json.at("pinned").get_to(value.pinned_);
}

}
