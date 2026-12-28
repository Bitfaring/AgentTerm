#include "SizeArbiter.h"

namespace agentterm {

std::optional<ClientId> SizeArbiter::Driver() const {
    return isHolding_ ? std::nullopt : Answerer();
}

std::optional<ClientId> SizeArbiter::Answerer() const {
    return order_.empty() ? std::nullopt : std::optional(order_.back());
}

bool SizeArbiter::TakeControl(ClientId client, TermSize size) {
    sizes_[client] = size.Clamped();
    return Promote(client);
}

bool SizeArbiter::Update(ClientId client, TermSize size) {
    // Behind everyone already there: the last to be handed control.
    if (!sizes_.contains(client)) order_.insert(order_.begin(), client);
    sizes_[client] = size.Clamped();
    return isHolding_ ? false : Recompute();
}

bool SizeArbiter::Activity(ClientId client) {
    if (!sizes_.contains(client) || (!isHolding_ && Driver() == client)) return false;
    return Promote(client);
}

bool SizeArbiter::Remove(ClientId client) {
    if (Driver() == client && used_.contains(client)) isHolding_ = true;
    std::erase(order_, client);
    sizes_.erase(client);
    used_.erase(client);
    return isHolding_ ? false : Recompute();
}

bool SizeArbiter::Promote(ClientId client) {
    isHolding_ = false;
    used_.insert(client);
    std::erase(order_, client);
    order_.push_back(client);
    return Recompute();
}

bool SizeArbiter::Recompute() {
    const auto driver = Driver();
    if (!driver || sizes_[*driver] == effective_) return false;
    effective_ = sizes_[*driver];
    return true;
}

}
