#pragma once
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "Bytes.h"

namespace agentterm {

/// Follows a session's output byte by byte for what the emulator does not say: where the output
/// stands in the middle of a sequence or a character, the modes, the pen and the cursor's shape.
/// As clients/Sources/AgentTermHost/Sessions/OutputTracker.swift.
class OutputTracker {
public:
    void Consume(ByteView data);

    /// The bytes of what has begun and not ended.
    const Bytes& Pending() const { return pending_; }
    /// The private modes the program set or reset, by number.
    const std::map<int, bool>& Modes() const { return modes_; }
    /// The parameters of each "select graphic rendition" since the last that reset them.
    const std::vector<std::string>& Pen() const { return pen_; }
    const std::optional<std::string>& CursorStyle() const { return cursorStyle_; }

private:
    enum class State { Ground, Escape, Control, String, StringEscape, Character };

    void Step(uint8_t byte);
    void Ground(uint8_t byte);
    bool Begins(uint8_t byte, State was) const;
    void FinishControl(uint8_t final);

    State state_ = State::Ground;
    bool endsWithBell_ = false;
    int left_ = 0;
    std::string parameters_;
    bool hasOverflowed_ = false;
    Bytes pending_;
    bool isPendingDropped_ = false;
    std::map<int, bool> modes_;
    std::vector<std::string> pen_;
    std::optional<std::string> cursorStyle_;
};

}
