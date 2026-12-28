#pragma once
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "Json.h"

namespace agentterm {

/// The parts of a project's place in the window: the tab on the left, one on the right and one
/// below the two.
enum class SplitPart : uint8_t { Main, Right, Below };

/// Which of a project's tabs are on show, where, and which has the keyboard. As
/// clients/Sources/AgentTermProtocol/Sessions/TabSplit.swift, which says why each rule is as it is. Every answer
/// takes the project's tabs in the strip's order. A tab is never shown in two parts.
class TabSplit {
public:
    using Members = std::vector<std::string>;

    /// A part turned on while no tab was left to show waits for the shell launched for it, known by
    /// the number the launch was asked with.
    struct Wait {
        SplitPart part;
        int64_t request;
        std::string shell;
        bool operator==(const Wait&) const = default;
    };

    TabSplit() = default;
    explicit TabSplit(std::string main, std::string right = {}, std::string below = {}) : main_(std::move(main)), right_(std::move(right)), below_(std::move(below)) {}

    std::vector<SplitPart> Parts(const Members& members) const;
    bool Has(SplitPart part, const Members& members) const;
    /// The tab a part shows, or an empty one.
    std::string Tab(SplitPart part, const Members& members) const;
    std::optional<SplitPart> PartShowing(const std::string& item, const Members& members) const;
    SplitPart FocusedPart(const Members& members) const;
    std::string FocusedTab(const Members& members) const { return Tab(FocusedPart(members), members); }
    double Across() const { return across_; }
    double Down() const { return down_; }
    const std::vector<Wait>& Waits() const { return waits_; }

    void Focus(SplitPart part) { focus_ = part; }
    /// Puts a tab in front, in the part that waits for it, that shows it, or that has the keyboard.
    void Place(const std::string& item, const Members& members);
    /// False when it is refused, nothing changed: the left's tab, with none free to take its place.
    bool Show(const std::string& item, SplitPart part, const Members& members);
    /// The tab it shows now; empty when none was left, and it waits for the shell the caller
    /// launches with `request`.
    std::string TurnOn(SplitPart part, const Members& members, int64_t request);
    void TurnOff(SplitPart part);
    void SetAcross(double share);
    void SetDown(double share);

    /// The host made the shell of a launch. False when no part here waits for it.
    bool Launched(int64_t request, const std::string& shell);
    void StopWaiting(int64_t request);
    void StopWaiting() { waits_.clear(); }
    /// Before the tabs take another order: what the left shows without having been asked to is the
    /// first of them, and would become another.
    void Keep(const Members& members) { main_ = Tab(SplitPart::Main, members); }
    /// After the project's tabs changed. `next` is the one before the left's that ended.
    void Tidy(const Members& members, const std::string& next = {});

    bool operator==(const TabSplit&) const = default;
    friend void to_json(Json& json, const TabSplit& value);
    friend void from_json(const Json& json, TabSplit& value);

private:
    std::string& Of(SplitPart part) { return part == SplitPart::Main ? main_ : part == SplitPart::Right ? right_ : below_; }
    void Set(SplitPart part, std::string item);
    bool TakeNew(const std::string& item, const Members& members);
    /// The first tab that no part shows.
    std::string Free(const Members& members) const;

    std::string main_, right_, below_;
    SplitPart focus_ = SplitPart::Main;
    double across_ = 0.5, down_ = 0.62;
    std::vector<Wait> waits_;
};

/// Why a move of a tab to another part is refused.
inline constexpr const char* kLeftKeepsIt = "The left always shows a tab, and this project has none free to take this one's place. Open another agent or shell first.";

}
