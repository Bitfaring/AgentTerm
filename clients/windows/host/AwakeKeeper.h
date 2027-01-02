#pragma once
#include <windows.h>

#include <functional>

#include "Loop.h"
#include "Protocol.h"

namespace agentterm {

/// Keeps the PC awake while sessions run, when the user has it so: whether, how, and for how long.
/// Used on the host's loop. As clients/Sources/AgentTermHost/Mac/AwakeKeeper.swift.
class AwakeKeeper {
public:
    struct Events {
        /// The sessions there are.
        std::function<std::vector<SessionInfo>()> sessions;
        /// To be saved, and told to every client.
        std::function<void()> changed;
        std::function<void(const PartFailure&)> refused;
        std::function<void(const std::string&)> heldAgain;
    };

    AwakeKeeper(Loop& loop, Events events) : loop_(loop), events_(std::move(events)) {}
    ~AwakeKeeper() { LetGo(); }

    /// Whether anything runs the PC is kept awake for: any session, or only an agent at work, one that
    /// compacts after its turn too.
    static bool IsNeeded(const std::vector<SessionInfo>& sessions, const KeepAwakeOptions& options);

    bool IsOn() const { return isOn_; }
    const KeepAwakeOptions& Options() const { return options_; }
    void Restore(bool isOn, const KeepAwakeOptions& options);
    /// Both are false when it is so already.
    bool Set(bool isOn);
    bool Set(KeepAwakeOptions options);
    /// The hold follows the setting and whether anything runs.
    void Update();
    void LookAgainWhenDue();
    void LetGo();

private:
    void Apply();
    bool Hold(bool isWanted, bool withDisplay);

    Loop& loop_;
    Events events_;
    bool isOn_ = false;
    KeepAwakeOptions options_;
    HANDLE request_ = nullptr;
    bool holdsSystem_ = false;
    bool holdsDisplay_ = false;
    std::optional<std::string> refusal_;
};

}
