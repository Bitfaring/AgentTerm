#pragma once
#include <functional>
#include <optional>
#include <set>
#include <string>

#include "Loop.h"
#include "PushCenter.h"

namespace agentterm {

/// Keeps the devices' Live Activities true through Apple while their app sleeps. Used on the host's
/// loop. As clients/Sources/AgentTermHost/Devices/ActivityFeed.swift.
class ActivityFeed {
public:
    struct Uses {
        std::function<AgentsStatus()> status;
        /// The devices connected with their app in front, which keep their own.
        std::function<std::set<std::string>()> present;
        std::function<void(const PushCenter::Push&)> deliver;
    };
    ActivityFeed(Loop& loop, PushCenter& push, Uses uses) : loop_(loop), push_(push), uses_(std::move(uses)) {}

    /// The host's state changed, or may have: a burst of changes is one update.
    void Update(bool isForced = false);
    /// iOS shows an activity as out of date when no update came for a while: sent again before,
    /// while agents work.
    void RefreshIfOld();
    /// A device went away: when the activities were ended while it was present, it is sent the end now.
    void WentAway(const std::string& device);

private:
    void Send();
    void EndIfIdle();

    Loop& loop_;
    PushCenter& push_;
    const Uses uses_;
    std::optional<AgentsStatus> last_;
    bool isPending_ = false, hasEnded_ = false;
    double sentAt_ = 0;
    /// Since when nothing has worked or waited.
    std::optional<double> idleSince_;
    std::set<std::string> endSent_;
};

}
