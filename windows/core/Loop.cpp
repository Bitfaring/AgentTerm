#include "Loop.h"

#include <windows.h>

#include <future>
#include <memory>
#include <utility>

#include "Text.h"

namespace agentterm {

Loop::Loop(const char* name) : thread_([queue = queue_] { queue->Run(); }) {
    SetThreadDescription(thread_.native_handle(), ToWide(name).c_str());
}

Loop::~Loop() {
    Stop();
}

void Loop::Mailbox::Post(Work work) const {
    {
        std::lock_guard lock(queue_->mutex);
        if (queue_->isStopping) return;
        queue_->work.push_back(std::move(work));
    }
    queue_->wake.notify_one();
}

void Loop::After(std::chrono::milliseconds delay, Work work) {
    {
        std::lock_guard lock(queue_->mutex);
        if (queue_->isStopping) return;
        queue_->timers.emplace(Clock::now() + delay, std::move(work));
    }
    queue_->wake.notify_one();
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
        std::lock_guard lock(queue_->mutex);
        queue_->isStopping = true;
    }
    queue_->wake.notify_one();
    if (thread_.joinable() && !IsCurrent()) thread_.join();
}

void Loop::Queue::Run() {
    std::unique_lock lock(mutex);
    while (true) {
        const auto now = Clock::now();
        Work next;
        // Due timers and posted work take turns, so that neither keeps the other waiting.
        if (!isStopping && !timers.empty() && timers.begin()->first <= now) {
            next = std::move(timers.begin()->second);
            timers.erase(timers.begin());
            lock.unlock();
            next();
            next = nullptr;
            lock.lock();
        }
        if (!work.empty()) {
            next = std::move(work.front());
            work.pop_front();
            lock.unlock();
            next();
            next = nullptr;
            lock.lock();
            continue;
        }
        if (isStopping) break;
        if (timers.empty())
            wake.wait(lock);
        else
            wake.wait_until(lock, timers.begin()->first);
    }
    // What they hold ends with the loop, not with the last that could still post to it.
    const auto dropped = std::exchange(timers, {});
    lock.unlock();
}

}
