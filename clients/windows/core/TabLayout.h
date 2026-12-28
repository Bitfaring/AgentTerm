#pragma once
#include <functional>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Json.h"

namespace agentterm {

/// How the tabs are arranged, the same on every device: their order, and which are pinned, always
/// first. As clients/Sources/AgentTermProtocol/Sessions/TabLayout.swift.
class TabLayout {
public:
    const std::vector<std::string>& Order() const { return order_; }
    bool IsPinned(const std::string& id) const { return pinned_.contains(id); }

    /// Drops tabs that are gone and adds new ones at the end. Tabs of kinds this app does not know,
    /// which `owns` says, are left alone for the one that does.
    void Sync(const std::vector<std::string>& live, const std::function<bool(const std::string&)>& owns);
    /// To just before another, or to the end. It takes on the place it lands in, pinned or not.
    void MoveBefore(const std::string& id, const std::optional<std::string>& target);
    void MoveAfter(const std::string& id, const std::string& target);
    void SetPinned(const std::string& id, bool isPinned);

    bool operator==(const TabLayout&) const = default;
    friend void to_json(Json& json, const TabLayout& value);
    friend void from_json(const Json& json, TabLayout& value);

private:
    bool Has(const std::string& id) const;
    void Adopt(const std::string& id, const std::string& other);
    void Normalize();

    std::vector<std::string> order_;
    std::set<std::string> pinned_;
};

/// Whether a name in a layout is a session's.
inline bool IsSessionTab(const std::string& id) { return id.starts_with("s:"); }

}
