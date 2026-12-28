#pragma once
#include <memory>
#include <optional>

#include "OutputTracker.h"
#include "ScreenEmulator.h"

namespace agentterm {

/// A session's screen, kept by an emulator nobody looks at. A client that attaches is sent it,
/// written out again as terminal output, rather than the raw output of before, which would read
/// badly at another width. As clients/Sources/AgentTermHost/Sessions/ScreenMirror.swift.
class ScreenMirror {
public:
    /// `scrollback`: how many lines above the screen are kept.
    ScreenMirror(TermSize size, int scrollback) : emulator_(size, scrollback), scrollback_(scrollback) {}

    void Feed(ByteView data);
    void Resize(TermSize size);
    void Compress() { primary_.reset(), emulator_.Compress(); }
    std::string Text() const { return emulator_.Text(); }
    std::string Title() const { return emulator_.Title(); }
    /// Whether the program asked the terminal to mark what is pasted.
    bool TakesPaste() const { return emulator_.IsOn(2004); }

    /// Terminal output that, fed to an empty emulator of the session's size, leaves it as this one
    /// is; the live output can follow it. It holds no question to the terminal. `linesAbove`: at
    /// most so many of the lines above the screen, or all of them.
    Bytes Snapshot(std::optional<int> linesAbove = std::nullopt) const;
    /// The lines above the screen a person scrolls back through.
    int LinesAbove() const;

private:
    /// What is behind a program that has the whole screen. Made once, until more is fed.
    const ScreenEmulator* PrimaryScreen() const;
    mutable std::unique_ptr<ScreenEmulator> primary_;

    ScreenEmulator emulator_;
    int scrollback_;
    OutputTracker tracker_;
};

}
