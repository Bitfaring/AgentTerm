#pragma once
#include <filesystem>

namespace agentterm {

/// Where Claude Code, Codex and Copilot CLI keep their configuration and conversations:
/// `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `COPILOT_HOME` move them. As clients/Sources/AgentTermHost/Agents/AgentFolders.swift.
struct AgentFolders {
    std::filesystem::path claude, codex, copilot;
    /// Antigravity's, which nothing moves.
    std::filesystem::path gemini;
    static AgentFolders OfUser();
};

}
