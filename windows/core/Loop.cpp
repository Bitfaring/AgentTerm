#include "Loop.h"

#include <windows.h>

#include <future>
#include <memory>

#include "Text.h"

namespace agentterm {

Loop::Loop(const char* name) : thread_([this] { Run(); }) {
    SetThreadDescription(thread_.native_handle(), ToWide(name).c_str());
}

Loop::~Loop() {
    Stop();
}

void Loop::Post(Work work) {
    {
        std::lock_guard lock(mutex_);
        if (isStopping_) return;
        work_.push_back(std::move(work));
    }
    wake_.notify_one();
}

void Loop::After(std::chrono::milliseconds delay, Work work) {
    {
        std::lock_guard lock(mutex_);
        if (isStopping_) return;
        timers_.emplace(Clock::now() + delay, std::move(work));
    }
    wake_.notify_one();
}

void Loop::Every(std::chrono::milliseconds interval, Work work) {
    After(interval, [this, interval, work = std::move(work)] {
        work();
        Every(interval, work);
    });
}

void Loop::Sync(Work work) {
    if (IsCurrent()) return work();
    // The promise goes with the work: when a stopping loop drops it, the wait ends too.
    auto done = std::make_shared<std::promise<void>>();
    auto waited = done->get_future();
    Post([work = std::move(work), done = std::move(done)] {
        work();
        done->set_value();
    });
    waited.wait();
}

void Loop::Stop() {
    {
        std::lock_guard lock(mutex_);
        isStopping_ = true;
    }
    wake_.notify_one();
    if (thread_.joinable() && !IsCurrent()) thread_.join();
}

void Loop::Run() {
    std::unique_lock lock(mutex_);
    while (true) {
        const auto now = Clock::now();
        Work next;
        // Due timers and posted work take turns, so that neither keeps the other waiting.
        if (!isStopping_ && !timers_.empty() && timers_.begin()->first <= now) {
            next = std::move(timers_.begin()->second);
            timers_.erase(timers_.begin());
            lock.unlock();
            next();
            next = nullptr;
            lock.lock();
        }
        if (!work_.empty()) {
            next = std::move(work_.front());
            work_.pop_front();
            lock.unlock();
            next();
            next = nullptr;
            lock.lock();
            continue;
        }
        if (isStopping_) return;
        if (timers_.empty())
            wake_.wait(lock);
        else
            wake_.wait_until(lock, timers_.begin()->first);
    }
}

}
