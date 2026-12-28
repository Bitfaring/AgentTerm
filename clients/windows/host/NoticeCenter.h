#pragma once
#include <filesystem>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Agents.h"
#include "Protocol.h"

namespace agentterm {

/// Something the user is told of without asking: an agent that asks or is done, or a failure. As
/// clients/Sources/AgentTermProtocol/Notices/Notice.swift.
struct Notice {
    struct Handled {
        double at = 0;
        /// "answered", "opened", "dismissed" or "movedOn".
        std::string how;
    };

    /// The host's own number for it, never used again.
    uint64_t id = 0;
    double at = 0;
    /// Nothing for a failure.
    std::optional<SessionId> session;
    std::string name, folder;
    /// One of the two.
    std::optional<AgentState> state;
    std::optional<PartFailure> failure;
    std::optional<Handled> handled;

    /// Whether it is a notification too: every agent's, and a failure that stopped work.
    bool Alerts() const { return !failure || failure->part == "host" || failure->part == "session"; }
    static bool IsHow(const std::string& how);
};
void to_json(Json& json, const Notice& value);
void from_json(const Json& json, Notice& value);

/// The notices of this host, made once for every device; handled on one, handled on all. Kept in a
/// file for 30 days, with which device was told which, so that a device that comes back, or a host
/// that starts again, tells nothing twice. As clients/Sources/AgentTermHost/Devices/NoticeCenter.swift.
class NoticeCenter {
public:
    explicit NoticeCenter(std::filesystem::path file);

    struct Update {
        std::vector<Notice> made, handled;
    };
    /// What the sessions say now: the notices it makes, and those whose agent moved on.
    Update Look(const std::vector<SessionInfo>& sessions, double now);
    Notice Report(const PartFailure& failure, double now);

    /// Nothing when it was handled already.
    std::optional<Notice> Handle(uint64_t id, const std::string& how, double now);
    std::vector<Notice> Handle(SessionId session, const AgentState& state, const std::string& how, double now);
    std::vector<Notice> HandleFailure(const std::string& failure, double now);

    /// Still to be shown as a notification.
    std::optional<Notice> Pending(uint64_t id) const;
    /// It is a notification now, on every device it reaches.
    void BecameDue(uint64_t id);
    std::vector<Notice> Untold(const std::string& device) const;
    void Told(uint64_t id, const std::string& device, bool isThroughApple);
    /// The devices it reached through Apple, to be taken back there.
    std::vector<std::string> PushedTo(uint64_t id) const;
    void Forget(const std::string& device);

    /// While there is one, what changes is written once, as it goes.
    class Saving {
    public:
        explicit Saving(NoticeCenter& center) : center_(center) { ++center_.savings_; }
        ~Saving() {
            if (--center_.savings_ == 0 && center_.isUnsaved_) center_.Save();
        }
        Saving(const Saving&) = delete;
        Saving& operator=(const Saving&) = delete;

    private:
        NoticeCenter& center_;
    };

    static constexpr double kKept = 30.0 * 24 * 3600;

private:
    std::optional<Notice> HandleAt(size_t index, const std::string& how, double now);
    void Prune(double now);
    void Save();

    const std::filesystem::path file_;
    std::vector<Notice> log_;
    uint64_t next_ = 1;
    /// What each session's agent was told in.
    std::map<SessionId, AgentState> states_;
    std::map<std::string, std::set<uint64_t>> told_, pushed_;
    std::set<uint64_t> due_;
    int savings_ = 0;
    bool isUnsaved_ = false;
};

}
