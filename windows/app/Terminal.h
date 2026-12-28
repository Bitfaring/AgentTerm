#pragma once
#include <ghostty/vt.h>

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "Bytes.h"
#include "Protocol.h"
#include "Theme.h"

namespace agentterm {

/// One place of the screen, with its colors as they are to be drawn but for `kInverse` and `kFaint`.
struct Cell {
    enum Flags : uint32_t {
        kBold = GHOSTTY_STYLE_FLAG_BOLD,
        kItalic = GHOSTTY_STYLE_FLAG_ITALIC,
        kFaint = GHOSTTY_STYLE_FLAG_FAINT,
        kInverse = GHOSTTY_STYLE_FLAG_INVERSE,
        kInvisible = GHOSTTY_STYLE_FLAG_INVISIBLE,
        kStrikethrough = GHOSTTY_STYLE_FLAG_STRIKETHROUGH,
        kUnderline = GHOSTTY_STYLE_UNDERLINE_MASK,
        kWide = 1 << 16,
        kSelected = 1 << 17,
        kFound = 1 << 18,
        kHasForeground = 1 << 19,
        kHasBackground = 1 << 20,
        /// Its text is in `Screen::clusters`: more than one character.
        kCluster = 1 << 21,
    };
    char32_t character = 0;
    Color foreground, background;
    uint32_t flags = 0;
    int UnderlineKind() const { return int((flags & kUnderline) >> GHOSTTY_STYLE_UNDERLINE_SHIFT); }
};

struct Cursor {
    int x = 0, y = 0;
    GhosttyCursorStyle style = GHOSTTY_CURSOR_STYLE_BLOCK;
    bool isBlinking = false;
    bool operator==(const Cursor&) const = default;
};

/// What of a terminal is in view, to be drawn.
struct Screen {
    int cols = 0, rows = 0;
    std::vector<Cell> cells;
    /// By the place of their cell, in order.
    std::vector<std::pair<uint32_t, std::u32string>> clusters;
    std::optional<Cursor> cursor;
    /// Lines there are, above the view, and in it.
    uint64_t total = 0, above = 0, inView = 0;
};

/// A place in the terminal, in pixels from its first cell.
struct TerminalPoint {
    double x = 0, y = 0;
    double cellWidth = 1, cellHeight = 1;
};

/// A key as Windows says it.
struct KeyPress {
    GhosttyKey key = GHOSTTY_KEY_UNIDENTIFIED;
    GhosttyMods mods = 0;
    /// The character the key would type without any modifier.
    char32_t plain = 0;
    uint16_t virtualKey = 0, scanCode = 0;
    bool isExtended = false, isRepeat = false;
};

enum class CursorStyle { Block, Underline, Bar };

/// The terminal a person sees: libghostty-vt, with its screen read out for drawing, and the keys,
/// mouse, selection, links and search of it.
class Terminal {
public:
    Terminal(TermSize size, int scrollback);
    ~Terminal();
    Terminal(const Terminal&) = delete;
    Terminal& operator=(const Terminal&) = delete;

    void Feed(ByteView data);
    /// What it answers to the programs' questions, since last asked.
    Bytes TakeReplies() { return std::exchange(replies_, {}); }
    /// What a program put in the clipboard, since last asked.
    std::optional<std::string> TakeCopied() { return std::exchange(copied_, std::nullopt); }
    /// As new: what is then fed is a screen sent whole.
    void Reset();
    void Resize(TermSize size, int cellWidth, int cellHeight);
    TermSize Size() const { return size_; }
    void SetLooks(CursorStyle style, bool blinks);

    /// Reads the screen; false when nothing of it changed.
    bool Update();
    const Screen& View() const { return screen_; }

    bool IsAlternate() const;
    bool IsOn(uint16_t mode) const;
    void Scroll(int lines);
    void ScrollToRow(uint64_t row);
    void ScrollToBottom();
    bool IsAtBottom() const;

    Bytes Encode(const KeyPress& press);
    Bytes EncodePaste(std::string_view text) const;
    /// Empty when the program does not ask to be told.
    Bytes EncodeFocus(bool isFocused) const;

    enum class MouseAction { Press = GHOSTTY_MOUSE_ACTION_PRESS, Release = GHOSTTY_MOUSE_ACTION_RELEASE, Move = GHOSTTY_MOUSE_ACTION_MOTION };
    bool WantsMouse() const;
    Bytes EncodeMouse(MouseAction action, GhosttyMouseButton button, const TerminalPoint& at, GhosttyMods mods);

    void SelectFrom(const TerminalPoint& at, uint64_t nanoseconds);
    void SelectTo(const TerminalPoint& at, bool isBlock);
    /// While the pointer is held above or below the screen: scrolls on. False when it is not there.
    bool SelectOnward(const TerminalPoint& at, bool isBlock);
    void EndSelect(const TerminalPoint& at);
    void SelectAll();
    void SelectNothing();
    std::optional<std::string> SelectedText() const;

    /// The web address at a place, of a link or in the text.
    std::optional<std::string> LinkAt(const TerminalPoint& at) const;

    /// Looks for a text; empty ends the search.
    void Find(std::string_view text);
    void FindNext(bool isUpward);
    struct Found {
        size_t count = 0;
        /// From 1; 0 when none is chosen.
        size_t chosen = 0;
    };
    Found WhatIsFound();

private:
    template <typename Value>
    Value Get(GhosttyTerminalData data, Value value) const {
        Value read = value;
        return ghostty_terminal_get(terminal_, data, &read) == GHOSTTY_SUCCESS ? read : value;
    }
    void ReadRow(int row);
    Cell ReadCell(uint32_t index);
    void MarkFound();
    std::optional<GhosttyGridRef> CellAt(const TerminalPoint& at) const;
    std::optional<GhosttySelection> Gesture(GhosttySelectionGestureEvent event);
    void Choose(const std::optional<GhosttySelection>& selection);
    std::string TextOf(const GhosttySelection& selection) const;

    GhosttyTerminal terminal_ = nullptr;
    GhosttyRenderState state_ = nullptr;
    GhosttyRenderStateRowIterator rows_ = nullptr;
    GhosttyRenderStateRowCells cells_ = nullptr;
    GhosttyKeyEncoder keys_ = nullptr;
    GhosttyMouseEncoder mouse_ = nullptr;
    GhosttySelectionGesture gesture_ = nullptr;
    GhosttySearch search_ = nullptr;
    TermSize size_;
    Screen screen_;
    bool isChanged_ = true;
    Bytes replies_;
    std::optional<std::string> copied_;
};

/// The web address in a word with what stands around it, as "(https://a.b/c)." has.
std::optional<std::string> AddressIn(std::string_view word);

}
