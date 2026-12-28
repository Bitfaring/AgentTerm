#include "ScreenMirror.h"

#include <algorithm>

namespace agentterm {

void ScreenMirror::Feed(ByteView data) {
    primary_.reset();
    tracker_.Consume(data);
    emulator_.Feed(data);
}

void ScreenMirror::Resize(TermSize size) {
    if (size != emulator_.Size()) primary_.reset(), emulator_.Resize(size);
}

Bytes ScreenMirror::Snapshot(std::optional<int> wanted) const {
    const int linesAbove = std::clamp(wanted.value_or(scrollback_), 0, scrollback_);
    // An emulator that was used before starts empty too.
    Bytes out = ToBytes("\x1b[?1049l\x1b[r\x1b[H\x1b[2J\x1b[3J");
    const bool isAlternate = emulator_.IsAlternate();
    if (isAlternate) {
        if (const auto own = PrimaryScreen()) Append(out, own->Output(linesAbove, false));
        // Entering the other screen saves the cursor just placed, as the program's own entering did.
        Append(out, AsBytes("\x1b[?1049h\x1b[H"));
    }
    // Setting the margins moves the cursor, so they go before it.
    Append(out, emulator_.Output(isAlternate ? 0 : linesAbove, true));

    std::string state;
    if (emulator_.IsOn(1)) state += "\x1b[?1h";
    if (emulator_.IsOn(66)) state += "\x1b=";
    // A console of Windows asks for keys as Windows has them, once, as it starts.
    if (emulator_.IsOn(9001)) state += "\x1b[?9001h";
    // Pastes and the focus reported, the mouse, and how it is reported.
    for (const int mode : {2004, 1004, 9, 1000, 1002, 1003, 1005, 1006, 1015, 1016})
        if (emulator_.IsOn(uint16_t(mode))) state += "\x1b[?" + std::to_string(mode) + "h";
    // Pushed, as the program did: it pops them when it ends.
    if (const uint8_t keyboard = emulator_.KeyboardFlags()) state += "\x1b[>" + std::to_string(keyboard) + "u";
    if (!emulator_.IsOn(7)) state += "\x1b[?7l";
    if (!emulator_.IsOn(25)) state += "\x1b[?25l";
    if (tracker_.CursorStyle()) state += "\x1b[" + *tracker_.CursorStyle() + " q";
    for (const std::string& parameters : tracker_.Pen()) state += "\x1b[" + parameters + "m";
    Append(out, AsBytes(state));
    // The beginning of what the live output is in the middle of.
    Append(out, tracker_.Pending());
    return out;
}

const ScreenEmulator* ScreenMirror::PrimaryScreen() const {
    if (primary_) return primary_.get();
    int entered = 1049;
    // Left the way it was entered: 1049 puts the cursor back where it was.
    for (const int mode : {1049, 1047, 47}) {
        const auto found = tracker_.Modes().find(mode);
        if (found == tracker_.Modes().end() || !found->second) continue;
        entered = mode;
        break;
    }
    primary_ = emulator_.PrimaryScreen(entered);
    return primary_.get();
}

int ScreenMirror::LinesAbove() const {
    if (!emulator_.IsAlternate()) return std::min(emulator_.LinesAbove(), scrollback_);
    const auto own = PrimaryScreen();
    return own ? std::min(own->LinesAbove(), scrollback_) : 0;
}

}
