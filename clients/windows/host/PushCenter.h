#pragma once
#include <filesystem>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Crypto.h"
#include "Http.h"
#include "NoticeCenter.h"
#include "Protocol.h"

namespace agentterm {

/// A notice as it travels to an iPhone through Apple: shortened, and encrypted with a key that
/// iPhone made for this PC alone. Neither the relay nor Apple can read it. As
/// clients/Sources/AgentTermProtocol/Notices/Push.swift.
namespace push_notice {

/// Shortened until it is no more than a push holds.
Json Of(const Notice& notice);
/// Names a state, the same on every device: a reply from a notification is sent only while the
/// agent still says exactly that. Swift's `JSONEncoder` makes what is hashed, and this the same.
std::string Digest(const AgentState& state);
/// The name of the notification, by which one takes another's place rather than show twice.
std::string Identifier(const std::string& mac, uint64_t notice);
/// In base64, bound to its identifier: one moved to another notification does not open.
std::string Seal(const Json& notice, const std::string& identifier, const Key32& key, const std::array<uint8_t, 12>& nonce);

}

/// What a Live Activity shows: how many agents do what, and the names of those that wait or are
/// done. Never what an agent said: it is on the lock screen. As `AgentsStatus` in
/// clients/Sources/AgentTermProtocol/Agents/AgentNotice.swift.
struct AgentsStatus {
    /// `failed` has the agents that ended their turn early and were not seen since, too.
    int working = 0, permission = 0, asking = 0, done = 0, failed = 0;
    std::vector<std::string> waiting, doneNames;
    std::optional<SessionId> firstWaiting;

    static AgentsStatus Of(const std::vector<SessionInfo>& sessions, const std::vector<PartFailure>& failures);
    bool IsActive() const { return working + permission + asking > 0; }
    /// Whether a change from `previous` needs the user, and is to be shown at once.
    bool IsUrgent(const std::optional<AgentsStatus>& previous) const;
    bool operator==(const AgentsStatus&) const = default;
};
void to_json(Json& json, const AgentsStatus& value);

/// Tells the devices that are away through Apple: each notice is encrypted and handed to the relay,
/// which holds the key to Apple's service and keeps nothing. As clients/Sources/AgentTermHost/Devices/PushCenter.swift.
/// Used on the host's loop; `post` answers there.
class PushCenter {
public:
    /// What has the same `lane` goes out in order.
    using Post = std::function<void(const std::string& lane, const std::string& url, const std::string& body, std::function<void(HttpAnswer)> done)>;

    PushCenter(std::optional<std::string> relay, std::filesystem::path file, Post post);

    /// The relay of this build. The development build has none, but one of a test's own.
    static std::optional<std::string> RelayOfThisBuild();

    /// A `PushState`, as the message has it.
    Json StateOf(const std::string& device) const;
    void Register(const Json& registration, const std::string& device, std::function<void(Json state)> done);
    void Unregister(const std::string& device);
    std::vector<std::string> Devices() const;

    struct Push {
        std::string device, body, kind;
    };
    /// Nothing for a device that did not register.
    std::optional<Push> Of(const Notice& notice, const std::string& device) const;
    /// Takes back one that reached the device through Apple.
    std::optional<Push> TakingBack(uint64_t notice, const std::string& device) const;
    /// `failed` is told why when it did not go, and whether the device is told no more until its
    /// app connects again.
    void Send(const Push& push, std::function<void(std::string reason, bool isForgotten)> failed);

    void SetActivity(const std::string& device, const std::optional<std::string>& token, const std::optional<std::string>& start);
    std::vector<std::string> ActivityDevices() const;
    /// An update of a device's Live Activity, its end, or, when it has none and agents work, its start.
    std::optional<Push> ActivityOf(const AgentsStatus& status, bool isEnd, bool isUrgent, const std::string& mac, const std::string& device);

private:
    struct Target {
        std::string token, key, mac, ticket;
        int64_t expires = 0;
        std::optional<std::string> activity, activityStart;
        /// One was started whose token the device has not given yet: a second would show too.
        bool isActivityStarted = false;
    };
    friend void to_json(Json& json, const Target& value);
    friend void from_json(const Json& json, Target& value);

    std::string Unavailable() const;
    std::optional<Push> Request(const Target& target, const std::string& device, const std::string& kind, const Json& fields) const;
    void Save() const;

    const std::optional<std::string> relay_;
    const std::filesystem::path file_;
    const Post post_;
    std::map<std::string, Target> targets_;
    /// The registration asked for and not answered yet: an answer for one taken off since keeps nothing.
    std::map<std::string, uint64_t> asked_;
    uint64_t requests_ = 0;
};

}
