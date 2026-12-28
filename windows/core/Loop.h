#pragma once
#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <thread>

namespace agentterm {

/// A thread that does one thing after the other: what is posted to it, and what is due.
/// The state of the host, or of a connection, belongs to one, and needs no lock.
class Loop {
public:
    using Clock = std::chrono::steady_clock;
    using Work = std::function<void()>;

    explicit Loop(const char* name);
    ~Loop();
    Loop(const Loop&) = delete;
    Loop& operator=(const Loop&) = delete;

    void Post(Work work);
    void After(std::chrono::milliseconds delay, Work work);
    /// Until the loop stops.
    void Every(std::chrono::milliseconds interval, Work work);
    /// Waits for `work`, or does it at once on the loop's own thread.
    void Sync(Work work);
    /// Ends the thread once it is done with what was posted before. What is due later is dropped.
    void Stop();
    bool IsCurrent() const { return std::this_thread::get_id() == thread_.get_id(); }

private:
    void Run();

    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Work> work_;
    std::multimap<Clock::time_point, Work> timers_;
    bool isStopping_ = false;
    std::thread thread_;
};

}
