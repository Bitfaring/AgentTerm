#include "AgentFolders.h"

#include "Files.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

AgentFolders AgentFolders::OfUser() {
    const std::filesystem::path home = ToPath(HomeDirectory());
    AgentFolders folders{home / ".claude", home / ".codex", home / ".copilot", home / ".gemini"};
    if (Variable("AGENTTERM_HOME")) {
        // A test's: what the user's own variables name is not for it, only what it was itself given.
        if (const auto given = Variable("CLAUDE_CONFIG_DIR")) folders.claude = ToPath(*given);
        if (const auto given = Variable("CODEX_HOME")) folders.codex = ToPath(*given);
        if (const auto given = Variable("COPILOT_HOME")) folders.copilot = ToPath(*given);
        return folders;
    }
    const Environment environment = UserEnvironment();
    if (const auto given = environment.find(L"CLAUDE_CONFIG_DIR"); given != environment.end() && !given->second.empty()) folders.claude = given->second;
    if (const auto given = environment.find(L"CODEX_HOME"); given != environment.end() && !given->second.empty()) folders.codex = given->second;
    if (const auto given = environment.find(L"COPILOT_HOME"); given != environment.end() && !given->second.empty()) folders.copilot = given->second;
    return folders;
}

}
