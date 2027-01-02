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
#include "Firewall.h"
#include "HookEvents.h"
#include "HostSignal.h"
#include "PairingLink.h"
#include "Programs.h"
#include "Protocol.h"
#include "StartAtLogin.h"
#include "StatusLine.h"
#include "Text.h"
#include "UserPrograms.h"

// What the agents run, and the user in a terminal. Apart from the host, which has no console: a
// program an agent waits for has to be one of the console's.

using namespace agentterm;

namespace {

constexpr int kNotUnderstood = 2;

std::string Input() {
    _setmode(_fileno(stdin), _O_BINARY);
    std::string all;
    char piece[4096];
    while (const size_t count = fread(piece, 1, sizeof piece, stdin)) all.append(piece, count);
    return all;
}

/// The file this session's variable names; nothing when the agent that started this works for another
/// session than its environment says.
std::optional<std::filesystem::path> SessionFile(const char* variable) {
    const auto file = Variable(variable);
    if (!file || IsStartedBySharedServer()) return std::nullopt;
    return ToPath(*file);
}

int SetUp(const std::vector<std::string>& words) {
    std::optional<std::string> agent;
    bool isRemoving = false, isStatusOnly = false;
    for (const std::string& word : words) {
        if (word == "--remove") isRemoving = true;
        else if (word == "status") isStatusOnly = true;
        else if (word == "all") agent.reset();
        else if (word == "claude" || word == "codex" || word == "copilot" || word == "agy") agent = word;
        else {
            fprintf(stderr, "setup: %s is no agent; name claude, codex, copilot or agy, all, or status, and --remove to take them out\n", word.c_str());
            return kNotUnderstood;
        }
    }
    AgentSetup setup;
    AgentSetupReport report = setup.Report();
    const auto isMeant = [&](const AgentSetupState& state) { return !agent || state.agent == *agent; };
    if (!isStatusOnly) {
        for (const AgentSetupState& state : report.agents) {
            if (!isMeant(state) || !state.isInstalled) continue;
            printf("%s %s\n", isRemoving ? "Removing from" : "Setting up", (state.name + "…").c_str());
            fflush(stdout);
            if (isRemoving) setup.Remove(state.agent, AgentSetup::Part::Own);
            else setup.Install(state.agent, AgentSetup::Part::Own);
        }
        report = setup.Report();
    }
    bool hasFailed = false;
    for (const AgentSetupState& state : report.agents) {
        if (!isMeant(state)) continue;
        if (!state.isInstalled) {
            printf("%s: not installed\n", state.name.c_str());
            continue;
        }
        const auto mark = [](std::optional<bool> value) { return !value ? "not known" : *value ? "yes" : "no"; };
        std::string line = state.name + ": hooks " + mark(state.hooks);
        if (state.statusLine) line += std::string(", status line ") + mark(state.statusLine);
        if (state.sharedServerOff) line += *state.sharedServerOff ? ", shared server off" : ", shared server on";
        printf("%s\n", line.c_str());
        if (state.problem) {
            printf("  %s\n", state.problem->c_str());
            hasFailed = true;
        }
        if (!isRemoving && state.sharedServerOff == false && !state.steps.empty()) {
            // Codex's own command for it, which this leaves to the user.
            printf("  %s\n    %s\n", state.steps.front().title.c_str(), state.steps.front().command.c_str());
        }
        if (state.note && !isRemoving && !isStatusOnly) printf("  %s\n", state.note->c_str());
    }
    return hasFailed ? 1 : 0;
}

/// Takes back what the app put outside its own folders, before its programs go: the installer's
/// uninstaller runs it. The user's sessions, devices and settings stay where they are.
int Uninstall(bool isQuiet) {
    const OwnedHandle stop(OpenEventW(EVENT_MODIFY_STATE, FALSE, StopEventName(LocalPort()).c_str()));
    if (stop) SetEvent(stop.Get());
    for (int waited = 0; IsHostRunning(LocalPort()) && waited < 100; ++waited) Sleep(100);
    int status = 0;
    AgentSetup setup;
    for (const AgentSetupState& state : setup.Report().agents)
        if (state.isInstalled) setup.Remove(state.agent, AgentSetup::Part::Own);
    for (const AgentSetupState& state : setup.Report().agents)
        if (state.isInstalled && state.hooks == true) status = 1, fprintf(stderr, "%s still has the hooks\n", state.name.c_str());
    if (const auto start = StartAtLogin::OfThisBuild()) start->Set(false);
    const auto id = Variable("AGENTTERM_STATE_DIR") ? channel::kTrialUserModelId : channel::kUserModelId;
    RegDeleteTreeW(HKEY_CURRENT_USER, (L"Software\\Classes\\AppUserModelId\\" + std::wstring(id)).c_str());
    if (!isQuiet && !Variable("AGENTTERM_STATE_DIR") && !firewall::AskToForget((ProgramDirectory() / "agenttermd.exe").wstring())) status = 1, fprintf(stderr, "the firewall's rule stays\n");
    return status;
}

int Run(const std::vector<std::string>& words) {
    if (words.size() >= 3 && words[0] == "hook") {
        // Read to its end also where it is of no use: the agent is still writing it.
        const std::string input = Input();
        if (const auto file = SessionFile(channel::kEventsVariable)) hooks::Save(input, words[1], words[2], *file, Now());
        if (const std::string reply = hooks::Reply(words[1], words[2]); !reply.empty()) puts(reply.c_str());
        // Whatever happened: an agent takes a failure for a hook's objection.
        return 0;
    }
    if (words.size() == 1 && words[0] == "statusline") {
        const std::string input = Input();
        const std::string said = status_line::Relay(input, SessionFile(channel::kUsageVariable));
        _setmode(_fileno(stdout), _O_BINARY);
        fwrite(said.data(), 1, said.size(), stdout);
        return 0;
    }
    if (!words.empty() && words[0] == "setup") return SetUp({words.begin() + 1, words.end()});
    if (!words.empty() && words[0] == "uninstall") return Uninstall(words.size() > 1 && words[1] == "--quiet");
    if (!words.empty() && words[0] == "pairing-link") return PrintPairingLink({words.begin() + 1, words.end()});
    fprintf(stderr, "agenttermd-cli setup [claude|codex|copilot|agy|all] [--remove]\n  Adds %s's hooks to the agents' own configuration, or takes them out.\nagenttermd-cli setup status\n  Says what each has.\nagenttermd-cli pairing-link [--way local|tailscale] [--host NAME] [--name LABEL]\n  Prints a link that pairs one device with this PC. It works once and for five minutes: whoever has it can pair.\n", std::string(channel::kAppName).c_str());
    return kNotUnderstood;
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
        return words.empty() || (words[0] != "setup" && words[0] != "pairing-link") ? 0 : 1;
    }
}
