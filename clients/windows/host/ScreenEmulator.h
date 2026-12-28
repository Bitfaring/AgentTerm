#pragma once
#include <ghostty/vt.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "Bytes.h"
#include "Protocol.h"

namespace agentterm {

/// The terminal emulator behind `ScreenMirror`: libghostty-vt without a window. Used from one
/// thread at a time. As clients/Sources/AgentTermHost/Sessions/ScreenEmulator.swift.
class ScreenEmulator {
public:
    ScreenEmulator(TermSize size, int scrollback);
    ~ScreenEmulator();
    ScreenEmulator(const ScreenEmulator&) = delete;
    ScreenEmulator& operator=(const ScreenEmulator&) = delete;

    void Feed(ByteView data);
    void Resize(TermSize size);
    TermSize Size() const { return size_; }

    /// Whether a full screen program's screen is in front of the session's own.
    bool IsAlternate() const;
    int LinesAbove() const;
    uint8_t KeyboardFlags() const;
    /// Whether a private mode is on, by its number.
    bool IsOn(uint16_t mode) const;
    /// The title the program gave its window.
    std::string Title() const;
    /// Packs the lines above the screen, which take a fraction of the memory then.
    void Compress();

    /// The session's own screen while a full screen program's is in front of it, as it will be once
    /// the program leaves. Null when it cannot be copied.
    std::unique_ptr<ScreenEmulator> PrimaryScreen(int leavingBy) const;

    /// The screen in front as terminal output, with at most this many lines above it.
    Bytes Output(int linesAbove, bool withMargins) const;
    /// The rows of the screen in front as plain text.
    std::string Text() const;

private:
    ScreenEmulator(GhosttyTerminal copy, const ScreenEmulator& original);
    void LimitLines(int cols);
    std::vector<int> BrokenWraps(int first, int last) const;
    std::optional<GhosttyGridRef> CellAt(int column, int row) const;
    std::optional<GhosttySelection> Rows(int first, int last) const;

    template <typename Value>
    Value Get(GhosttyTerminalData data, Value value) const {
        Value read = value;
        return ghostty_terminal_get(terminal_, data, &read) == GHOSTTY_SUCCESS ? read : value;
    }

    GhosttyTerminal terminal_ = nullptr;
    TermSize size_;
    int scrollback_;
    int narrowest_ = INT_MAX;
};

}
