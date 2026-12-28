#include "ActivityFeed.h"

#include "Files.h"

namespace agentterm {

namespace {
/// How long one stays, updated, with nothing working or waiting; and how old it may be shown.
constexpr double kKeptIdle = 15 * 60, kRefreshInterval = 15 * 60;
constexpr auto kGather = std::chrono::seconds(3);
}

void ActivityFeed::Update(bool isForced) {
    if (isPending_ || push_.ActivityDevices().empty() || (!isForced && uses_.status() == last_)) return;
    isPending_ = true;
    loop_.After(isForced ? std::chrono::milliseconds(0) : kGather, [this] { Send(); });
}

void ActivityFeed::RefreshIfOld() {
    if (last_ && last_->IsActive() && Now() - sentAt_ > kRefreshInterval) Update(true);
    EndIfIdle();
}

void ActivityFeed::EndIfIdle() {
    if (idleSince_ && !hasEnded_ && Now() - *idleSince_ >= kKeptIdle) Update(true);
}

void ActivityFeed::Send() {
    isPending_ = false;
    const AgentsStatus status = uses_.status();
    const double now = Now();
    if (status.IsActive()) {
        idleSince_.reset();
        hasEnded_ = false;
        endSent_.clear();
    } else if (!idleSince_) {
        idleSince_ = now;
    }
    const bool isEnd = !status.IsActive() && now - *idleSince_ >= kKeptIdle;
    // Ended once; nothing more until something works again.
    if (isEnd && hasEnded_) return;
    const bool isUrgent = status.IsUrgent(last_);
    hasEnded_ = isEnd;
    last_ = status;
    sentAt_ = now;
    const auto present = uses_.present();
    for (const std::string& device : push_.ActivityDevices()) {
        if (present.contains(device)) continue;
        if (isEnd) endSent_.insert(device);
        if (const auto push = push_.ActivityOf(status, isEnd, isUrgent, ComputerName(), device)) uses_.deliver(*push);
    }
}

void ActivityFeed::WentAway(const std::string& device) {
    if (!hasEnded_ || !last_ || endSent_.contains(device) || uses_.present().contains(device)) return;
    endSent_.insert(device);
    if (const auto push = push_.ActivityOf(*last_, true, false, ComputerName(), device)) uses_.deliver(*push);
}

}
