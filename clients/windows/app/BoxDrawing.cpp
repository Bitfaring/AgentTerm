#include "BoxDrawing.h"

#include <cmath>

namespace agentterm::boxes {

namespace {

/// What each character of U+2500..U+2580 has going up, right, down and left, two bits each: nothing,
/// a light line, a heavy or a double one. From the characters' Unicode names; none for the dashed,
/// round and slanted ones, which are drawn apart.
constexpr uint8_t kArms[128] = {
    0x44, 0x88, 0x11, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x18, 0x24, 0x28,
    0x50, 0x90, 0x60, 0xA0, 0x05, 0x09, 0x06, 0x0A, 0x41, 0x81, 0x42, 0x82, 0x15, 0x19, 0x16, 0x25,
    0x26, 0x1A, 0x29, 0x2A, 0x51, 0x91, 0x52, 0x61, 0x62, 0x92, 0xA1, 0xA2, 0x54, 0x94, 0x58, 0x98,
    0x64, 0xA4, 0x68, 0xA8, 0x45, 0x85, 0x49, 0x89, 0x46, 0x86, 0x4A, 0x8A, 0x55, 0x95, 0x59, 0x99,
    0x56, 0x65, 0x66, 0x96, 0x5A, 0xA5, 0x69, 0x9A, 0xA9, 0xA6, 0x6A, 0xAA, 0x00, 0x00, 0x00, 0x00,
    0xCC, 0x33, 0x1C, 0x34, 0x3C, 0xD0, 0x70, 0xF0, 0x0D, 0x07, 0x0F, 0xC1, 0x43, 0xC3, 0x1D, 0x37,
    0x3F, 0xD1, 0x73, 0xF3, 0xDC, 0x74, 0xFC, 0xCD, 0x47, 0xCF, 0xDD, 0x77, 0xFF, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x40, 0x01, 0x04, 0x10, 0x80, 0x02, 0x08, 0x20, 0x48, 0x21, 0x84, 0x12,
};
constexpr int kHeavy = 2, kDouble = 3;

/// The middle line of a cell, as thick as asked and on whole pixels.
float Middle(float start, float size, float thickness) { return std::round(start + (size - thickness) / 2); }

struct Span {
    float offset, thickness;
};

void Lines(Canvas& to, int arms, const Rect& cell, Color color, float light) {
    const int up = arms & 3, right = arms >> 2 & 3, down = arms >> 4 & 3, left = arms >> 6 & 3;
    const float x = Middle(cell.x, cell.w, light), y = Middle(cell.y, cell.h, light);
    // How thick a line of this weight is, and where it starts beside the light one in the middle.
    const auto span = [light](int weight) -> Span {
        const float thick = weight == kHeavy ? light * 2 : light;
        return {-std::round((thick - light) / 2), thick};
    };
    // `before` and `after` are the arms across it, on the side of the lower and of the higher
    // coordinate; `opposite` is the one it goes on in.
    const auto arm = [&](int weight, bool isLevel, bool isForward, int before, int after, int opposite) {
        if (weight == 0) return;
        const float start = isLevel ? cell.x : cell.y, end = isLevel ? cell.Right() : cell.Bottom();
        const float across = isLevel ? y : x, along = isLevel ? x : y;
        // From the edge of the cell up to and with a line `at` this far from the middle.
        const auto part = [&](Span own, Span at) {
            const float from = isForward ? along + at.offset : start;
            const float length = (isForward ? end : along + at.offset + at.thickness) - from;
            to.Fill(isLevel ? Rect{from, across + own.offset, length, own.thickness} : Rect{across + own.offset, from, own.thickness, length}, color);
        };
        const float outward = isForward ? light : -light;
        if (weight != kDouble) {
            const bool isBefore = before == kDouble, isAfter = after == kDouble;
            Span at = {-outward, light};  // Up to the far one, whose corner it is.
            if (isBefore && isAfter)
                at = {opposite == 0 ? outward : 0, light};  // Up to the near one of the two it meets, or through both.
            else if (!isBefore && !isAfter)
                at = span(std::max(before, after));
            return part(span(weight), at);
        }
        for (const auto& [offset, near_, far_] : {std::tuple{-light, before, after}, std::tuple{light, after, before}}) {
            // Each of the two turns the corner by itself: inside with a line on its own side,
            // outside with one only on the other.
            const float at = near_ == kDouble ? outward : near_ == 0 && far_ == kDouble ? -outward : 0;
            part({offset, light}, {at, light});
        }
    };
    arm(up, false, false, left, right, down);
    arm(down, false, true, left, right, up);
    arm(left, true, false, up, down, right);
    arm(right, true, true, up, down, left);
}

void Dashes(Canvas& to, char32_t character, const Rect& cell, Color color, float light) {
    const int index = int(character - 0x2504);
    const int count = index <= 3 ? 3 : index <= 7 ? 4 : 2;
    const float thick = index % 2 == 0 ? light : light * 2;
    const bool isLevel = (index & 2) == 0;
    const float step = (isLevel ? cell.w : cell.h) / float(count);
    const float gap = std::max(1.0f, std::round(step * 0.35f));
    for (int dash = 0; dash < count; ++dash) {
        const float from = std::round(float(dash) * step + gap / 2), size = std::max(1.0f, std::round(step - gap));
        to.Fill(isLevel ? Rect{cell.x + from, Middle(cell.y, cell.h, thick), size, thick} : Rect{Middle(cell.x, cell.w, thick), cell.y + from, thick, size}, color);
    }
}

void Arc(Canvas& to, char32_t character, const Rect& cell, Color color, float light) {
    const float x = Middle(cell.x, cell.w, light) + light / 2, y = Middle(cell.y, cell.h, light) + light / 2;
    // Short of the edge, where the next cell's line begins.
    const float radius = std::min(cell.w, cell.h) / 2 - light;
    const float across = character == 0x256D || character == 0x2570 ? 1.0f : -1.0f;
    const float down = character == 0x256D || character == 0x256E ? 1.0f : -1.0f;
    const float side = across > 0 ? cell.Right() : cell.x, end = down > 0 ? cell.Bottom() : cell.y;
    const Point from{x, y + down * radius}, until{x + across * radius, y};
    to.Fill({x - light / 2, std::min(from.y, end), light, std::abs(end - from.y)}, color);
    to.Fill({std::min(until.x, side), y - light / 2, std::abs(side - until.x), light}, color);
    to.Curve(from, {x, y}, until, light, color);
}

void Slants(Canvas& to, char32_t character, const Rect& cell, Color color, float light) {
    if (character != 0x2572) to.Line({cell.Right(), cell.y}, {cell.x, cell.Bottom()}, light, color);
    if (character != 0x2571) to.Line({cell.x, cell.y}, {cell.Right(), cell.Bottom()}, light, color);
}

void Blocks(Canvas& to, char32_t character, const Rect& cell, Color color) {
    const auto part = [&](float x, float y, float w, float h) {
        const float left = std::round(cell.x + cell.w * x), top = std::round(cell.y + cell.h * y);
        to.Fill({left, top, std::round(cell.x + cell.w * (x + w)) - left, std::round(cell.y + cell.h * (y + h)) - top}, color);
    };
    if (character == 0x2580) return part(0, 0, 1, 0.5f);
    if (character <= 0x2588) {
        const float height = float(character - 0x2580) / 8;
        return part(0, 1 - height, 1, height);
    }
    if (character <= 0x258F) return part(0, 0, float(0x2590 - character) / 8, 1);
    if (character == 0x2590) return part(0.5f, 0, 0.5f, 1);
    if (character <= 0x2593) return to.Fill(cell, color.Faded(float(character - 0x2590) * 0.25f));
    if (character == 0x2594) return part(0, 0, 1, 0.125f);
    if (character == 0x2595) return part(0.875f, 0, 0.125f, 1);
    // Which quarters are filled, from the lowest bit: upper left, upper right, lower left, lower right.
    constexpr uint8_t kQuarters[10] = {0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110};
    for (int quarter = 0; quarter < 4; ++quarter)
        if (kQuarters[character - 0x2596] >> quarter & 1) part(float(quarter % 2) * 0.5f, float(quarter / 2) * 0.5f, 0.5f, 0.5f);
}

/// The separators of status lines (Powerline).
void Arrow(Canvas& to, char32_t character, const Rect& cell, Color color, float light) {
    const bool isRight = character < 0xE0B2;
    const float base = isRight ? cell.x : cell.Right(), tip = isRight ? cell.Right() : cell.x;
    const Point points[3] = {{base, cell.y}, {tip, cell.y + cell.h / 2}, {base, cell.Bottom()}};
    if (character % 2 == 0) return to.Shape({points[0], points[1], points[2]}, color);
    to.Line(points[0], points[1], light, color);
    to.Line(points[1], points[2], light, color);
}

}

bool IsDrawn(char32_t character) { return (character >= 0x2500 && character <= 0x259F) || (character >= 0xE0B0 && character <= 0xE0B3); }

void Draw(Canvas& to, char32_t character, const Rect& cell, Color color, float scale) {
    const float light = std::max(1.0f, std::round(scale * 1.1f));
    if ((character >= 0x2504 && character <= 0x250B) || (character >= 0x254C && character <= 0x254F)) return Dashes(to, character, cell, color, light);
    if (character >= 0x256D && character <= 0x2570) return Arc(to, character, cell, color, light);
    if (character >= 0x2571 && character <= 0x2573) return Slants(to, character, cell, color, light);
    if (character <= 0x257F) return Lines(to, kArms[character - 0x2500], cell, color, light);
    if (character <= 0x259F) return Blocks(to, character, cell, color);
    Arrow(to, character, cell, color, light);
}

}
