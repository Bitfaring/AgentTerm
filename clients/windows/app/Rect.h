#pragma once

namespace agentterm {

/// In the window's own pixels.
struct Point {
    float x = 0, y = 0;
};

struct Rect {
    float x = 0, y = 0, w = 0, h = 0;

    constexpr float Right() const { return x + w; }
    constexpr float Bottom() const { return y + h; }
    constexpr Point Center() const { return {x + w / 2, y + h / 2}; }
    constexpr bool Contains(Point at) const { return at.x >= x && at.x < Right() && at.y >= y && at.y < Bottom(); }
    constexpr Rect Inset(float across, float down) const { return {x + across, y + down, w - across * 2, h - down * 2}; }
    constexpr Rect Inset(float by) const { return Inset(by, by); }

    /// Takes a strip off one side and returns it.
    constexpr Rect CutTop(float height) {
        const Rect cut{x, y, w, height};
        y += height, h -= height;
        return cut;
    }
    constexpr Rect CutBottom(float height) {
        h -= height;
        return {x, y + h, w, height};
    }
    constexpr Rect CutLeft(float width) {
        const Rect cut{x, y, width, h};
        x += width, w -= width;
        return cut;
    }
    constexpr Rect CutRight(float width) {
        w -= width;
        return {x + w, y, width, h};
    }
    constexpr bool operator==(const Rect&) const = default;
};

}
