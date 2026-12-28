#pragma once
#include <filesystem>
#include <string>
#include <vector>

namespace agentterm {

/// Antigravity's own list of its conversations, a SQLite store. As
/// clients/Sources/AgentTermHost/Agents/AntigravityStore.swift, which says why it is read as one that cannot
/// change: SQLite then takes no lock and makes no file beside it, and nothing here is in
/// Antigravity's way. What Antigravity has not yet brought into the one file is not seen.
namespace antigravity_store {

struct Row {
    std::string id, title, preview;
    /// The folders it ran in, of its `file://` addresses.
    std::vector<std::string> folders;
};
/// Nothing for a store that is not there, or not of a version known here.
std::vector<Row> Read(const std::filesystem::path& file);
/// The list an Antigravity before 1.0.16 kept instead, in JSON.
std::vector<Row> ReadOldList(const std::filesystem::path& file);
/// The folders in a JSON list of addresses: `["file:///C:/a%20b"]`.
std::vector<std::string> FoldersIn(const std::string& addresses);

}

}
