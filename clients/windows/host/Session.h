#pragma once
#include <atomic>
#include <memory>
#include <optional>
#include <string>

#include "AgentHooks.h"
#include "AgentWork.h"
#include "ClaudeTurn.h"
#include "Crypto.h"
#include "Loop.h"
#include "Protocol.h"
#include "Pty.h"
#include "QuestionForm.h"
#include "RecentOutput.h"
#include "ScreenMirror.h"
#include "SizeArbiter.h"

namespace agentterm {

/// A terminal session the host runs. Used on the host's loop, but where it says otherwise.
struct Session {
    Session(SessionInfo info, int screenLines, size_t recentOutput);
    ~Session();

    /// Output came. Called on the terminal's own thread, which waits past a bound: the emulator is
    /// slower than a program that prints without end, and the program is to wait for it.
    void Arrived(size_t count);
    /// Hands the output to the mirror, which then has all up to `written`.
    void Mirror(Bytes output);
    /// Does `work` with the mirror on its thread, and packs its lines a while later.
    void WithMirror(std::function<void(ScreenMirror&)> work);

    SessionInfo info;
    SizeArbiter arbiter;
    /// The last of the raw output, for a client that was here before.
    RecentOutput recent;
    /// Where the end of `recent` is in all the session ever wrote. It starts at a number of its own:
    /// session numbers start over when the host does, and a client that comes back with a place in a
    /// session of before must not be taken to have a place in this one.
    int64_t written;
    /// Its program was asked to end: how it ends is not reported.
    bool isEndAsked = false;
    /// It was started as a shell, not with a command of its own.
    bool isShell = true;
    /// Whether its program wrote any text yet, by which its prompt is there or about to be.
    bool hasText = false;
    /// To be run first, with Return, and then to be typed, without.
    std::optional<std::string> startup, typed;

    /// What its agent is at while it works.
    hooks::AgentWork agentWork;
    /// A change of that alone is told in a moment, with what follows it.
    bool isTellingWork = false;
    /// What Claude Code has under way in it, in the background too.
    hooks::ClaudeTurn claudeTurn;
    /// The questions its agent asked together, while it asks them.
    std::optional<AskedQuestions> asked;
    /// A look at which of them its terminal shows is on its way.
    bool isLookingAtQuestions = false;
    /// The question an answer was typed to last, and until when another answer to it is refused.
    struct Taken {
        AgentState state;
        double until = 0;
    };
    std::optional<Taken> taken;
    /// When a first message was sent to its agent, by which its hooks are to be heard.
    hooks::FirstPrompt firstPrompt;
    std::optional<double> firstPromptAt;
    bool isUsageFailureSaid = false;
    bool isNamedByRecord = false;

    std::unique_ptr<Pty> pty;

    /// Called on the mirror's thread when the program gave its window another title.
    std::function<void(std::string)> titled;

private:
    void PackLater();

    ScreenMirror mirror_;
    std::string title_;
    bool isPackingAsked_ = false;
    std::atomic<size_t> backlog_ = 0;
    Loop mirrorLoop_;
};

}
