#pragma once
#include <map>
#include <unordered_map>

#include "Canvas.h"
#include "Terminal.h"

namespace agentterm {

/// Draws a terminal's screen. Text in the terminal's own font goes out a run at a time, with the
/// numbers of its glyphs kept; what that font lacks is laid out by DirectWrite, and kept too.
class Grid {
public:
    /// An empty or missing family takes the first of the usual ones that is installed.
    Grid(IDWriteFactory2* write, const std::string& family, float size, float scale);

    float CellWidth() const { return cellWidth_; }
    float CellHeight() const { return cellHeight_; }

    struct Over {
        bool hasFocus = true;
        /// The half of its blinking in which the cursor shows.
        bool isLit = true;
        /// What the input method is putting together, which stands at the cursor.
        std::wstring composing;
        /// Whether it is underlined as something not written yet. Vietnamese is not: there every
        /// word is put together, and is as good as written.
        bool isComposingMarked = true;
    };
    void Draw(Canvas& to, const Screen& screen, Point at, const Over& over);
    Rect CellRect(Point at, int x, int y) const { return {at.x + float(x) * cellWidth_, at.y + float(y) * cellHeight_, cellWidth_, cellHeight_}; }

private:
    struct Face {
        ComPtr<IDWriteFontFace> face;
        std::unordered_map<char32_t, uint16_t> glyphs;
    };
    struct Placed {
        ComPtr<IDWriteTextLayout> layout;
        Point offset;
    };
    struct Run {
        std::vector<uint16_t> glyphs;
        int start = 0;
        size_t face = 0;
        Color color;
    };

    /// The row at `index` of the screen's cells, `y` rows under the first.
    void DrawRow(Canvas& to, const Screen& screen, int index, Point at, int y);
    void Backgrounds(Canvas& to, const Screen& screen, const Cell* row, Point at, int y);
    void Glyph(Canvas& to, const Cell& cell, const std::u32string* cluster, const Rect& place, Color color, int x, Run& run);
    void Flush(Canvas& to, Run& run, float left, float top);
    void Lines(Canvas& to, const Screen& screen, const Cell* row, Point at, int y);
    void DrawCursor(Canvas& to, const Screen& screen, const Cursor& cursor, Point at, const Over& over);
    void DrawComposing(Canvas& to, const Screen& screen, const Over& over, Rect place);
    void OtherFont(Canvas& to, const std::u32string& text, uint32_t flags, const Rect& cell, Color color);
    Placed Lay(const std::u32string& text, uint32_t flags);
    uint16_t GlyphOf(size_t face, char32_t character);

    ComPtr<IDWriteFactory2> write_;
    std::wstring family_, language_;
    Face faces_[4];
    float size_, scale_;
    float cellWidth_ = 1, cellHeight_ = 1, baseline_ = 0, line_ = 1, underline_ = 0, strike_ = 0;
    std::map<std::pair<std::u32string, uint32_t>, Placed> layouts_;
};

}
