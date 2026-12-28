#include "ScreenEmulator.h"

#include <algorithm>
#include <climits>
#include <stdexcept>

namespace agentterm {

namespace {

/// The most kept of a sequence that has begun and not ended, which a copy of the emulator needs.
constexpr size_t kContinuationLimit = 1024 * 1024;
/// The bytes of a page, and of a cell. A row takes one cell's more.
constexpr int kPage = 512 * 1024, kCell = 8;

template <typename Value>
void Set(GhosttyTerminal terminal, GhosttyTerminalOption option, const Value& value) {
    ghostty_terminal_set(terminal, option, &value);
}

uint16_t Cells(int count) {
    return uint16_t(std::clamp(count, 1, 65535));
}

template <typename Value>
Value CellValue(GhosttyGridRef reference, GhosttyCellData data, Value value) {
    GhosttyCell cell{};
    Value read = value;
    if (ghostty_grid_ref_cell(&reference, &cell) != GHOSTTY_SUCCESS || ghostty_cell_get(cell, data, &read) != GHOSTTY_SUCCESS) return value;
    return read;
}

GhosttyCellWide Width(const GhosttyGridRef& reference) {
    return CellValue(reference, GHOSTTY_CELL_DATA_WIDE, GHOSTTY_CELL_WIDE_NARROW);
}

bool HasText(const GhosttyGridRef& reference) {
    // The second column of a wide character holds none itself.
    return Width(reference) == GHOSTTY_CELL_WIDE_SPACER_TAIL || CellValue(reference, GHOSTTY_CELL_DATA_HAS_TEXT, false);
}

bool RowFlag(GhosttyGridRef cell, GhosttyRowData data) {
    GhosttyRow row{};
    bool is = false;
    return ghostty_grid_ref_row(&cell, &row) == GHOSTTY_SUCCESS && ghostty_row_get(row, data, &is) == GHOSTTY_SUCCESS && is;
}

/// Writes rows of a terminal out, as terminal output or as plain text.
class Formatter {
public:
    Formatter(GhosttyTerminal terminal, GhosttyFormatterFormat format) {
        if (ghostty_formatter_terminal_new(nullptr, &formatter_, terminal) != GHOSTTY_SUCCESS) formatter_ = nullptr;
        Set(GHOSTTY_FORMATTER_OPT_EMIT, format);
        // Spaces a program wrote, and empty rows, are part of the screen.
        Set(GHOSTTY_FORMATTER_OPT_TRIM, false);
    }
    ~Formatter() { ghostty_formatter_free(formatter_); }
    Formatter(const Formatter&) = delete;
    Formatter& operator=(const Formatter&) = delete;

    template <typename Value>
    void Set(GhosttyFormatterOption option, const Value& value) {
        if (formatter_) ghostty_formatter_set(formatter_, option, &value);
    }

    void Write(const GhosttySelection& rows, Bytes& out) {
        if (!formatter_) return;
        Set(GHOSTTY_FORMATTER_OPT_SELECTION, rows);
        uint8_t* bytes = nullptr;
        size_t count = 0;
        if (ghostty_formatter_format_alloc(formatter_, nullptr, &bytes, &count) != GHOSTTY_SUCCESS || !bytes) return;
        Append(out, ByteView(bytes, count));
        ghostty_free(nullptr, bytes, count);
    }

private:
    GhosttyFormatter formatter_ = nullptr;
};

}

ScreenEmulator::ScreenEmulator(TermSize size, int scrollback) : size_(size), scrollback_(scrollback) {
    if (ghostty_terminal_new(nullptr, &terminal_, Cells(size.cols), Cells(size.rows)) != GHOSTTY_SUCCESS) throw std::runtime_error("libghostty-vt made no terminal");
    // Lines are what is counted. The limit in bytes it also has, one page unless told otherwise, is lifted.
    LimitLines(size.cols);
    Set(terminal_, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, size_t(PTRDIFF_MAX));
    Set(terminal_, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, kContinuationLimit);
    // An emoji of several characters takes the columns of one, as in the clients' emulators.
    Set(terminal_, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, GhosttyTerminalModeConfig{GHOSTTY_MODE_GRAPHEME_CLUSTER, true});
    // Images are not sent to a client that attaches, so none are kept.
    Set(terminal_, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, uint64_t(0));
}

ScreenEmulator::ScreenEmulator(GhosttyTerminal copy, const ScreenEmulator& original) : terminal_(copy), size_(original.size_), scrollback_(original.scrollback_) {}

ScreenEmulator::~ScreenEmulator() {
    ghostty_terminal_free(terminal_);
}

void ScreenEmulator::Feed(ByteView data) {
    ghostty_terminal_vt_write(terminal_, data.data(), data.size());
}

void ScreenEmulator::Resize(TermSize size) {
    // Before it: narrower, the lines take more rows at once.
    LimitLines(size.cols);
    if (ghostty_terminal_resize(terminal_, Cells(size.cols), Cells(size.rows), 0, 0) == GHOSTTY_SUCCESS) size_ = size;
}

void ScreenEmulator::LimitLines(int cols) {
    // Past its limit the library drops the oldest lines a whole page at a time and is left with
    // fewer than the limit, so it is told a page more. A page has more rows the narrower they are,
    // and is not made smaller when they get wider: the narrowest there was counts.
    narrowest_ = std::min(narrowest_, std::max(1, cols));
    Set(terminal_, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, size_t(scrollback_ + kPage / (kCell * (narrowest_ + 1)) + 1));
}

bool ScreenEmulator::IsAlternate() const {
    return Get(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE;
}

int ScreenEmulator::LinesAbove() const {
    return int(Get(GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, size_t(0)));
}

uint8_t ScreenEmulator::KeyboardFlags() const {
    return Get(GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, uint8_t(0));
}

bool ScreenEmulator::IsOn(uint16_t mode) const {
    return Get(GHOSTTY_TERMINAL_DATA_MODE, GhosttyTerminalModeConfig{ghostty_mode_new(mode, false), false}).value;
}

std::string ScreenEmulator::Title() const {
    const GhosttyString title = Get(GHOSTTY_TERMINAL_DATA_TITLE, GhosttyString{});
    return title.ptr ? std::string(reinterpret_cast<const char*>(title.ptr), title.len) : std::string();
}

void ScreenEmulator::Compress() {
    GhosttyTerminalCompressionResult outcome{};
    ghostty_terminal_compress(terminal_, GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL, &outcome);
}

std::unique_ptr<ScreenEmulator> ScreenEmulator::PrimaryScreen(int leavingBy) const {
    uint8_t* bytes = nullptr;
    size_t count = 0;
    if (ghostty_snapshot_encode_alloc(terminal_, nullptr, &bytes, &count) != GHOSTTY_SUCCESS) return nullptr;
    GhosttySnapshotDecoder decoder = nullptr;
    GhosttyTerminal copied = nullptr;
    if (ghostty_snapshot_decoder_new_buf(nullptr, &decoder, bytes, count) == GHOSTTY_SUCCESS) {
        if (ghostty_snapshot_decoder_decode(decoder, &copied) != GHOSTTY_SUCCESS) copied = nullptr;
        ghostty_snapshot_decoder_free(decoder);
    }
    ghostty_free(nullptr, bytes, count);
    if (!copied) return nullptr;
    std::unique_ptr<ScreenEmulator> copy(new ScreenEmulator(copied, *this));
    copy->Feed(AsBytes("\x1b[?" + std::to_string(leavingBy) + "l"));
    return copy->IsAlternate() ? nullptr : std::move(copy);
}

Bytes ScreenEmulator::Output(int linesAbove, bool withMargins) const {
    const int above = LinesAbove();
    const int first = std::max(0, above - linesAbove), last = above + size_.rows - 1;
    Formatter formatter(terminal_, GHOSTTY_FORMATTER_FORMAT_VT);
    // A line that takes several rows stays one line for the client, which wraps it again. Not where
    // it was changed after it wrapped and does not run on: the library would leave such a row out,
    // and all below it would be a row too high.
    formatter.Set(GHOSTTY_FORMATTER_OPT_UNWRAP, true);
    formatter.Set(GHOSTTY_FORMATTER_OPT_EXTRAS, GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_NONE));
    Bytes out;
    int start = first;
    for (const int row : BrokenWraps(first, last)) {
        const auto rows = Rows(start, row);
        if (!rows) return out;
        formatter.Write(*rows, out);
        Append(out, AsBytes("\r\n"));
        start = row + 1;
    }
    const auto rows = Rows(start, last);
    if (!rows) return out;
    formatter.Set(GHOSTTY_FORMATTER_OPT_EXTRAS, GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_CURSOR | (withMargins ? GHOSTTY_FORMATTER_EXTRA_SCROLLING_REGION : 0u)));
    formatter.Write(*rows, out);
    return out;
}

std::string ScreenEmulator::Text() const {
    const int above = LinesAbove();
    const auto rows = Rows(above, above + size_.rows - 1);
    if (!rows) return {};
    Formatter formatter(terminal_, GHOSTTY_FORMATTER_FORMAT_PLAIN);
    Bytes out;
    formatter.Write(*rows, out);
    return std::string(AsText(out));
}

std::vector<int> ScreenEmulator::BrokenWraps(int first, int last) const {
    std::vector<int> broken;
    auto below = CellAt(0, last);
    for (int row = last - 1; row >= first; --row) {
        const auto start = CellAt(0, row);
        const auto next = below;
        below = start;
        if (!start || !next) continue;
        const bool wraps = RowFlag(*start, GHOSTTY_ROW_DATA_WRAP), continues = RowFlag(*next, GHOSTTY_ROW_DATA_WRAP_CONTINUATION);
        if (!wraps && !continues) continue;
        GhosttyGridRef end = *start;
        end.x = uint16_t(size_.cols - 1);
        const bool runsOn = Width(end) == GHOSTTY_CELL_WIDE_SPACER_HEAD ? Width(*next) == GHOSTTY_CELL_WIDE_WIDE : HasText(end) && HasText(*next);
        if (!wraps || !continues || !runsOn) broken.push_back(row);
    }
    std::reverse(broken.begin(), broken.end());
    return broken;
}

std::optional<GhosttyGridRef> ScreenEmulator::CellAt(int column, int row) const {
    GhosttyPoint point{};
    point.tag = GHOSTTY_POINT_TAG_SCREEN;
    point.value.coordinate = {uint16_t(column), uint32_t(row)};
    GhosttyGridRef found{};
    if (ghostty_terminal_grid_ref(terminal_, point, &found) != GHOSTTY_SUCCESS) return std::nullopt;
    return found;
}

std::optional<GhosttySelection> ScreenEmulator::Rows(int first, int last) const {
    const auto start = CellAt(0, first);
    auto end = CellAt(size_.cols - 1, last);
    if (!start || !end) return std::nullopt;
    // Ending on the column a wide character left empty, the library would take the first character
    // of the next row too.
    if (Width(*end) == GHOSTTY_CELL_WIDE_SPACER_HEAD) end->x -= 1;
    GhosttySelection selection{};
    selection.start = *start;
    selection.end = *end;
    return selection;
}

}
