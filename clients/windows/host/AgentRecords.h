#pragma once
#include <filesystem>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "AgentFolders.h"
#include "Agents.h"
#include "AntigravityStore.h"
#include "Protocol.h"

namespace agentterm {

/// Reads what a session is about, and what it has used, from the files its agent keeps of its
/// conversations. None of them is a public format: what is missing or not as expected is no
/// conversation, never a failure. Nothing is asked of the agents' services, and no sign-in is read.
/// As clients/Sources/AgentTermHost/Agents/AgentHistory.swift, AgentUsage.swift and SessionSummaries.swift; for
/// Claude Code, Codex, Copilot CLI and Antigravity.
///
/// Used from one thread: a file read before is not read again until it changes.
class AgentRecords {
public:
    struct Running {
        SessionId id = 0;
        std::string agent, cwd;
        double createdAt = 0;
        /// Known already, of a conversation that is gone on with or was found before.
        std::optional<std::string> conversation;
        /// What Claude Code's status line said.
        std::filesystem::path usageFile;
    };
    struct Found {
        std::optional<std::string> title, conversation;
        std::optional<SessionUsage> usage;
    };

    explicit AgentRecords(AgentFolders folders) : folders_(std::move(folders)) {}
    std::map<SessionId, Found> Look(const std::vector<Running>& sessions);

    struct Conversation {
        std::string agent, id, title, cwd;
        double startedAt = 0;
        std::filesystem::path file;
        /// When it was last written, of an agent that may go on with an old one by itself, unsaid.
        double touchedAt = 0;
    };
    /// Which session has which: one known keeps its own; else the first that began after the session
    /// did, the oldest session first; else the one touched last since then.
    static std::map<SessionId, Conversation> Assign(const std::vector<Running>& sessions, const std::vector<Conversation>& conversations);
    /// "claude --resume ID", "codex resume ID": one that began before its session.
    static std::optional<std::string> ResumedIn(const std::optional<std::string>& command);
    /// The folder Claude Code keeps a folder's conversations in.
    static std::string ClaudeProjectName(const std::string& folder);
    /// From the end of a conversation's file.
    static std::optional<SessionUsage> UsageIn(const std::string& agent, const std::string& text);

private:
    struct Kept {
        std::filesystem::file_time_type modified;
        uintmax_t size = 0;
        std::optional<Conversation> conversation;
        std::optional<SessionUsage> usage;
        bool isUsageRead = false;
        /// The look it was last of use in: one that was in none of late is dropped.
        uint64_t look = 0;
    };
    /// What is kept of a file, emptied when the file changed. Nothing when it is not there.
    Kept* Of(const std::filesystem::path& file);
    std::optional<Conversation> Claude(const std::filesystem::path& file, const std::string& cwd);
    std::optional<Conversation> Codex(const std::filesystem::path& file);
    std::optional<Conversation> Copilot(const std::filesystem::path& folder);
    std::vector<Conversation> Antigravity(const std::vector<Running>& sessions);
    /// What the agent's own settings name, shown until a session records the model it uses.
    std::optional<std::string> ConfiguredModel(const std::string& agent) const;

    const AgentFolders folders_;
    std::map<std::filesystem::path, Kept> kept_;
    uint64_t look_ = 0;
    /// The first prompt of each of Codex's conversations, and what they were read from.
    std::map<std::string, std::string> prompts_;
    std::filesystem::file_time_type promptsRead_;
    std::vector<antigravity_store::Row> antigravity_;
    std::filesystem::file_time_type antigravityRead_;
    std::vector<antigravity_store::Row> antigravityOld_;
    std::filesystem::file_time_type antigravityOldRead_;
};

}
