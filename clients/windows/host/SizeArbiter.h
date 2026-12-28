#pragma once
#include <map>
#include <optional>
#include <set>
#include <vector>

#include "Protocol.h"

namespace agentterm {

using ClientId = uint64_t;

/// Decides the size of a terminal several clients look at: the one being used wins. Merely watching
/// never takes the size away from it, and when it leaves its size stays until someone uses the
/// session again. As clients/Sources/AgentTermHost/Sessions/SizeArbiter.swift.
class SizeArbiter {
public:
    explicit SizeArbiter(TermSize fallback) : fallback_(fallback) {}

    std::optional<ClientId> Driver() const;
    /// Whose terminal answers the program's questions.
    std::optional<ClientId> Answerer() const;
    const std::vector<ClientId>& Clients() const { return order_; }
    TermSize CurrentSize() const { return effective_.value_or(fallback_); }

    // Each returns true when the size changed.

    bool TakeControl(ClientId client, TermSize size);
    /// It started watching, or its own grid changed.
    bool Update(ClientId client, TermSize size);
    /// It typed something.
    bool Activity(ClientId client);
    bool Remove(ClientId client);

private:
    bool Promote(ClientId client);
    bool Recompute();

    /// From the least to the most recently active.
    std::vector<ClientId> order_;
    std::map<ClientId, TermSize> sizes_;
    std::set<ClientId> used_;
    TermSize fallback_;
    std::optional<TermSize> effective_;
    /// The driver left: its size is kept until someone uses the session.
    bool isHolding_ = false;
};

}
