#pragma once
#include <optional>
#include <string>

#include "Terminal.h"

namespace agentterm {

/// How the window looks on this PC, kept from one start to the next.
struct Preferences {
    /// Empty for the first of the usual ones that is installed.
    std::string font;
    int fontSize = 15;
    CursorStyle cursor = CursorStyle::Block;
    bool cursorBlinks = true;
    int scrollback = 10'000;
    bool showsFolders = true;
    int foldersWidth = 220;
    /// Where the window was, not maximized, in the screen's pixels.
    struct Place {
        int x = 0, y = 0, width = 0, height = 0;
        bool isMaximized = false;
    };
    std::optional<Place> place;
    /// The computer shown last: a `PairedHost`'s number, or empty for this PC.
    std::string host;

    static constexpr int kSmallestFont = 8, kLargestFont = 36;

    static Preferences Load();
    void Save() const;
};

}
