#include "Terminal.h"

#include <windows.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <iterator>
#include <stdexcept>

#include "SentText.h"
#include "Text.h"

namespace agentterm {

namespace {

/// The most a program may put in the clipboard at once.
constexpr size_t kLargestCopy = 8 * 1024 * 1024;
/// The bytes of a page of the library's memory, and of a cell. A row takes one cell's more.
constexpr int kPage = 512 * 1024, kCell = 8;
constexpr uint16_t kSynchronizedOutput = 2026;
constexpr uint32_t kAroundLinks[] = {0, ' ', '\t', 0xA0, '"', '`', '<', '>', '|', 0x2502, 0x2503, 0x2551, 0x201C, 0x201D};

template <typename Value>
void Set(GhosttyTerminal terminal, GhosttyTerminalOption option, const Value& value) {
    ghostty_terminal_set(terminal, option, &value);
}

uint16_t Cells(int count) { return uint16_t(std::clamp(count, 1, 65535)); }
GhosttyColorRgb Native(Color color) { return {color.red, color.green, color.blue}; }
Color Of(GhosttyColorRgb color) { return {color.r, color.g, color.b, 255}; }

class GestureEvent {
public:
    explicit GestureEvent(GhosttySelectionGestureEventType type) {
        if (ghostty_selection_gesture_event_new(nullptr, &event_, type) != GHOSTTY_SUCCESS) event_ = nullptr;
    }
    ~GestureEvent() { ghostty_selection_gesture_event_free(event_); }
    GestureEvent(const GestureEvent&) = delete;
    GestureEvent& operator=(const GestureEvent&) = delete;
    template <typename Value>
    void Set(GhosttySelectionGestureEventOption option, const Value& value) {
        ghostty_selection_gesture_event_set(event_, option, &value);
    }
    GhosttySelectionGestureEvent Get() const { return event_; }

private:
    GhosttySelectionGestureEvent event_ = nullptr;
};

GhosttySurfacePosition Position(const TerminalPoint& at) { return {at.x, at.y}; }

bool IsWeb(std::string_view link) {
    const size_t start = link.starts_with("https://") ? 8 : link.starts_with("http://") ? 7 : std::string_view::npos;
    if (start == std::string_view::npos || link.size() <= start || link[start] == '/') return false;
    return std::none_of(link.begin(), link.end(), [](char character) { return uint8_t(character) <= ' ' || character == 0x7F; });
}

}

std::optional<std::string> AddressIn(std::string_view word) {
    const size_t start = std::min(word.find("https://"), word.find("http://"));
    if (start == std::string_view::npos) return std::nullopt;
    std::string_view link = word.substr(start);
    const auto isUnopened = [&](char open, char close) { return link.back() == close && std::count(link.begin(), link.end(), close) > std::count(link.begin(), link.end(), open); };
    while (!link.empty()) {
        size_t extra = 0;
        if (std::string_view(".,;:!?'*").find(link.back()) != std::string_view::npos || isUnopened('(', ')') || isUnopened('[', ']') || isUnopened('{', '}')) extra = 1;
        for (const std::string_view sign : {std::string_view("\u2019"), std::string_view("\u2026")})
            if (link.ends_with(sign)) extra = sign.size();
        if (extra == 0) break;
        link.remove_suffix(extra);
    }
    if (!IsWeb(link)) return std::nullopt;
    return std::string(link);
}

Terminal::Terminal(TermSize size, int scrollback) : size_(size), scrollback_(scrollback) {
    if (ghostty_terminal_new(nullptr, &terminal_, Cells(size.cols), Cells(size.rows)) != GHOSTTY_SUCCESS || ghostty_render_state_new(nullptr, &state_) != GHOSTTY_SUCCESS ||
        ghostty_render_state_row_iterator_new(nullptr, &rows_) != GHOSTTY_SUCCESS || ghostty_render_state_row_cells_new(nullptr, &cells_) != GHOSTTY_SUCCESS ||
        ghostty_key_encoder_new(nullptr, &keys_) != GHOSTTY_SUCCESS || ghostty_mouse_encoder_new(nullptr, &mouse_) != GHOSTTY_SUCCESS || ghostty_selection_gesture_new(nullptr, &gesture_) != GHOSTTY_SUCCESS)
        throw std::runtime_error("libghostty-vt made no terminal");
    LimitLines(size.cols);
    // Lines are what is counted, not the bytes they take.
    Set(terminal_, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, size_t(PTRDIFF_MAX));
    // An emoji of several characters takes the columns of one, as in the host's copy.
    Set(terminal_, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, GhosttyTerminalModeConfig{GHOSTTY_MODE_GRAPHEME_CLUSTER, true});
    Set(terminal_, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, uint64_t(0));
    Set(terminal_, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, Native(theme::kTerminalText));
    Set(terminal_, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, Native(theme::kTerminal));
    std::array<GhosttyColorRgb, 256> palette{};
    ghostty_color_palette_default(palette.data());
    for (size_t index = 0; index < std::size(theme::kPalette); ++index) palette[index] = Native(Color::Rgb(theme::kPalette[index]));
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, palette.data());
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_USERDATA, this);
    colors_.size = sizeof colors_;
    const GhosttyRenderStateOverscan above{.above = 1, .below = 0};
    ghostty_render_state_set(state_, GHOSTTY_RENDER_STATE_OPT_OVERSCAN, &above);
    const GhosttyTerminalRenderHoldFn hold = [](GhosttyTerminal, void* self, bool isHeld) { static_cast<Terminal*>(self)->Hold(isHeld); };
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, reinterpret_cast<const void*>(hold));
    const GhosttyTerminalWritePtyFn answer = [](GhosttyTerminal, void* self, const uint8_t* data, size_t count) { Append(static_cast<Terminal*>(self)->replies_, {data, count}); };
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_WRITE_PTY, reinterpret_cast<const void*>(answer));
    const GhosttyTerminalClipboardWriteFn copy = [](GhosttyTerminal, void* self, const GhosttyClipboardWrite* write) {
        GhosttyClipboardWriteReply reply{};
        reply.size = sizeof reply;
        reply.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED;
        for (size_t index = 0; index < write->contents_len; ++index) {
            const GhosttyClipboardContent& content = write->contents[index];
            const std::string_view kind(reinterpret_cast<const char*>(content.mime.ptr), content.mime.len);
            if (!kind.starts_with("text/plain") || content.data.len > kLargestCopy) continue;
            static_cast<Terminal*>(self)->copied_ = std::string(reinterpret_cast<const char*>(content.data.ptr), content.data.len);
            reply.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS;
            break;
        }
        if (write->reply) write->reply(write, &reply);
    };
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, reinterpret_cast<const void*>(copy));
}

Terminal::~Terminal() {
    ghostty_search_free(search_);
    ghostty_selection_gesture_free(gesture_, terminal_);
    ghostty_mouse_encoder_free(mouse_);
    ghostty_key_encoder_free(keys_);
    ghostty_render_state_row_cells_free(cells_);
    ghostty_render_state_row_iterator_free(rows_);
    ghostty_render_state_free(state_);
    ghostty_terminal_free(terminal_);
}

void Terminal::Feed(ByteView data) {
    ghostty_terminal_vt_write(terminal_, data.data(), data.size());
    if (IsAlternate()) shift_ = 0;
    isChanged_ = true;
}

void Terminal::Hold(bool isHeld) {
    isHeld_ = isHeld;
    isChanged_ = true;
    if (!isHeld) return;
    ++holds_;
    // Only taken here, in the middle of what is fed; it is read when it is drawn.
    isTaken_ = ghostty_render_state_update(state_, terminal_) == GHOSTTY_SUCCESS;
}

void Terminal::EndHold() {
    if (!isHeld_) return;
    Set(terminal_, GHOSTTY_TERMINAL_OPT_MODE, GhosttyTerminalModeConfig{ghostty_mode_new(kSynchronizedOutput, false), false});
    Hold(false);
}

void Terminal::KeepLines(int count) {
    if (count == scrollback_) return;
    scrollback_ = count;
    LimitLines(size_.cols);
    isChanged_ = true;
}

void Terminal::LimitLines(int cols) {
    // Past its limit the library drops the oldest lines a whole page at a time and is left with
    // fewer than the limit, so it is told a page more, as the host's is.
    narrowest_ = std::min(narrowest_, std::max(1, cols));
    Set(terminal_, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, size_t(scrollback_ + kPage / (kCell * (narrowest_ + 1)) + 1));
}

void Terminal::Compress() {
    GhosttyTerminalCompressionResult outcome{};
    ghostty_terminal_compress(terminal_, GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL, &outcome);
}

void Terminal::Reset() {
    ghostty_terminal_reset(terminal_);
    isChanged_ = true;
}

void Terminal::Resize(TermSize size, int cellWidth, int cellHeight) {
    // Before it: narrower, the lines take more rows at once.
    LimitLines(size.cols);
    shift_ = 0;
    // A search holds on to the empty rows at the end. They could not go when the terminal gets lower,
    // and the first lines would go instead, so it is taken up again after it.
    const Found found = size == size_ ? Found{} : WhatIsFound();
    const bool isAgain = search_ && size != size_;
    if (isAgain) SetNeedle({});
    if (ghostty_terminal_resize(terminal_, Cells(size.cols), Cells(size.rows), uint32_t(cellWidth), uint32_t(cellHeight)) == GHOSTTY_SUCCESS) size_ = size;
    if (isAgain) {
        SetNeedle(needle_);
        ghostty_search_run(search_);
        const GhosttySearchScroll stays = GHOSTTY_SEARCH_SCROLL_NONE;
        ghostty_search_set(search_, GHOSTTY_SEARCH_OPT_SELECT_SCROLL, &stays);
        for (size_t place = 0; place < found.chosen; ++place) ghostty_search_select_next(search_);
        ghostty_search_set(search_, GHOSTTY_SEARCH_OPT_SELECT_SCROLL, nullptr);
        isSearchAsked_ = true;
    }
    isChanged_ = true;
}

void Terminal::SetLooks(CursorStyle style, bool blinks) {
    Set(terminal_, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE,
        style == CursorStyle::Block       ? GHOSTTY_CURSOR_STYLE_BLOCK
        : style == CursorStyle::Underline ? GHOSTTY_CURSOR_STYLE_UNDERLINE
                                          : GHOSTTY_CURSOR_STYLE_BAR);
    Set(terminal_, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, blinks);
    isChanged_ = true;
}

bool Terminal::Update() {
    if (isHeld_) {
        if (!std::exchange(isTaken_, false)) return false;
    } else {
        if (!std::exchange(isChanged_, false) && !isSearchBehind_) return false;
        isTaken_ = false;
        if (ghostty_render_state_update(state_, terminal_) != GHOSTTY_SUCCESS) return false;
    }
    uint16_t cols = 0, rows = 0;
    ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_COLS, &cols);
    ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_ROWS, &rows);
    GhosttyRenderStateDirty dirty = GHOSTTY_RENDER_STATE_DIRTY_FULL;
    ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty);
    GhosttyRenderStateOverscan around{};
    ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_OVERSCAN, &around);
    // Colors of the palette are read into the cells.
    const GhosttyRenderStateColors before = colors_;
    const bool hasColors = ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors_) == GHOSTTY_SUCCESS;
    const bool isAll = dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL || screen_.cols != cols || screen_.rows != rows || screen_.hasRowAbove != (around.above > 0) || isMarked_ || search_ ||
                       memcmp(&before.palette, &colors_.palette, sizeof before.palette) != 0;
    screen_.cols = cols, screen_.rows = rows;
    screen_.hasRowAbove = around.above > 0;
    if (hasColors)
        screen_.text = Of(colors_.foreground), screen_.ground = Of(colors_.background), screen_.cursorColor = colors_.cursor_has_value ? Of(colors_.cursor) : theme::kCursor;
    screen_.cursor.reset();
    GhosttyRenderStateCursor cursor{};
    cursor.size = sizeof cursor;
    if (ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor) == GHOSTTY_SUCCESS && cursor.viewport_has_value && cursor.visible)
        screen_.cursor = Cursor{cursor.viewport_x - (cursor.wide_tail ? 1 : 0), cursor.viewport_y, cursor.visual_style, cursor.blinking};
    const auto bar = Get(GHOSTTY_TERMINAL_DATA_SCROLLBAR, GhosttyTerminalScrollbar{});
    screen_.total = bar.total, screen_.above = bar.offset, screen_.inView = bar.len;
    if (isAll || dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE) ReadRows(isAll);
    screen_.shift = screen_.hasRowAbove ? shift_ : 0;
    MarkFound();
    ghostty_render_state_clean(state_);
    return true;
}

void Terminal::ReadRows(bool isAll) {
    const size_t cols = size_t(screen_.cols);
    // The row above the first comes last.
    if (isAll) screen_.cells.assign(cols * size_t(screen_.rows + 1), Cell()), screen_.clusters.clear();
    if (ghostty_render_state_get(state_, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rows_) != GHOSTTY_SUCCESS) return;
    const size_t kept = screen_.clusters.size();
    uint16_t place = 0;
    while (isAll ? ghostty_render_state_row_iterator_next(rows_) : ghostty_render_state_row_iterator_next_dirty(rows_, &place)) {
        int32_t row = 0;
        ghostty_render_state_row_get(rows_, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &row);
        if (row < -1 || row >= screen_.rows) continue;
        const size_t start = size_t(row == -1 ? screen_.rows : row) * cols;
        if (!isAll) {
            std::fill_n(screen_.cells.begin() + ptrdiff_t(start), cols, Cell());
            std::erase_if(screen_.clusters, [&](const auto& one) { return one.first >= start && one.first < start + cols; });
        }
        ReadRow(uint32_t(start));
    }
    if (screen_.clusters.size() != kept || !isAll) std::stable_sort(screen_.clusters.begin(), screen_.clusters.end(), [](const auto& one, const auto& other) { return one.first < other.first; });
}

void Terminal::ReadRow(uint32_t start) {
    if (ghostty_render_state_row_get(rows_, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells_) != GHOSTTY_SUCCESS) return;
    for (int x = 0; x < screen_.cols && ghostty_render_state_row_cells_next(cells_); ++x) screen_.cells[start + x] = ReadCell(start + x);
    GhosttyRenderStateRowSelection selected{};
    selected.size = sizeof selected;
    if (ghostty_render_state_row_get(rows_, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selected) != GHOSTTY_SUCCESS) return;
    for (int x = selected.start_x; x <= selected.end_x && x < screen_.cols; ++x) screen_.cells[start + x].flags |= Cell::kSelected;
}

Cell Terminal::ReadCell(uint32_t index) {
    Cell cell;
    uint32_t characters[16];
    GhosttyCodepointBuffer text{characters, std::size(characters), 0};
    if (ghostty_render_state_row_cells_get(cells_, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &text) != GHOSTTY_INVALID_VALUE && text.len > 0) {
        cell.character = characters[0];
        if (text.len > 1) {
            screen_.clusters.emplace_back(index, std::u32string(characters, characters + std::min(text.len, std::size(characters))));
            cell.flags |= Cell::kCluster;
        }
    }
    GhosttyColorRgb color{};
    if (ghostty_render_state_row_cells_get(cells_, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &color) == GHOSTTY_SUCCESS) cell.background = Of(color), cell.flags |= Cell::kHasBackground;
    bool isStyled = false;
    if (ghostty_render_state_row_cells_get(cells_, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING, &isStyled) != GHOSTTY_SUCCESS || isStyled) {
        GhosttyStyle style{};
        if (ghostty_render_state_row_cells_get(cells_, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style) == GHOSTTY_SUCCESS) {
            cell.flags |= style.flags;
            if (const auto own = ColorOf(style.fg_color, style.flags & GHOSTTY_STYLE_FLAG_BOLD)) cell.foreground = *own, cell.flags |= Cell::kHasForeground;
            if (const auto own = ColorOf(style.underline_color, false)) cell.line = *own, cell.flags |= Cell::kHasLineColor;
        }
    }
    GhosttyCell raw{};
    GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
    if (ghostty_render_state_row_cells_get(cells_, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS && ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS &&
        wide == GHOSTTY_CELL_WIDE_WIDE)
        cell.flags |= Cell::kWide;
    return cell;
}

std::optional<Color> Terminal::ColorOf(const GhosttyStyleColor& color, bool isBrighter) const {
    // The first eight colors are the bright ones for bold text, as in the Mac's app.
    if (color.tag == GHOSTTY_STYLE_COLOR_PALETTE) return Of(colors_.palette[isBrighter && color.value.palette < 8 ? color.value.palette + 8 : color.value.palette]);
    if (color.tag == GHOSTTY_STYLE_COLOR_RGB) return Of(color.value.rgb);
    return std::nullopt;
}

bool Terminal::IsAlternate() const { return Get(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE; }

bool Terminal::IsOn(uint16_t mode) const {
    GhosttyTerminalModeConfig config{ghostty_mode_new(mode, false), false};
    return ghostty_terminal_get(terminal_, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS && config.value;
}

void Terminal::Scroll(int lines) {
    GhosttyTerminalScrollViewport to{};
    to.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA;
    to.value.delta = lines;
    ghostty_terminal_scroll_viewport(terminal_, to);
    shift_ = 0;
    isChanged_ = true;
}

void Terminal::ScrollToRow(uint64_t row) {
    GhosttyTerminalScrollViewport to{};
    to.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW;
    to.value.row = size_t(row);
    ghostty_terminal_scroll_viewport(terminal_, to);
    shift_ = 0;
    isChanged_ = true;
}

void Terminal::ScrollByPixels(int pixels, int cellHeight) {
    const auto bar = Get(GHOSTTY_TERMINAL_DATA_SCROLLBAR, GhosttyTerminalScrollbar{});
    // From the first line's top, as if all lines were in one long picture.
    const int64_t height = std::max(1, cellHeight), last = int64_t(bar.total - bar.len) * height;
    const int64_t place = std::clamp(int64_t(bar.offset) * height - shift_ - pixels, int64_t(0), std::max(int64_t(0), last));
    const int64_t row = (place + height - 1) / height;
    if (uint64_t(row) != bar.offset) ScrollToRow(uint64_t(row));
    shift_ = int(row * height - place);
    isChanged_ = true;
}

void Terminal::ScrollToBottom() {
    GhosttyTerminalScrollViewport to{};
    to.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM;
    ghostty_terminal_scroll_viewport(terminal_, to);
    shift_ = 0;
    isChanged_ = true;
}

bool Terminal::IsAtBottom() const {
    const auto bar = Get(GHOSTTY_TERMINAL_DATA_SCROLLBAR, GhosttyTerminalScrollbar{});
    return shift_ == 0 && bar.offset + bar.len >= bar.total;
}

Bytes Terminal::Encode(const KeyPress& press) {
    ghostty_key_encoder_set_from_terminal(keys_, terminal_);
    const GhosttyOptionAsAlt alt = GHOSTTY_OPTION_AS_ALT_TRUE;
    ghostty_key_encoder_set(keys_, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &alt);
    // A Windows console asks for keys as Windows has them, and gives its programs what they want of
    // it: Shift+Return is then another key than Return.
    const bool isWindowsConsole = IsOn(9001);
    ghostty_key_encoder_set(keys_, GHOSTTY_KEY_ENCODER_OPT_WIN32_INPUT, &isWindowsConsole);
    GhosttyKeyEvent event = nullptr;
    if (ghostty_key_event_new(nullptr, &event) != GHOSTTY_SUCCESS) return {};
    ghostty_key_event_set_action(event, press.isRelease ? GHOSTTY_KEY_ACTION_RELEASE : press.isRepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS);
    ghostty_key_event_set_key(event, press.key);
    ghostty_key_event_set_mods(event, press.mods);
    if (press.plain >= 0x20) ghostty_key_event_set_unshifted_codepoint(event, press.plain);
    if (!press.text.empty()) {
        ghostty_key_event_set_utf8(event, {reinterpret_cast<const uint8_t*>(press.text.data()), press.text.size()});
        // Shift is what made the text, and not a part of the key any more. With Control it is.
        if ((press.mods & GHOSTTY_MODS_SHIFT) && !(press.mods & GHOSTTY_MODS_CTRL)) ghostty_key_event_set_consumed_mods(event, GHOSTTY_MODS_SHIFT);
    }
    GhosttyKeyEventWin32 windows{};
    windows.virtual_key = press.virtualKey;
    windows.scan_code = press.scanCode;
    windows.extended = press.isExtended;
    ghostty_key_event_set_win32(event, windows);
    Bytes encoded(256);
    size_t count = 0;
    if (ghostty_key_encoder_encode(keys_, event, encoded.data(), encoded.size(), &count) != GHOSTTY_SUCCESS) count = 0;
    ghostty_key_event_free(event);
    encoded.resize(count);
    return encoded;
}

Bytes Terminal::EncodePaste(std::string_view text) const { return ToBytes(SentText(std::string(text), IsOn(2004))); }

Bytes Terminal::EncodeFocus(bool isFocused) const {
    if (!IsOn(1004)) return {};
    Bytes encoded(8);
    size_t count = 0;
    if (ghostty_focus_encode(isFocused ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, encoded.data(), encoded.size(), &count) != GHOSTTY_SUCCESS) count = 0;
    encoded.resize(count);
    return encoded;
}

bool Terminal::WantsMouse() const { return Get(GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, false); }

Bytes Terminal::EncodeMouse(MouseAction action, GhosttyMouseButton button, const TerminalPoint& at, GhosttyMods mods) {
    ghostty_mouse_encoder_set_from_terminal(mouse_, terminal_);
    GhosttyMouseEncoderSize size{};
    size.size = sizeof size;
    size.cell_width = uint32_t(at.cellWidth), size.cell_height = uint32_t(at.cellHeight);
    size.screen_width = size.cell_width * uint32_t(size_.cols), size.screen_height = size.cell_height * uint32_t(size_.rows);
    ghostty_mouse_encoder_set(mouse_, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size);
    const bool isHeld = button != GHOSTTY_MOUSE_BUTTON_UNKNOWN && action != MouseAction::Release;
    ghostty_mouse_encoder_set(mouse_, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &isHeld);
    GhosttyMouseEvent event = nullptr;
    if (ghostty_mouse_event_new(nullptr, &event) != GHOSTTY_SUCCESS) return {};
    ghostty_mouse_event_set_action(event, GhosttyMouseAction(action));
    if (button != GHOSTTY_MOUSE_BUTTON_UNKNOWN) ghostty_mouse_event_set_button(event, button);
    ghostty_mouse_event_set_mods(event, mods);
    ghostty_mouse_event_set_position(event, {float(std::max(0.0, at.x)), float(std::max(0.0, at.y))});
    Bytes encoded(64);
    size_t count = 0;
    if (ghostty_mouse_encoder_encode(mouse_, event, encoded.data(), encoded.size(), &count) != GHOSTTY_SUCCESS) count = 0;
    ghostty_mouse_event_free(event);
    encoded.resize(count);
    return encoded;
}

std::optional<GhosttyGridRef> Terminal::CellAt(const TerminalPoint& at) const {
    GhosttyPoint point{};
    point.tag = GHOSTTY_POINT_TAG_VIEWPORT;
    point.value.coordinate.x = uint16_t(std::clamp(at.x / at.cellWidth, 0.0, double(size_.cols - 1)));
    point.value.coordinate.y = uint32_t(std::clamp(at.y / at.cellHeight, 0.0, double(size_.rows - 1)));
    GhosttyGridRef found{};
    if (ghostty_terminal_grid_ref(terminal_, point, &found) != GHOSTTY_SUCCESS) return std::nullopt;
    return found;
}

std::optional<GhosttySelection> Terminal::Gesture(GhosttySelectionGestureEvent event) {
    GhosttySelection selection{};
    if (ghostty_selection_gesture_event(gesture_, terminal_, event, &selection) != GHOSTTY_SUCCESS) return std::nullopt;
    return selection;
}

void Terminal::Choose(const std::optional<GhosttySelection>& selection) {
    ghostty_terminal_set(terminal_, GHOSTTY_TERMINAL_OPT_SELECTION, selection ? &*selection : nullptr);
    isChanged_ = true;
}

void Terminal::SelectFrom(const TerminalPoint& at, uint64_t nanoseconds, uint64_t repeatWithin) {
    const auto cell = CellAt(at);
    if (!cell) return;
    GestureEvent event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, *cell);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, Position(at));
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_DISTANCE, at.cellWidth);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, nanoseconds);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, repeatWithin);
    Choose(Gesture(event.Get()));
}

namespace {
GhosttySelectionGestureGeometry Geometry(TermSize size, const TerminalPoint& at) {
    return {uint32_t(size.cols), uint32_t(at.cellWidth), 0, uint32_t(at.cellHeight * size.rows)};
}
}

void Terminal::SelectTo(const TerminalPoint& at, bool isBlock) {
    const auto cell = CellAt(at);
    if (!cell) return;
    GestureEvent event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, *cell);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, Position(at));
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, isBlock);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, Geometry(size_, at));
    Choose(Gesture(event.Get()));
}

bool Terminal::SelectOnward(const TerminalPoint& at, bool isBlock) {
    GhosttySelectionGestureAutoscroll way = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE;
    if (ghostty_selection_gesture_get(gesture_, terminal_, GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL, &way) != GHOSTTY_SUCCESS || way == GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE) return false;
    GestureEvent event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK);
    const GhosttyPointCoordinate cell{uint16_t(std::clamp(at.x / at.cellWidth, 0.0, double(size_.cols - 1))), uint32_t(std::clamp(at.y / at.cellHeight, 0.0, double(size_.rows - 1)))};
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, cell);
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, Geometry(size_, at));
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, Position(at));
    event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, isBlock);
    if (const auto selection = Gesture(event.Get())) Choose(selection);
    return true;
}

void Terminal::EndSelect(const TerminalPoint& at) {
    GestureEvent event(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE);
    if (const auto cell = CellAt(at)) event.Set(GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, *cell);
    Gesture(event.Get());
}

void Terminal::SelectAll() {
    GhosttySelection selection{};
    if (ghostty_terminal_select_all(terminal_, &selection) == GHOSTTY_SUCCESS) Choose(selection);
}

void Terminal::SelectNothing() { Choose(std::nullopt); }

std::string Terminal::TextOf(const GhosttySelection& selection) const {
    GhosttyFormatter formatter = nullptr;
    if (ghostty_formatter_terminal_new(nullptr, &formatter, terminal_) != GHOSTTY_SUCCESS) return {};
    const GhosttyFormatterFormat plain = GHOSTTY_FORMATTER_FORMAT_PLAIN;
    const bool yes = true;
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &plain);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &yes);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &yes);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection);
    uint8_t* bytes = nullptr;
    size_t count = 0;
    std::string text;
    if (ghostty_formatter_format_alloc(formatter, nullptr, &bytes, &count) == GHOSTTY_SUCCESS && bytes) {
        text = AsText({bytes, count});
        ghostty_free(nullptr, bytes, count);
    }
    ghostty_formatter_free(formatter);
    return text;
}

std::optional<std::string> Terminal::SelectedText() const {
    GhosttySelection selection{};
    if (ghostty_terminal_get(terminal_, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) != GHOSTTY_SUCCESS) return std::nullopt;
    std::string text = TextOf(selection);
    if (text.empty()) return std::nullopt;
    return text;
}

std::optional<std::string> Terminal::LinkAt(const TerminalPoint& at) const {
    const auto cell = CellAt(at);
    if (!cell) return std::nullopt;
    size_t count = 0;
    if (ghostty_grid_ref_hyperlink_uri(&*cell, nullptr, 0, &count) == GHOSTTY_OUT_OF_SPACE) {
        std::string link(count, '\0');
        if (ghostty_grid_ref_hyperlink_uri(&*cell, reinterpret_cast<uint8_t*>(link.data()), link.size(), &count) != GHOSTTY_SUCCESS || !IsWeb(link)) return std::nullopt;
        return link;
    }
    GhosttyTerminalSelectWordOptions options{};
    options.size = sizeof options;
    options.ref = *cell;
    options.boundary_codepoints = kAroundLinks;
    options.boundary_codepoints_len = std::size(kAroundLinks);
    GhosttySelection word{};
    if (ghostty_terminal_select_word(terminal_, &options, &word) != GHOSTTY_SUCCESS) return std::nullopt;
    return AddressIn(TextOf(word));
}

void Terminal::Find(std::string_view text) {
    isChanged_ = isSearchAsked_ = true;
    isSearchBehind_ = false;
    if (text.empty()) {
        ghostty_search_free(std::exchange(search_, nullptr));
        return;
    }
    if (!search_ && ghostty_search_new(nullptr, &search_, terminal_) != GHOSTTY_SUCCESS) {
        search_ = nullptr;
        return;
    }
    needle_ = text;
    SetNeedle(needle_);
    ghostty_search_run(search_);
    ghostty_search_select_next(search_);
    shift_ = 0;
}

void Terminal::SetNeedle(std::string_view text) {
    const GhosttyString needle{reinterpret_cast<const uint8_t*>(text.data()), text.size()};
    ghostty_search_set(search_, GHOSTTY_SEARCH_OPT_NEEDLE, &needle);
}

void Terminal::FindNext(bool isUpward) {
    if (!search_) return;
    isSearchAsked_ = true;
    ghostty_search_run(search_);
    // The library goes from the newest to the oldest, which is upward.
    isUpward ? ghostty_search_select_next(search_) : ghostty_search_select_prev(search_);
    // It is brought into view on whole rows.
    shift_ = 0;
    isChanged_ = true;
}

Terminal::Found Terminal::WhatIsFound() {
    Found found;
    if (!search_) return found;
    ghostty_search_get(search_, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &found.count);
    size_t chosen = 0;
    if (ghostty_search_get(search_, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &chosen) == GHOSTTY_SUCCESS) found.chosen = chosen + 1;
    return found;
}

void Terminal::MarkFound() {
    isMarked_ = search_ != nullptr;
    if (!search_) return;
    // With many places found catching up takes longer than a picture may, so it has a tenth of the
    // time at most. Lines keep their places meanwhile, and what was found in them.
    isSearchBehind_ = !isSearchAsked_ && GetTickCount64() - searchedAt_ < searchTook_ * 10;
    if (!isSearchBehind_) Search();
    const int64_t start = int64_t(screen_.above) * screen_.cols, count = int64_t(screen_.cols) * screen_.rows;
    for (const Mark& mark : marks_)
        for (int64_t index = std::max(start, mark.first); index <= mark.last && index < start + count; ++index) screen_.cells[size_t(index - start)].flags |= mark.flag;
}

void Terminal::Search() {
    const uint64_t began = GetTickCount64();
    isSearchAsked_ = false;
    ghostty_search_run(search_);
    marks_.clear();
    std::vector<GhosttySelection> matches(size_t(screen_.cols * screen_.rows));
    GhosttySelectionBuffer buffer{matches.data(), matches.size(), 0};
    if (ghostty_search_get(search_, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &buffer) != GHOSTTY_SUCCESS) buffer.len = 0;
    const auto mark = [this](const GhosttySelection& match, uint32_t flag) {
        const auto place = [this](const GhosttyGridRef& cell) -> std::optional<int64_t> {
            GhosttyPointCoordinate at{};
            if (ghostty_terminal_point_from_grid_ref(terminal_, &cell, GHOSTTY_POINT_TAG_SCREEN, &at) != GHOSTTY_SUCCESS) return std::nullopt;
            return int64_t(at.y) * screen_.cols + at.x;
        };
        const auto first = place(match.start), last = place(match.end);
        if (first && last) marks_.push_back({std::min(*first, *last), std::max(*first, *last), flag});
    };
    for (size_t index = 0; index < std::min(buffer.len, matches.size()); ++index) mark(matches[index], Cell::kFound);
    GhosttySelection chosen{};
    if (ghostty_search_get(search_, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &chosen) == GHOSTTY_SUCCESS) mark(chosen, Cell::kSelected);
    searchedAt_ = GetTickCount64(), searchTook_ = searchedAt_ - began;
}

std::string Screen::Text() const {
    std::string said;
    size_t cluster = 0;
    for (int row = 0; row < rows; ++row) {
        std::u32string line;
        for (int col = 0; col < cols; ++col) {
            const size_t place = size_t(row) * size_t(cols) + size_t(col);
            const Cell& cell = cells[place];
            if (cell.flags & Cell::kCluster) {
                while (cluster < clusters.size() && clusters[cluster].first < place) ++cluster;
                if (cluster < clusters.size() && clusters[cluster].first == place) line += clusters[cluster].second;
            } else {
                line.push_back(cell.character ? cell.character : U' ');
            }
            // The second half of a wide one is no space.
            if (cell.flags & Cell::kWide) ++col;
        }
        line.erase(line.find_last_not_of(U' ') + 1);
        std::wstring wide;
        for (const char32_t one : line) {
            if (one >= 0x10000) wide.push_back(wchar_t(0xD7C0 + (one >> 10))), wide.push_back(wchar_t(0xDC00 + (one & 0x3FF)));
            else wide.push_back(wchar_t(one));
        }
        said += ToUtf8(wide) + "\n";
    }
    said.erase(said.find_last_not_of('\n') + 1);
    return said;
}

}
