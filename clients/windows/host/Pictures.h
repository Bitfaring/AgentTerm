#pragma once
#include <filesystem>
#include <optional>
#include <string>

#include "Bytes.h"
#include "Frame.h"

namespace agentterm {

/// The pictures devices give the agents, each in a file while its session runs. Only the user can
/// read them, and the path has no space wherever Windows allows that: Codex takes a path for a
/// picture only then, and is given it as it is.
class Pictures {
public:
    /// In the folder of what this build keeps, by its short name where the full one has a space. Where
    /// Windows keeps no short names it is one folder of this user's in ProgramData.
    explicit Pictures(const std::filesystem::path& state);

    const std::filesystem::path& Folder() const { return folder_; }

    /// Where it is, or why it is not kept, in words.
    struct Kept {
        std::optional<std::string> path, problem;
    };
    Kept Keep(SessionId session, ByteView picture) const;
    /// Those of a session that ended; of every one when the host starts or stops. Nothing else in the
    /// folder is touched.
    void Remove(std::optional<SessionId> session = std::nullopt) const;

private:
    /// Empty once it is there and the user's alone, or why it is not.
    std::string MakeFolder() const;

    std::filesystem::path folder_;
};

}
