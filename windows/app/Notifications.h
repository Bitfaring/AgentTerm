#pragma once
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace agentterm {

/// Windows notifications of what a host tells, with the same words, choices and reply as on the
/// iPhone. Used on the window's thread, where it answers too.
class Notifications {
public:
    struct Toast {
        /// The computer whose host told it, empty for this PC: each numbers its own.
        std::string host;
        uint64_t id = 0;
        std::string title, text, place;
        /// The answers it offers, in the agent's words.
        std::vector<std::string> choices;
        /// Whether a few words can be written in it.
        bool takesReply = false;
    };
    struct Response {
        enum class Kind { Opened, Dismissed, Answered } kind;
        Toast toast;
        /// What was chosen or written.
        std::string text;
    };

    using ToWindow = std::function<void(std::function<void()>)>;
    Notifications(ToWindow toWindow, std::function<void(const Response&)> answered);
    ~Notifications();

    /// Whether Windows shows them; nothing when it does not say.
    std::optional<bool> IsAllowed() const;
    /// False when Windows shows none for this app.
    bool Post(const Toast& toast);
    /// It was dealt with, here or on another device.
    void Remove(const std::string& host, uint64_t id);
    /// Those of a computer that is no longer on screen: they could not be answered any more.
    void RemoveOf(const std::string& host);

private:
    struct Shown;
    const ToWindow toWindow_;
    const std::function<void(const Response&)> answered_;
    std::map<std::pair<std::string, uint64_t>, std::unique_ptr<Shown>> shown_;
    /// Whether there is still someone to tell. Looked at on the window's thread only.
    const std::shared_ptr<bool> isHeard_ = std::make_shared<bool>(true);
    bool isReady_ = false;
};

}
