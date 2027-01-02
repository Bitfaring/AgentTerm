#pragma once
#include <chrono>
#include <filesystem>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "Bytes.h"
#include "Frame.h"

namespace agentterm::hooks {

/// How the file a session's environment names ends, for a host that takes every event: each is then a
/// file of its own beside it. One that ends otherwise is from a host before 2.0, still running after an
/// update, which reads the latest event in that very file.
inline constexpr std::wstring_view kEventsSuffix = L".events";

/// Saves what a hook was told, for the host. Two hooks can run at once: none writes over what another
/// said. `at` is when it began, by which the host has them in order.
bool Save(std::string_view input, const std::string& agent, const std::string& event, const std::filesystem::path& file, double at);

/// The folder the hooks of every session write to, as the host reads it.
class HookEvents {
public:
    explicit HookEvents(std::filesystem::path folder) : folder_(std::move(folder)) {}

    const std::filesystem::path& Folder() const { return folder_; }
    /// What the hooks of a session's agent are given to write to: the beginning of each event's name.
    std::filesystem::path FileOf(SessionId id) const;

    struct Taken {
        /// Each session's in the order its hooks began.
        std::vector<std::pair<SessionId, std::string>> events;
        /// One could not be read yet, which nothing would tell of again.
        bool isMissed = false;
    };
    /// Reads what is there, each once, and deletes it.
    Taken TakeAll();

private:
    using Clock = std::chrono::steady_clock;

    std::filesystem::path folder_;
    /// Read, and still there: another program, one that looks for viruses say, holds it.
    std::set<std::wstring> read_;
    /// Could not be read, and since when.
    std::map<std::wstring, Clock::time_point> held_;
};

}
