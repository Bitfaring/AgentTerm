#pragma once
#include <mutex>
#include <string>

namespace agentterm {

struct HttpAnswer {
    /// 0 when it was not reached: `body` then says why.
    int status = 0;
    std::string body;
};

/// Posts JSON from one thread, which another can end.
class HttpPoster {
public:
    /// Waits for the answer, 20 seconds at most for each step.
    HttpAnswer PostJson(const std::string& url, const std::string& json);
    /// Ends the one that waits, and lets none begin: a server that does not answer is not waited for
    /// by a host that stops.
    void Stop();

private:
    std::mutex mutex_;
    void* request_ = nullptr;
    bool isStopped_ = false;
};

}
