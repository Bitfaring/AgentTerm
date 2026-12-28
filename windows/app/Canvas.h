#pragma once
#include <d2d1_3.h>
#include <d3d11.h>
#include <dwrite_2.h>
#include <dxgi1_2.h>
#include <windows.h>
#include <wrl/client.h>

#include <functional>
#include <map>
#include <string>
#include <unordered_map>
#include <string_view>
#include <utility>
#include <vector>

#include "Rect.h"
#include "Theme.h"

namespace agentterm {

using Microsoft::WRL::ComPtr;

/// Said by whatever of Windows' drawing failed; the window makes its canvas anew then.
struct DrawingFailed {
    HRESULT result;
};
inline void Check(HRESULT result) {
    if (FAILED(result)) throw DrawingFailed{result};
}

enum class Align : uint8_t { Start, Middle, End };

struct TextStyle {
    enum class Family : uint8_t { Text, Icon, Code };
    float size = 13;
    Family family = Family::Text;
    enum class Weight : uint8_t { Light, Regular, Medium, Strong };
    Weight weight = Weight::Regular;
    bool wraps = false;
    Align align = Align::Start;

    static TextStyle Icon(float size) { return {.size = size, .family = Family::Icon, .align = Align::Middle}; }
    TextStyle Strong() const { return With([](TextStyle& style) { style.weight = Weight::Strong; }); }
    TextStyle Medium() const { return With([](TextStyle& style) { style.weight = Weight::Medium; }); }
    TextStyle Code() const { return With([](TextStyle& style) { style.family = Family::Code; }); }
    TextStyle Wrapped() const { return With([](TextStyle& style) { style.wraps = true; }); }
    TextStyle Aligned(Align to) const { return With([to](TextStyle& style) { style.align = to; }); }
    auto operator<=>(const TextStyle&) const = default;

private:
    TextStyle With(const std::function<void(TextStyle&)>& change) const {
        TextStyle style = *this;
        change(style);
        return style;
    }
};

/// Direct2D on a swap chain, with only what this window draws. Everything is in the window's own
/// pixels; what is sized for people is scaled by the caller.
class Canvas {
public:
    explicit Canvas(HWND window);
    ~Canvas();
    Canvas(const Canvas&) = delete;
    Canvas& operator=(const Canvas&) = delete;

    void Resize(UINT width, UINT height);
    void Begin(Color background);
    /// Shows what was drawn. Throws `DrawingFailed` when it could not.
    void End();

    /// Muted it draws nothing, and only says how large texts are: to find out how much room
    /// something takes before what is behind it is drawn. Returns whether it was.
    bool Mute(bool isMuted) { return std::exchange(isMuted_, isMuted); }
    bool IsMuted() const { return isMuted_; }
    /// How much of what is drawn from now on is seen; all of it at 1.
    void Fade(float part) { shown_ = part; }

    void Fill(const Rect& rect, Color color);
    void Round(const Rect& rect, float radius, Color color);
    void Outline(const Rect& rect, float radius, float width, Color color);
    void Line(Point from, Point to, float width, Color color);
    /// By way of the corner `by`.
    void Curve(Point from, Point by, Point to, float width, Color color);
    void Shape(const std::vector<Point>& points, Color color);
    /// A closed shape whose sides bend: each by way of its first point to its second.
    void Bent(Point first, const std::vector<std::pair<Point, Point>>& sides, Color color);
    /// A soft shadow under a panel.
    void Shadow(const Rect& rect, float radius, float reach);
    void Clip(const Rect& rect);
    void Unclip();

    void Text(std::wstring_view text, const Rect& rect, const TextStyle& style, Color color);
    void Text(std::string_view text, const Rect& rect, const TextStyle& style, Color color);
    /// How large it is, wrapped at `width` when the style wraps.
    Point Measure(std::string_view text, const TextStyle& style, float width = 10'000);

    ID2D1DeviceContext* Context() const { return context_.Get(); }
    IDWriteFactory2* Write() const { return write_.Get(); }
    ID2D1SolidColorBrush* Paint(Color color);

private:
    void Aim();
    IDWriteTextFormat* Format(const TextStyle& style);
    void Trace(Point first, bool isFilled, const std::function<void(ID2D1GeometrySink&)>& trace, const std::function<void(ID2D1Geometry*)>& draw);

    ComPtr<ID3D11Device> device_;
    ComPtr<IDWriteFactory2> write_;
    ComPtr<ID2D1Factory1> factory_;
    ComPtr<ID2D1DeviceContext> context_;
    ComPtr<IDXGISwapChain1> chain_;
    ComPtr<ID2D1SolidColorBrush> brush_;
    ComPtr<ID2D1Bitmap1> target_;
    std::map<TextStyle, ComPtr<IDWriteTextFormat>> formats_;
    /// The sizes of texts that were asked for: every picture asks for the same again.
    std::map<std::pair<TextStyle, float>, std::unordered_map<std::string, Point>> measured_;
    size_t measuredCount_ = 0;
    std::wstring families_[3];
    bool isMuted_ = false;
    float shown_ = 1;
};

/// The first of these that is installed, or the last.
std::wstring InstalledFont(IDWriteFactory2* write, const std::vector<std::wstring>& families);
extern const std::vector<std::wstring> kCodeFonts;

}
