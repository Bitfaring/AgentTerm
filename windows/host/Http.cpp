#include "Http.h"

#include <windows.h>

#include <winhttp.h>

#include <memory>
#include <utility>

#include "Channel.h"
#include "Text.h"

namespace agentterm {

namespace {

struct CloseHandleOfHttp {
    void operator()(void* handle) const { WinHttpCloseHandle(handle); }
};
using Handle = std::unique_ptr<void, CloseHandleOfHttp>;

HttpAnswer NotReached() {
    const DWORD error = GetLastError();
    switch (error) {
    case ERROR_WINHTTP_NAME_NOT_RESOLVED: return {0, "its name was not found: this PC may be offline"};
    case ERROR_WINHTTP_CANNOT_CONNECT:
    case ERROR_WINHTTP_CONNECTION_ERROR: return {0, "it could not be connected to"};
    case ERROR_WINHTTP_TIMEOUT: return {0, "it did not answer in time"};
    case ERROR_WINHTTP_SECURE_FAILURE: return {0, "its certificate was refused"};
    default: return {0, "it could not be reached (error " + std::to_string(error) + ")"};
    }
}

}

void HttpPoster::Stop() {
    std::lock_guard lock(mutex_);
    isStopped_ = true;
    // Closed from here, what waits on it returns with an error.
    for (void* request : std::exchange(requests_, {})) WinHttpCloseHandle(request);
}

HttpPoster::~HttpPoster() {
    Stop();
    if (session_) WinHttpCloseHandle(session_);
}

HttpAnswer HttpPoster::PostJson(const std::string& url, const std::string& json) {
    constexpr int kTimeout = 20'000;
    constexpr size_t kLargest = 64 * 1024;
    const std::wstring address = ToWide(url);
    URL_COMPONENTS parts{};
    parts.dwStructSize = sizeof parts;
    parts.dwHostNameLength = parts.dwUrlPathLength = DWORD(-1);
    if (!WinHttpCrackUrl(address.c_str(), 0, 0, &parts)) return {0, "its address is not one"};
    const std::wstring host(parts.lpszHostName, parts.dwHostNameLength), path(parts.lpszUrlPath, parts.dwUrlPathLength);
    {
        std::lock_guard lock(mutex_);
        if (!session_) {
            session_ = WinHttpOpen(L"AgentTerm", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
            if (!session_) return NotReached();
            WinHttpSetTimeouts(session_, kTimeout, kTimeout, kTimeout, kTimeout);
        }
    }
    const Handle connection(WinHttpConnect(session_, host.c_str(), parts.nPort, 0));
    if (!connection) return NotReached();
    Handle opened(WinHttpOpenRequest(connection.get(), L"POST", path.c_str(), nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, parts.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0));
    if (!opened) return NotReached();
    void* const request = opened.get();
    {
        std::lock_guard lock(mutex_);
        if (isStopped_) return {0, "AgentTerm stopped"};
        requests_.insert(opened.release());
    }
    struct Closing {
        HttpPoster& poster;
        void* const request;
        ~Closing() {
            std::lock_guard lock(poster.mutex_);
            if (poster.requests_.erase(request) > 0) WinHttpCloseHandle(request);
        }
    } closing{*this, request};
    // What is sent goes to that address and to no other it may name.
    DWORD never = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    WinHttpSetOption(request, WINHTTP_OPTION_REDIRECT_POLICY, &never, sizeof never);
    if (!WinHttpSendRequest(request, L"content-type: application/json\r\n", DWORD(-1), const_cast<char*>(json.data()), DWORD(json.size()), DWORD(json.size()), 0) || !WinHttpReceiveResponse(request, nullptr)) return NotReached();
    DWORD status = 0, size = sizeof status;
    WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX);
    HttpAnswer answer{int(status), {}};
    char piece[4096];
    DWORD count = 0;
    while (answer.body.size() < kLargest && WinHttpReadData(request, piece, sizeof piece, &count) && count > 0) answer.body.append(piece, count);
    return answer;
}

}
