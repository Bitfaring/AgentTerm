#include "Grid.h"

#include <algorithm>
#include <cmath>

#include "BoxDrawing.h"
#include "Text.h"

namespace agentterm {

namespace {

constexpr size_t kLayoutsKept = 4096;
constexpr uint32_t kFaceBits = Cell::kBold | Cell::kItalic;

/// Light text on a dark ground looks heavier than it is, Cascadia's more than the Mac's font: one step
/// lighter sets bold apart again. A family without that weight gives its regular one.
DWRITE_FONT_WEIGHT Weight(uint32_t flags) { return flags & Cell::kBold ? DWRITE_FONT_WEIGHT_BOLD : DWRITE_FONT_WEIGHT_SEMI_LIGHT; }
DWRITE_FONT_STYLE Slant(uint32_t flags) { return flags & Cell::kItalic ? DWRITE_FONT_STYLE_ITALIC : DWRITE_FONT_STYLE_NORMAL; }

/// Nothing where the terminal's own color shows.
std::optional<Color> Background(const Screen& screen, const Cell& cell) {
    if (cell.flags & Cell::kSelected) return theme::kSelection;
    if (cell.flags & Cell::kFound) return theme::kFound;
    if (cell.flags & Cell::kInverse) return cell.flags & Cell::kHasForeground ? cell.foreground : screen.text;
    if (cell.flags & Cell::kHasBackground) return cell.background;
    return std::nullopt;
}

Color Foreground(const Screen& screen, const Cell& cell) {
    const Color own = cell.flags & Cell::kHasForeground ? cell.foreground : screen.text;
    const bool isInverse = (cell.flags & Cell::kInverse) && !(cell.flags & (Cell::kSelected | Cell::kFound));
    const Color color = isInverse ? (cell.flags & Cell::kHasBackground ? cell.background : screen.ground) : own;
    return cell.flags & Cell::kFaint ? color.Faded(0.5f) : color;
}

/// The scripts written in squares: kana, Han, Hangul, Bopomofo, their punctuation, and the
/// full-width forms of Latin. As `WideGlyphs` of the other apps.
bool IsSquare(char32_t character) {
    constexpr std::pair<char32_t, char32_t> kRanges[] = {{0x1100, 0x115F}, {0x2E80, 0x303E}, {0x3041, 0x33FF}, {0x3400, 0x4DBF}, {0x4E00, 0x9FFF}, {0xA960, 0xA97F}, {0xAC00, 0xD7A3}, {0xF900, 0xFAFF},
        {0xFE30, 0xFE4F}, {0xFF01, 0xFF60}, {0xFFE0, 0xFFE6}, {0x20000, 0x2FFFD}, {0x30000, 0x3FFFD}};
    return std::any_of(std::begin(kRanges), std::end(kRanges), [character](const auto& range) { return character >= range.first && character <= range.second; });
}

/// The first of the user's languages that is written with Han characters, which each draws a little
/// differently, or Japanese.
std::wstring SquareLanguage() {
    ULONG count = 0, size = 0;
    GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, nullptr, &size);
    std::vector<wchar_t> names(std::max(size, 2ul));
    if (!GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, names.data(), &size)) return L"ja-JP";
    for (const wchar_t* name = names.data(); *name; name += wcslen(name) + 1)
        for (const wchar_t* one : {L"ja", L"zh", L"ko"})
            if (std::wstring_view(name).starts_with(one)) return name;
    return L"ja-JP";
}

std::wstring Wide(const std::u32string& text) {
    std::wstring wide;
    for (const char32_t character : text) {
        if (character < 0x10000) {
            wide.push_back(wchar_t(character));
        } else {
            wide.push_back(wchar_t(0xD800 + ((character - 0x10000) >> 10)));
            wide.push_back(wchar_t(0xDC00 + ((character - 0x10000) & 0x3FF)));
        }
    }
    return wide;
}

}

Grid::Grid(IDWriteFactory2* write, const std::string& family, float size, float scale) : write_(write), size_(std::round(size * scale)), scale_(scale) {
    std::vector<std::wstring> wanted = kCodeFonts;
    if (!family.empty()) wanted.insert(wanted.begin(), ToWide(family));
    family_ = InstalledFont(write, wanted);
    language_ = SquareLanguage();
    ComPtr<IDWriteFontCollection> fonts;
    Check(write->GetSystemFontCollection(&fonts));
    UINT32 index = 0;
    BOOL exists = FALSE;
    Check(fonts->FindFamilyName(family_.c_str(), &index, &exists));
    ComPtr<IDWriteFontFamily> found;
    Check(fonts->GetFontFamily(exists ? index : 0, &found));
    for (uint32_t bits = 0; bits < 4; ++bits) {
        ComPtr<IDWriteFont> font;
        Check(found->GetFirstMatchingFont(Weight(bits), DWRITE_FONT_STRETCH_NORMAL, Slant(bits), &font));
        Check(font->CreateFontFace(&faces_[bits].face));
    }
    IDWriteFontFace* face = faces_[0].face.Get();
    DWRITE_FONT_METRICS metrics{};
    face->GetMetrics(&metrics);
    const UINT16 zero = GlyphOf(0, U'0');
    DWRITE_GLYPH_METRICS advance{};
    Check(face->GetDesignGlyphMetrics(&zero, 1, &advance));
    const auto pixels = [&](int units) { return float(units) * size_ / float(metrics.designUnitsPerEm); };
    const float above = pixels(metrics.ascent), below = pixels(metrics.descent);
    cellWidth_ = std::max(1.0f, std::round(pixels(int(advance.advanceWidth))));
    cellHeight_ = std::max(1.0f, std::round(above + below + pixels(metrics.lineGap)));
    baseline_ = std::round((cellHeight_ - above - below) / 2 + above);
    line_ = std::max(1.0f, std::round(pixels(metrics.underlineThickness)));
    underline_ = std::min(std::max(std::round(baseline_ - pixels(metrics.underlinePosition)), baseline_ + 1), cellHeight_ - line_);
    strike_ = std::round(baseline_ - pixels(metrics.strikethroughPosition));
}

void Grid::Draw(Canvas& to, const Screen& screen, Point at, const Over& over) {
    if (screen.shift > 0) DrawRow(to, screen, screen.rows, at, -1);
    for (int y = 0; y < screen.rows; ++y) DrawRow(to, screen, y, at, y);
    if (screen.cursor) DrawCursor(to, screen, *screen.cursor, at, over);
}

void Grid::DrawRow(Canvas& to, const Screen& screen, int index, Point at, int y) {
    const uint32_t start = uint32_t(index) * uint32_t(screen.cols);
    const Cell* row = &screen.cells[start];
    auto cluster = std::lower_bound(screen.clusters.begin(), screen.clusters.end(), start, [](const auto& one, uint32_t place) { return one.first < place; });
    Backgrounds(to, screen, row, at, y);
    const float top = at.y + float(y) * cellHeight_;
    Run run;
    for (int x = 0; x < screen.cols; x += row[x].flags & Cell::kWide ? 2 : 1) {
        while (cluster != screen.clusters.end() && cluster->first < start + uint32_t(x)) ++cluster;
        const std::u32string* text = cluster != screen.clusters.end() && cluster->first == start + uint32_t(x) ? &cluster->second : nullptr;
        if (!run.glyphs.empty() && run.start + int(run.glyphs.size()) != x) Flush(to, run, at.x, top);
        Glyph(to, row[x], text, CellRect(at, x, y), Foreground(screen, row[x]), x, run);
    }
    Flush(to, run, at.x, top);
    Lines(to, screen, row, at, y);
}

void Grid::Backgrounds(Canvas& to, const Screen& screen, const Cell* row, Point at, int y) {
    for (int start = 0; start < screen.cols;) {
        const auto color = Background(screen, row[start]);
        int end = start + 1;
        while (end < screen.cols && Background(screen, row[end]) == color) ++end;
        if (color) {
            Rect area = CellRect(at, start, y);
            area.w = float(end - start) * cellWidth_;
            to.Fill(area, *color);
        }
        start = end;
    }
}

void Grid::Glyph(Canvas& to, const Cell& cell, const std::u32string* cluster, const Rect& place, Color color, int x, Run& run) {
    if ((cell.flags & Cell::kInvisible) || (cell.character <= ' ' && !cluster)) return;
    if (!cluster && boxes::IsDrawn(cell.character)) return boxes::Draw(to, cell.character, place, color, scale_);
    const size_t face = cell.flags & kFaceBits;
    const uint16_t glyph = !cluster && !(cell.flags & Cell::kWide) ? GlyphOf(face, cell.character) : 0;
    if (glyph == 0) return OtherFont(to, cluster ? *cluster : std::u32string(1, cell.character), cell.flags, place, color);
    if (!run.glyphs.empty() && (run.face != face || run.color != color)) Flush(to, run, place.x - float(x) * cellWidth_, place.y);
    if (run.glyphs.empty()) run.start = x, run.face = face, run.color = color;
    run.glyphs.push_back(glyph);
}

uint16_t Grid::GlyphOf(size_t face, char32_t character) {
    const auto [known, isNew] = faces_[face].glyphs.try_emplace(character, uint16_t(0));
    if (isNew) {
        const UINT32 one = character;
        if (FAILED(faces_[face].face->GetGlyphIndices(&one, 1, &known->second))) known->second = 0;
    }
    return known->second;
}

void Grid::Flush(Canvas& to, Run& run, float left, float top) {
    if (run.glyphs.empty()) return;
    const std::vector<float> advances(run.glyphs.size(), cellWidth_);
    DWRITE_GLYPH_RUN glyphs{};
    glyphs.fontFace = faces_[run.face].face.Get();
    glyphs.fontEmSize = size_;
    glyphs.glyphCount = UINT32(run.glyphs.size());
    glyphs.glyphIndices = run.glyphs.data();
    glyphs.glyphAdvances = advances.data();
    to.Context()->DrawGlyphRun({left + float(run.start) * cellWidth_, top + baseline_}, &glyphs, to.Paint(run.color));
    run.glyphs.clear();
}

void Grid::OtherFont(Canvas& to, const std::u32string& text, uint32_t flags, const Rect& cell, Color color) {
    if (layouts_.size() >= kLayoutsKept) layouts_.clear();
    const auto key = std::pair(text, flags & (kFaceBits | Cell::kWide));
    auto known = layouts_.find(key);
    if (known == layouts_.end()) known = layouts_.emplace(key, Lay(text, flags)).first;
    const Placed& placed = known->second;
    // A sign one cell wide, as ✓ and ⏺, is text in the text's color. Emoji take two.
    to.Context()->DrawTextLayout({cell.x + placed.offset.x, cell.y + placed.offset.y}, placed.layout.Get(), to.Paint(color),
        flags & Cell::kWide ? D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT : D2D1_DRAW_TEXT_OPTIONS_NONE);
}

Grid::Placed Grid::Lay(const std::u32string& text, uint32_t flags) {
    const float room = (flags & Cell::kWide ? 2 : 1) * cellWidth_;
    const std::wstring wide = Wide(text);
    const bool isSquare = (flags & Cell::kWide) && IsSquare(text.front());
    const auto lay = [&](float size, float& width, float& baseline) {
        ComPtr<IDWriteTextFormat> format;
        Check(write_->CreateTextFormat(family_.c_str(), nullptr, Weight(flags), Slant(flags), DWRITE_FONT_STRETCH_NORMAL, size, isSquare ? language_.c_str() : L"en-us", &format));
        format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        ComPtr<IDWriteTextLayout> layout;
        Check(write_->CreateTextLayout(wide.data(), UINT32(wide.size()), format.Get(), 10'000, 10'000, &layout));
        DWRITE_TEXT_METRICS metrics{};
        Check(layout->GetMetrics(&metrics));
        DWRITE_LINE_METRICS line{};
        UINT32 count = 0;
        layout->GetLineMetrics(&line, 1, &count);
        width = metrics.width, baseline = line.baseline;
        return layout;
    };
    float width = 0, baseline = 0;
    // A character written in a square fills its two cells: at the letters' size there is a gap after
    // each, and a line of them reads as if it were spaced.
    const float wanted = isSquare ? room : size_;
    auto layout = lay(wanted, width, baseline);
    // Made to fit rather than cut off, or drawn over the next cell.
    if (width > room * 1.02f) layout = lay(std::max(1.0f, wanted * room / width), width, baseline);
    return {layout, {std::round((room - width) / 2), baseline_ - baseline}};
}

void Grid::Lines(Canvas& to, const Screen& screen, const Cell* row, Point at, int y) {
    for (int x = 0; x < screen.cols; ++x) {
        const Cell& cell = row[x];
        const int kind = cell.UnderlineKind();
        if (kind == 0 && !(cell.flags & (Cell::kStrikethrough | Cell::kOverline))) continue;
        const Color text = Foreground(screen, cell), color = cell.flags & Cell::kHasLineColor ? cell.line : text;
        const Rect area = CellRect(at, x, y);
        if (cell.flags & Cell::kStrikethrough) to.Fill({area.x, area.y + strike_, area.w, line_}, text);
        if (cell.flags & Cell::kOverline) to.Fill({area.x, area.y, area.w, line_}, text);
        const float top = area.y + underline_;
        const auto under = [&](float from) { to.Fill({area.x, from, area.w, line_}, color); };
        switch (kind) {
        case 0: break;
        case GHOSTTY_SGR_UNDERLINE_DOUBLE:
            under(std::min(top + line_, area.Bottom() - line_));
            under(top - line_);
            break;
        case GHOSTTY_SGR_UNDERLINE_CURLY: {
            // Up on the first half of each cell and down on the other.
            const float low = area.Bottom() - line_, high = top - line_, half = area.x + area.w / 2;
            to.Line({area.x, low}, {half, high}, line_, color);
            to.Line({half, high}, {area.Right(), low}, line_, color);
            break;
        }
        case GHOSTTY_SGR_UNDERLINE_DOTTED:
        case GHOSTTY_SGR_UNDERLINE_DASHED: {
            const int parts = kind == GHOSTTY_SGR_UNDERLINE_DOTTED ? 4 : 2;
            const float step = area.w / float(parts);
            for (int part = 0; part < parts; ++part) to.Fill({area.x + float(part) * step, top, std::max(1.0f, step * 0.6f), line_}, color);
            break;
        }
        default: under(top);
        }
    }
}

void Grid::DrawCursor(Canvas& to, const Screen& screen, const Cursor& cursor, Point at, const Over& over) {
    if (cursor.x < 0 || cursor.x >= screen.cols || cursor.y >= screen.rows) return;
    Rect area = CellRect(at, cursor.x, cursor.y);
    if (!over.composing.empty()) return DrawComposing(to, screen, over, area);
    const Color color = screen.cursorColor;
    const uint32_t index = uint32_t(cursor.y * screen.cols + cursor.x);
    const Cell& cell = screen.cells[index];
    if (cell.flags & Cell::kWide) area.w *= 2;
    const float bar = std::max(1.0f, std::round(2 * scale_));
    if (!over.hasFocus) return to.Outline(area, 0, line_, color.Faded(0.7f));
    if (!over.isLit) return;
    switch (cursor.style) {
    case GHOSTTY_CURSOR_STYLE_BAR: return to.Fill({area.x, area.y, bar, area.h}, color);
    case GHOSTTY_CURSOR_STYLE_UNDERLINE: return to.Fill({area.x, area.Bottom() - bar, area.w, bar}, color);
    case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: return to.Outline(area, 0, line_, color);
    default: break;
    }
    to.Fill(area, color);
    // The character under it, in the color behind it.
    const auto cluster = std::lower_bound(screen.clusters.begin(), screen.clusters.end(), index, [](const auto& one, uint32_t place) { return one.first < place; });
    Run run;
    Glyph(to, cell, cluster != screen.clusters.end() && cluster->first == index ? &cluster->second : nullptr, area, screen.ground, cursor.x, run);
    Flush(to, run, at.x, area.y);
}

void Grid::DrawComposing(Canvas& to, const Screen& screen, const Over& over, Rect place) {
    std::vector<uint32_t> characters;
    const std::wstring& text = over.composing;
    for (size_t index = 0; index < text.size(); ++index) {
        uint32_t character = text[index];
        if (character >= 0xD800 && character < 0xDC00 && index + 1 < text.size()) character = 0x10000 + ((character - 0xD800) << 10) + (uint32_t(text[++index]) - 0xDC00);
        characters.push_back(character);
    }
    // A letter and its marks are one: "e", a circumflex and a dot below are "ệ".
    for (size_t at = 0; at < characters.size();) {
        uint8_t cells = 1;
        const size_t count = std::max<size_t>(1, ghostty_unicode_grapheme_width(characters.data() + at, characters.size() - at, &cells));
        const bool isWide = cells > 1;
        const std::u32string whole(characters.begin() + ptrdiff_t(at), characters.begin() + ptrdiff_t(std::min(at + count, characters.size())));
        place.w = cellWidth_ * (isWide ? 2 : 1);
        to.Fill(place, screen.ground);
        if (whole.front() > ' ') OtherFont(to, whole, isWide ? Cell::kWide : 0, place, screen.text);
        if (over.isComposingMarked) to.Fill({place.x, place.y + underline_, place.w, line_}, screen.cursorColor);
        place.x += place.w;
        at += count;
    }
    to.Fill({place.x, place.y, std::round(2 * scale_), place.h}, screen.cursorColor);
}

}
