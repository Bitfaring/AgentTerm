#include <windows.h>

#include <fcntl.h>
#include <io.h>

#include <cstdio>
#include <string>
#include <vector>

#include "AgentHooks.h"
#include "AgentSetup.h"
#include "Channel.h"
#include "Files.h"
#include "StatusLine.h"
#include "Text.h"

// What the agents run, and the user in a terminal. Apart from the host, which has no console: a
// program an agent waits for has to be one of the console's.

using namespace agentterm;

namespace {

std::string Input() {
    _setmode(_fileno(stdin), _O_BINARY);
    std::string all;
    char piece[4096];
    while (const size_t count = fread(piece, 1, sizeof piece, stdin)) all.append(piece, count);
    return all;
}

int SetUp(const std::vector<std::string>& words) {
    std::vector<std::string> agents;
    bool isRemoving = false;
    for (const std::string& word : words) {
        if (word == "--remove") isRemoving = true;
        else if (word == "all") agents = {"claude", "codex", "copilot", "agy"};
        else if (word == "claude" || word == "codex" || word == "copilot" || word == "agy") agents.push_back(word);
        else return -1;
    }
    if (agents.empty()) return -1;
    AgentSetup setup;
    int status = 0;
    for (const std::string& agent : agents) {
        if (isRemoving) setup.Remove(agent, AgentSetup::Part::Own);
        else setup.Install(agent, AgentSetup::Part::Own);
        const auto problem = setup.Problem(agent);
        const std::string said = agent + ": " + (problem ? *problem : isRemoving ? "AgentTerm's hooks are taken out." : "AgentTerm's hooks are added.");
        fprintf(problem ? stderr : stdout, "%s\n", said.c_str());
        if (problem) status = 1;
    }
    return status;
}

int Run(const std::vector<std::string>& words) {
    if (words.size() >= 3 && words[0] == "hook") {
        // Read to its end also where it is of no use: the agent is still writing it.
        const std::string input = Input();
        if (const auto file = Variable(channel::kEventsVariable)) hooks::Save(input, words[1], words[2], ToPath(*file));
        if (const std::string reply = hooks::Reply(words[1], words[2]); !reply.empty()) puts(reply.c_str());
        // Whatever happened: an agent takes a failure for a hook's objection.
        return 0;
    }
    if (words.size() == 1 && words[0] == "statusline") {
        const std::string input = Input();
        const auto file = Variable(channel::kUsageVariable);
        const std::string said = status_line::Relay(input, file ? std::optional(ToPath(*file)) : std::nullopt);
        _setmode(_fileno(stdout), _O_BINARY);
        fwrite(said.data(), 1, said.size(), stdout);
        return 0;
    }
    if (words.size() >= 2 && words[0] == "setup")
        if (const int status = SetUp({words.begin() + 1, words.end()}); status >= 0) return status;
    fprintf(stderr, "agenttermd-cli setup <claude|codex|copilot|agy|all> [--remove]\n  Adds %s's hooks to an agent's own configuration, or takes them out.\n", std::string(channel::kAppName).c_str());
    return 64;
}

}

int wmain(int count, wchar_t** arguments) {
    SetConsoleOutputCP(CP_UTF8);
    std::vector<std::string> words;
    for (int index = 1; index < count; ++index) words.push_back(ToUtf8(arguments[index]));
    try {
        return Run(words);
    } catch (const std::exception& error) {
        fprintf(stderr, "%s\n", error.what());
        return words.empty() || words[0] != "setup" ? 0 : 1;
    }
}
