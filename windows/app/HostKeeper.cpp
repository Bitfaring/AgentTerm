#include "HostKeeper.h"

#include "Files.h"
#include "HostSignal.h"
#include "Log.h"
#include "WebSocket.h"

namespace agentterm {

namespace {

constexpr auto kStartPatience = std::chrono::seconds(15);

std::string KeepsDyingWords() {
    return "The part of AgentTerm that keeps the sessions stopped unexpectedly again and again, so it is not started again by itself. Its log is " + FromPath(StateDirectory() / "host.log") + ".";
}

bool IsRunning() { return IsHostRunning(LocalPort()); }

}

std::string HostKeeper::EnsureRunning() {
    if (IsRunning()) return {};
    if (keepsDying_) return KeepsDyingWords();
    const std::wstring program = (ProgramDirectory() / "agenttermd.exe").wstring();
    std::wstring command = CommandLine(program, {});
    STARTUPINFOW how{};
    how.cb = sizeof how;
    PROCESS_INFORMATION made{};
    // Out of this program's job, when it is in one that allows it: the sessions outlive the window.
    const DWORD flags = CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS;
    const std::wstring folder = ToPath(HomeDirectory()).wstring();
    if (!CreateProcessW(program.c_str(), command.data(), nullptr, nullptr, FALSE, flags | CREATE_BREAKAWAY_FROM_JOB, nullptr, folder.c_str(), &how, &made) &&
        !CreateProcessW(program.c_str(), command.data(), nullptr, nullptr, FALSE, flags, nullptr, folder.c_str(), &how, &made))
        return "The part of AgentTerm that keeps the sessions (agenttermd.exe) could not be started: " + ErrorWords(GetLastError());
    const OwnedHandle process(made.hProcess), thread(made.hThread);
    Log("started the host");
    const auto until = std::chrono::steady_clock::now() + kStartPatience;
    while (!IsRunning() && std::chrono::steady_clock::now() < until)
        if (WaitForSingleObject(process.Get(), 20) == WAIT_OBJECT_0) break;
    DWORD status = 0;
    if (WaitForSingleObject(process.Get(), 50) == WAIT_OBJECT_0 && GetExitCodeProcess(process.Get(), &status)) {
        // Another start of it was quicker.
        if (IsRunning()) return {};
        if (status == host_exit::kKeepsDying) {
            keepsDying_ = true;
            return KeepsDyingWords();
        }
        if (status == host_exit::kPortInUse) return "Another program uses port " + std::to_string(LocalPort()) + ", which AgentTerm needs. Close that program, then try again.";
        return "The part of AgentTerm that keeps the sessions stopped as it was started. Its log is " + FromPath(StateDirectory() / "host.log") + ".";
    }
    return {};
}

void HostKeeper::Stop() {
    const OwnedHandle stop(OpenEventW(EVENT_MODIFY_STATE, FALSE, StopEventName(LocalPort()).c_str()));
    if (stop) SetEvent(stop.Get());
}

}
