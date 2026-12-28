#pragma once
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace agentterm {

struct HttpAnswer {
    /// 0 when it was not reached: `body` then says why.
    int status = 0;
    std::string body;
};

struct HttpRequest {
    std::string url;
    std::vector<std::pair<std::string, std::string>> headers;
    /// With one it is posted.
    std::optional<std::string> body;
};

/// Asks servers, from several threads at once, which another can end. Keeps no cookies, and goes
/// nowhere else than where it was sent.
class HttpClient {
public:
    ~HttpClient();
    /// Waits for the answer, 20 seconds at most for each step, and takes no more of it than `largest`.
    HttpAnswer Send(const HttpRequest& request, size_t largest = 64 * 1024);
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
