#pragma once
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "Json.h"

namespace agentterm {

/// What may be sent to the developer: how it is used, and crashes. The list is closed, and every
/// value an event carries is one of a fixed set of words: there is no way to put a folder, a file's
/// name, a prompt or anything a terminal showed into one. As
/// clients/Sources/AgentTermTelemetry/Telemetry.swift; the relay checks each word again (relay/worker.js).
struct ReportedEvent {
    std::string name;
    std::vector<std::pair<std::string, std::string>> params;

    static ReportedEvent AppOpen() { return {"app_open", {}}; }
    /// Anything that is no agent known by its id is a shell.
    static ReportedEvent AgentStarted(const std::optional<std::string>& agent);
    /// Pair Device was opened, and whether Tailscale let it show a code: a `RemoteWayState`'s readiness.
    static ReportedEvent PairDeviceOpened(const std::string& readiness);
    static ReportedEvent VersionMismatch(bool isHostOlder) { return {"version_mismatch", {{"host", isHostOlder ? "older" : "newer"}}}; }
};

/// What the user allowed. Usage statistics are on until turned off, but nothing is sent before the
/// question was answered.
struct ReportingChoices {
    bool usage = true;
    /// Nothing until the user was asked: that is what says it was answered.
    std::optional<bool> crashes;
};

/// The one place the app reports through: it passes on only what the user allows.
class Reports {
public:
    /// Sends it, or drops it when it cannot.
    using Send = std::function<void(const std::string& json)>;

    /// The service of this build: nothing for one made from the source, and for a trial. A
    /// development build has one on this PC only, by AGENTTERM_REPORTS_SERVICE.
    static std::optional<std::string> ServiceOfThisBuild();
    /// Sends to it from a thread of its own.
    static Send To(const std::string& service);

    /// Without `send` it is not available, and nothing is sent whatever the choices are.
    explicit Reports(Send send, ReportingChoices choices = {});

    bool IsAvailable() const { return send_ != nullptr; }
    /// There is somebody to send to, and the user has not said yet.
    bool ShouldAsk() const { return IsAvailable() && !choices_.crashes; }
    const ReportingChoices& Choices() const { return choices_; }
    /// Once usage is not counted any more, nor is the number it was counted under kept.
    void SetChoices(const ReportingChoices& choices) {
        choices_ = choices;
        if (!choices.usage) client_.clear();
    }

    /// The number the app is counted by: made with the first event, and none while nothing is counted.
    /// To be kept.
    const std::string& Client() const { return client_; }
    void SetClient(const std::string& client) { client_ = client; }

    void Record(const ReportedEvent& event);
    /// Something went wrong that did not end the app: the host died.
    void HostDied();
    /// Where the app crashed the last time, by `CrashNote`, in the release it was then.
    void Crashed(const std::string& code, const std::string& where, const std::string& release);

private:
    void Post(const std::string& client, const ReportedEvent& event, const std::string& release);

    const Send send_;
    ReportingChoices choices_;
    std::string client_;
    const int64_t session_;
    uint64_t toldAt_;
};

namespace reporting_words {

// The same on every app, but for what they go through: TelemetryPreferences.Wording.
inline constexpr const char* kTitle = "What AgentTerm May Send to Its Developer";
inline constexpr const char* kIntro =
    "Two kinds of reports help make AgentTerm better. Each has a switch: leave on what you agree to, turn off what you do not, then continue. Nothing is sent before you do. Your terminals, prompts and files are never part of either.";
inline constexpr const char* kCrashTitle = "Send crash reports";
inline constexpr const char* kUsageTitle = "Share usage statistics";
inline constexpr const char* kFooter = "You can change both at any time in the app's Settings, under Privacy.";
inline constexpr const char* kCrashDetail =
    "When AgentTerm crashes, a report can be sent to its developer through AgentTerm's relay and Google Analytics: where in the app it happened, the app's version and your version of Windows. Never what your terminals show, your prompts, file names or folders.";
inline constexpr const char* kUsageDetail =
    "Counts of what is used: the app being opened and for how long, a session being started and with which agent, pairing. No text you type or see, no file or folder names. Sent through AgentTerm's relay and Google Analytics.";
inline constexpr const char* kUnavailable = "This build has no reporting service, so both are off and it sends nothing. That is the case for a build from source and for AgentTerm Dev.";

}

}
