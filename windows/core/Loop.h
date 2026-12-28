#pragma once
#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <thread>

namespace agentterm {

/// A thread that does one thing after the other: what is posted to it, and what is due.
/// The state of the host, or of a connection, belongs to one, and needs no lock.
class Loop {
    struct Queue;

public:
    using Clock = std::chrono::steady_clock;
    using Work = std::function<void()>;

    /// Posts to a loop that may be gone by then, and then does nothing: for what a thread that is
    /// not waited for has to tell.
    class Mailbox {
    public:
        void Post(Work work) const;

    private:
        friend class Loop;
        explicit Mailbox(std::shared_ptr<Queue> queue) : queue_(std::move(queue)) {}
        std::shared_ptr<Queue> queue_;
    };

    explicit Loop(const char* name);
    ~Loop();
    Loop(const Loop&) = delete;
    Loop& operator=(const Loop&) = delete;

    void Post(Work work) { Box().Post(std::move(work)); }
    Mailbox Box() const { return Mailbox(queue_); }
    void After(std::chrono::milliseconds delay, Work work);
    /// Until the loop stops.
    void Every(std::chrono::milliseconds interval, Work work);
    /// Waits for `work`, or does it at once on the loop's own thread.
    void Sync(Work work);
    /// Ends the thread once it is done with what was posted before. What is due later is dropped.
    void Stop();
    bool IsCurrent() const { return std::this_thread::get_id() == thread_.get_id(); }

private:
    struct Queue {
        std::mutex mutex;
        std::condition_variable wake;
        std::deque<Work> work;
        std::multimap<Clock::time_point, Work> timers;
        bool isStopping = false;
        void Run();
    };

    const std::shared_ptr<Queue> queue_ = std::make_shared<Queue>();
    std::thread thread_;
};

}
