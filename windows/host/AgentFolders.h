#pragma once
#include <filesystem>

namespace agentterm {

/// Where Claude Code and Codex keep their configuration and conversations: `CLAUDE_CONFIG_DIR` and
/// `CODEX_HOME` move them. As Sources/AgentTermHost/AgentFolders.swift.
struct AgentFolders {
    std::filesystem::path claude, codex;
    static AgentFolders OfUser();
};

}
