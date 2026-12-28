#pragma once
#include <mutex>
#include <set>
#include <string>

namespace agentterm {

struct HttpAnswer {
    /// 0 when it was not reached: `body` then says why.
    int status = 0;
    std::string body;
};

/// Posts JSON, from several threads at once, which another can end.
class HttpPoster {
public:
    ~HttpPoster();
    /// Waits for the answer, 20 seconds at most for each step.
    HttpAnswer PostJson(const std::string& url, const std::string& json);
    /// Ends those that wait, and lets none begin: a server that does not answer is not waited for
    /// by a host that stops.
    void Stop();

private:
    std::mutex mutex_;
    /// Windows', which keeps the connection to the server for the next.
    void* session_ = nullptr;
    std::set<void*> requests_;
    bool isStopped_ = false;
};

}
