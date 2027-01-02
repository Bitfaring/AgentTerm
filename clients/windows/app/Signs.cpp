#include "Signs.h"

#include <cmath>

#include "Icons.h"

namespace agentterm {

namespace {

/// Draws in a square of 1 by 1.
class Pen {
public:
    Pen(Canvas& to, const Rect& area, float size, Color color) : to_(to), size_(size), left_(std::round(area.Center().x - size / 2)), top_(std::round(area.Center().y - size / 2)), color_(color) {}

    Point At(float x, float y) const { return {left_ + x * size_, top_ + y * size_}; }
    Rect Box(float x, float y, float w, float h) const { return {left_ + x * size_, top_ + y * size_, w * size_, h * size_}; }
    float Wide(float width) const { return std::max(1.0f, width * size_); }

    void Line(Point from, Point to, float width) const { to_.Line(At(from.x, from.y), At(to.x, to.y), Wide(width), color_); }
    /// With round ends and corners, as a pen makes it.
    void Path(const std::vector<Point>& points, float width) const {
        for (size_t index = 0; index + 1 < points.size(); ++index) Line(points[index], points[index + 1], width);
        for (const Point& point : points) Dot(point, width / 2);
    }
    void Dot(Point at, float radius) const { Dot(at, radius, color_); }
    void Dot(Point at, float radius, Color color) const { to_.Round(Box(at.x - radius, at.y - radius, radius * 2, radius * 2), radius * size_, color); }
    void Ring(float width) const { to_.Outline(Box(0, 0, 1, 1), size_ / 2, Wide(width), color_); }
    void Filled(const Rect& box, float radius) const { to_.Round(Box(box.x, box.y, box.w, box.h), radius * size_, color_); }
    void Outlined(const Rect& box, float radius, float width) const { to_.Outline(Box(box.x, box.y, box.w, box.h), radius * size_, Wide(width), color_); }
    void Shape(std::vector<Point> points) const {
        for (Point& point : points) point = At(point.x, point.y);
        to_.Shape(points, color_);
    }
    /// Closed, each side bent by way of a point.
    void Bent(Point first, std::vector<std::pair<Point, Point>> sides) const {
        for (auto& [by, end] : sides) by = At(by.x, by.y), end = At(end.x, end.y);
        to_.Bent(At(first.x, first.y), sides, color_);
    }
    Pen In(Color color) const {
        Pen other = *this;
        other.color_ = color;
        return other;
    }

private:
    Canvas& to_;
    float size_, left_, top_;
    Color color_;
};

void Exclamation(const Pen& pen, float top, float bottom) {
    pen.Path({{0.5f, top}, {0.5f, bottom - 0.2f}}, 0.12f);
    pen.Dot({0.5f, bottom}, 0.075f);
}

void Octagon(const Pen& pen) { pen.Shape({{0.3f, 0}, {0.7f, 0}, {1, 0.3f}, {1, 0.7f}, {0.7f, 1}, {0.3f, 1}, {0, 0.7f}, {0, 0.3f}}); }

void Bubble(const Pen& pen) {
    pen.Filled({0, 0.04f, 1, 0.76f}, 0.22f);
    pen.Shape({{0.2f, 0.7f}, {0.5f, 0.7f}, {0.22f, 1}});
}

}

bool IsOwnSign(const wchar_t* sign) { return sign && *sign >= icons::kFirstOwn && *sign <= icons::kLastOwn; }

void DrawOwnSign(Canvas& to, const wchar_t* sign, const Rect& area, float size, Color color, Color ground) {
    const Pen pen(to, area, std::round(size), color);
    const Pen under = pen.In(ground);
    switch (*sign - icons::kFirstOwn) {
    case 0:  // Terminal
        pen.Outlined({0, 0.09f, 1, 0.82f}, 0.16f, 0.085f);
        pen.Path({{0.23f, 0.31f}, {0.39f, 0.43f}, {0.23f, 0.55f}}, 0.08f);
        pen.Path({{0.47f, 0.57f}, {0.68f, 0.57f}}, 0.08f);
        break;
    case 1:  // Sparkle: four slim rays
        pen.Bent({0.5f, 0}, {{{0.55f, 0.45f}, {1, 0.5f}}, {{0.55f, 0.55f}, {0.5f, 1}}, {{0.45f, 0.55f}, {0, 0.5f}}, {{0.45f, 0.45f}, {0.5f, 0}}});
        // The rays do not end in nothing.
        pen.Shape({{0.5f, 0.3f}, {0.7f, 0.5f}, {0.5f, 0.7f}, {0.3f, 0.5f}});
        break;
    case 2:  // </>
        pen.Path({{0.22f, 0.27f}, {0, 0.5f}, {0.22f, 0.73f}}, 0.1f);
        pen.Path({{0.78f, 0.27f}, {1, 0.5f}, {0.78f, 0.73f}}, 0.1f);
        pen.Path({{0.6f, 0.14f}, {0.4f, 0.86f}}, 0.1f);
        break;
    case 3:  // An arrow up and forward, in a ring
        pen.Ring(0.09f);
        pen.Path({{0.33f, 0.67f}, {0.65f, 0.35f}}, 0.09f);
        pen.Path({{0.4f, 0.34f}, {0.66f, 0.34f}, {0.66f, 0.6f}}, 0.09f);
        break;
    case 4:  // An airplane, flying to the right
        pen.Filled({0.08f, 0.42f, 0.92f, 0.16f}, 0.08f);
        pen.Shape({{0.38f, 0.45f}, {0.27f, 0.02f}, {0.38f, 0.02f}, {0.7f, 0.45f}});
        pen.Shape({{0.38f, 0.55f}, {0.27f, 0.98f}, {0.38f, 0.98f}, {0.7f, 0.55f}});
        pen.Shape({{0.08f, 0.45f}, {0, 0.24f}, {0.09f, 0.24f}, {0.26f, 0.45f}});
        pen.Shape({{0.08f, 0.55f}, {0, 0.76f}, {0.09f, 0.76f}, {0.26f, 0.55f}});
        break;
    case 5:  // A folder
        pen.Filled({0, 0.1f, 0.46f, 0.4f}, 0.09f);
        pen.Filled({0, 0.2f, 1, 0.68f}, 0.1f);
        break;
    case 6:  // A screen on its foot
        pen.Outlined({0, 0.06f, 1, 0.66f}, 0.1f, 0.11f);
        pen.Filled({0.38f, 0.72f, 0.24f, 0.16f}, 0);
        pen.Path({{0.28f, 0.91f}, {0.72f, 0.91f}}, 0.1f);
        break;
    case 7:  // A laptop
        pen.Outlined({0.12f, 0.16f, 0.76f, 0.54f}, 0.08f, 0.1f);
        pen.Path({{0.05f, 0.82f}, {0.95f, 0.82f}}, 0.1f);
        break;
    case 8:  // A code to be scanned
        for (const Point corner : {Point{0, 0}, Point{0.56f, 0}, Point{0, 0.56f}}) {
            pen.Outlined({corner.x, corner.y, 0.44f, 0.44f}, 0.06f, 0.1f);
            pen.Filled({corner.x + 0.16f, corner.y + 0.16f, 0.13f, 0.13f}, 0);
        }
        for (const Point at : {Point{0.56f, 0.56f}, Point{0.86f, 0.56f}, Point{0.71f, 0.71f}, Point{0.56f, 0.86f}, Point{0.86f, 0.86f}}) pen.Filled({at.x, at.y, 0.14f, 0.14f}, 0);
        break;
    case 9:  // Up and down: a choice
        pen.Path({{0.24f, 0.38f}, {0.5f, 0.12f}, {0.76f, 0.38f}}, 0.15f);
        pen.Path({{0.24f, 0.62f}, {0.5f, 0.88f}, {0.76f, 0.62f}}, 0.15f);
        break;
    case 10:  // Done
        pen.Dot({0.5f, 0.5f}, 0.5f);
        under.Path({{0.29f, 0.52f}, {0.44f, 0.67f}, {0.71f, 0.34f}}, 0.11f);
        break;
    case 11:  // It asks for leave
        Bubble(pen);
        Exclamation(under, 0.2f, 0.65f);
        break;
    case 12:  // It asks something
        Bubble(pen);
        under.Path({{0.37f, 0.29f}, {0.42f, 0.22f}, {0.5f, 0.2f}, {0.58f, 0.22f}, {0.62f, 0.3f}, {0.59f, 0.37f}, {0.51f, 0.43f}, {0.5f, 0.49f}}, 0.1f);
        under.Dot({0.5f, 0.64f}, 0.07f);
        break;
    case 13:  // At work: a ring of dots
        for (int dot = 0; dot < 10; ++dot) {
            const float turn = float(dot) * 6.2831853f / 10;
            pen.Dot({0.5f + 0.44f * std::sin(turn), 0.5f - 0.44f * std::cos(turn)}, 0.065f);
        }
        break;
    case 14:  // Something to know
        pen.Ring(0.09f);
        Exclamation(pen, 0.26f, 0.72f);
        break;
    case 15:  // Something is wrong
        Octagon(pen);
        Exclamation(under, 0.24f, 0.74f);
        break;
    case 16:  // Missing
        pen.Dot({0.5f, 0.5f}, 0.5f);
        under.Path({{0.33f, 0.33f}, {0.67f, 0.67f}}, 0.1f);
        under.Path({{0.67f, 0.33f}, {0.33f, 0.67f}}, 0.1f);
        break;
    case 17:  // Two links of a chain, in a disc
        pen.Dot({0.5f, 0.5f}, 0.5f);
        under.Path({{0.42f, 0.42f}, {0.55f, 0.29f}, {0.64f, 0.27f}, {0.72f, 0.35f}, {0.71f, 0.45f}, {0.58f, 0.58f}}, 0.07f);
        under.Path({{0.58f, 0.58f}, {0.45f, 0.71f}, {0.36f, 0.73f}, {0.28f, 0.65f}, {0.29f, 0.55f}, {0.42f, 0.42f}}, 0.07f);
        break;
    case 18:  // The right half
        pen.Outlined({0, 0.12f, 1, 0.76f}, 0.12f, 0.08f);
        pen.Filled({0.52f, 0.25f, 0.35f, 0.5f}, 0.04f);
        break;
    case 19:  // The lower half
        pen.Outlined({0, 0.12f, 1, 0.76f}, 0.12f, 0.08f);
        pen.Filled({0.13f, 0.52f, 0.74f, 0.24f}, 0.04f);
        break;
    case 20:  // An arrow down, in a ring
        pen.Ring(0.09f);
        pen.Path({{0.5f, 0.26f}, {0.5f, 0.72f}}, 0.09f);
        pen.Path({{0.31f, 0.54f}, {0.5f, 0.73f}, {0.69f, 0.54f}}, 0.09f);
        break;
    case 21:  // A warning: a triangle
        pen.Shape({{0.5f, 0.05f}, {1, 0.92f}, {0, 0.92f}});
        Exclamation(under, 0.36f, 0.79f);
        break;
    case 22:  // Not there
        pen.Ring(0.09f);
        pen.Path({{0.35f, 0.35f}, {0.65f, 0.65f}}, 0.09f);
        pen.Path({{0.65f, 0.35f}, {0.35f, 0.65f}}, 0.09f);
        break;
    case 23:  // A raised hand
        for (const auto& [x, top] : {Point{0.3f, 0.2f}, Point{0.45f, 0.08f}, Point{0.6f, 0.13f}, Point{0.75f, 0.28f}}) pen.Path({{x, top}, {x, 0.6f}}, 0.12f);
        pen.Path({{0.1f, 0.5f}, {0.32f, 0.76f}}, 0.12f);
        pen.Filled({0.24f, 0.5f, 0.57f, 0.46f}, 0.2f);
        break;
    case 24:  // Its turn ended early: a cross in a stop sign
        Octagon(pen);
        under.Path({{0.34f, 0.34f}, {0.66f, 0.66f}}, 0.1f);
        under.Path({{0.66f, 0.34f}, {0.34f, 0.66f}}, 0.1f);
        break;
    case 25:  // The user stopped it: a square in a ring
        pen.Ring(0.09f);
        pen.Filled({0.32f, 0.32f, 0.36f, 0.36f}, 0.05f);
        break;
    default: break;
    }
}

}
