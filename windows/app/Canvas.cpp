#include "Canvas.h"

#include <cmath>

#include "Text.h"

namespace agentterm {

const std::vector<std::wstring> kCodeFonts = {L"Cascadia Mono", L"Cascadia Code", L"Consolas", L"Courier New"};

namespace {

D2D1_COLOR_F Native(Color color) {
    return {color.red / 255.0f, color.green / 255.0f, color.blue / 255.0f, color.alpha / 255.0f};
}
D2D1_RECT_F Native(const Rect& rect) { return {rect.x, rect.y, rect.Right(), rect.Bottom()}; }
D2D1_POINT_2F Native(Point point) { return {point.x, point.y}; }

ComPtr<ID3D11Device> MakeDevice() {
    ComPtr<ID3D11Device> device;
    HRESULT result = E_FAIL;
    // Drawn by the processor where there is no card, as in a remote desktop.
    for (const D3D_DRIVER_TYPE kind : {D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP}) {
        result = D3D11CreateDevice(nullptr, kind, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &device, nullptr, nullptr);
        if (SUCCEEDED(result)) break;
    }
    Check(result);
    return device;
}

}

std::wstring InstalledFont(IDWriteFactory2* write, const std::vector<std::wstring>& families) {
    ComPtr<IDWriteFontCollection> fonts;
    Check(write->GetSystemFontCollection(&fonts));
    for (const std::wstring& family : families) {
        UINT32 index = 0;
        BOOL exists = FALSE;
        if (SUCCEEDED(fonts->FindFamilyName(family.c_str(), &index, &exists)) && exists) return family;
    }
    return families.back();
}

Canvas::Canvas(HWND window) : device_(MakeDevice()) {
    RECT area{};
    GetClientRect(window, &area);
    ComPtr<IDXGIDevice1> dxgi;
    Check(device_.As(&dxgi));
    // A frame is shown as soon as it can be: what is typed is waited for.
    Check(dxgi->SetMaximumFrameLatency(1));
    ComPtr<IDXGIAdapter> adapter;
    Check(dxgi->GetAdapter(&adapter));
    ComPtr<IDXGIFactory2> maker;
    Check(adapter->GetParent(IID_PPV_ARGS(&maker)));
    DXGI_SWAP_CHAIN_DESC1 about{};
    about.Width = std::max(1L, area.right);
    about.Height = std::max(1L, area.bottom);
    about.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    about.SampleDesc.Count = 1;
    about.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    about.BufferCount = 2;
    about.Scaling = DXGI_SCALING_NONE;
    about.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    about.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    Check(maker->CreateSwapChainForHwnd(device_.Get(), window, &about, nullptr, nullptr, &chain_));
    maker->MakeWindowAssociation(window, DXGI_MWA_NO_ALT_ENTER);

    Check(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory_.GetAddressOf()));
    ComPtr<ID2D1Device> drawing;
    Check(factory_->CreateDevice(dxgi.Get(), &drawing));
    Check(drawing->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &context_));
    Check(context_->CreateSolidColorBrush(Native(Color()), &brush_));
    Check(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory2), &write_));
    families_[0] = InstalledFont(write_.Get(), {L"Segoe UI Variable Text", L"Segoe UI"});
    families_[1] = InstalledFont(write_.Get(), {L"Segoe Fluent Icons", L"Segoe MDL2 Assets"});
    families_[2] = InstalledFont(write_.Get(), kCodeFonts);
    Aim();
}

Canvas::~Canvas() {
    if (context_) context_->SetTarget(nullptr);
    target_.Reset();
    // The window's next canvas cannot have its own chain while this one's is still held.
    ComPtr<ID3D11DeviceContext> immediate;
    if (device_) device_->GetImmediateContext(&immediate);
    context_.Reset();
    brush_.Reset();
    chain_.Reset();
    if (immediate) {
        immediate->ClearState();
        immediate->Flush();
    }
}

void Canvas::Aim() {
    ComPtr<IDXGISurface> surface;
    Check(chain_->GetBuffer(0, IID_PPV_ARGS(&surface)));
    D2D1_BITMAP_PROPERTIES1 properties{};
    properties.pixelFormat = {DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE};
    properties.dpiX = properties.dpiY = 96;
    properties.bitmapOptions = D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW;
    Check(context_->CreateBitmapFromDxgiSurface(surface.Get(), &properties, &target_));
    context_->SetTarget(target_.Get());
}

void Canvas::Resize(UINT width, UINT height) {
    // The buffers may change only when nothing holds one.
    context_->SetTarget(nullptr);
    target_.Reset();
    Check(chain_->ResizeBuffers(0, std::max(1u, width), std::max(1u, height), DXGI_FORMAT_UNKNOWN, 0));
    Aim();
}

void Canvas::Begin(Color background) {
    isMuted_ = false;
    context_->BeginDraw();
    context_->Clear(Native(background));
}

void Canvas::End() {
    Check(context_->EndDraw());
    Check(chain_->Present(1, 0));
}

ID2D1SolidColorBrush* Canvas::Paint(Color color) {
    brush_->SetColor(Native(shown_ < 1 ? color.Faded(shown_) : color));
    return brush_.Get();
}

void Canvas::Fill(const Rect& rect, Color color) {
    if (!isMuted_) context_->FillRectangle(Native(rect), Paint(color));
}

void Canvas::Round(const Rect& rect, float radius, Color color) {
    if (!isMuted_) context_->FillRoundedRectangle({Native(rect), radius, radius}, Paint(color));
}

void Canvas::Outline(const Rect& rect, float radius, float width, Color color) {
    if (!isMuted_) context_->DrawRoundedRectangle({Native(rect.Inset(width / 2)), radius, radius}, Paint(color), width);
}

void Canvas::Line(Point from, Point to, float width, Color color) {
    if (!isMuted_) context_->DrawLine(Native(from), Native(to), Paint(color), width);
}

void Canvas::Trace(Point first, bool isFilled, const std::function<void(ID2D1GeometrySink&)>& trace, const std::function<void(ID2D1Geometry*)>& draw) {
    if (isMuted_) return;
    ComPtr<ID2D1PathGeometry> shape;
    ComPtr<ID2D1GeometrySink> pen;
    Check(factory_->CreatePathGeometry(&shape));
    Check(shape->Open(&pen));
    pen->BeginFigure(Native(first), isFilled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
    trace(*pen.Get());
    pen->EndFigure(isFilled ? D2D1_FIGURE_END_CLOSED : D2D1_FIGURE_END_OPEN);
    Check(pen->Close());
    draw(shape.Get());
}

void Canvas::Curve(Point from, Point by, Point to, float width, Color color) {
    Trace(
        from, false, [&](ID2D1GeometrySink& pen) { pen.AddQuadraticBezier({Native(by), Native(to)}); },
        [&](ID2D1Geometry* shape) { context_->DrawGeometry(shape, Paint(color), width); });
}

void Canvas::Shape(const std::vector<Point>& points, Color color) {
    if (points.empty()) return;
    Trace(
        points[0], true,
        [&](ID2D1GeometrySink& pen) {
            for (size_t index = 1; index < points.size(); ++index) pen.AddLine(Native(points[index]));
        },
        [&](ID2D1Geometry* shape) { context_->FillGeometry(shape, Paint(color)); });
}

void Canvas::Bent(Point first, const std::vector<std::pair<Point, Point>>& sides, Color color) {
    Trace(
        first, true,
        [&](ID2D1GeometrySink& pen) {
            for (const auto& [by, end] : sides) pen.AddQuadraticBezier({Native(by), Native(end)});
        },
        [&](ID2D1Geometry* shape) { context_->FillGeometry(shape, Paint(color)); });
}

void Canvas::Shadow(const Rect& rect, float radius, float reach) {
    constexpr int kSteps = 12;
    for (int step = 0; step < kSteps; ++step) {
        const float out = reach * float(step + 1) / kSteps;
        const Rect ring{rect.x - out, rect.y - out + reach / 4, rect.w + out * 2, rect.h + out * 2};
        Round(ring, radius + out, Color::Argb(0x0A000000));
    }
}

void Canvas::Clip(const Rect& rect) {
    if (!isMuted_) context_->PushAxisAlignedClip(Native(rect), D2D1_ANTIALIAS_MODE_ALIASED);
}

void Canvas::Unclip() {
    if (!isMuted_) context_->PopAxisAlignedClip();
}

void Canvas::Text(std::wstring_view text, const Rect& rect, const TextStyle& style, Color color) {
    if (isMuted_ || rect.w <= 0 || rect.h <= 0) return;
    // Icons have few and thin lines: a color of their own on each edge would show.
    const bool isIcon = style.family == TextStyle::Family::Icon;
    if (isIcon) context_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    context_->DrawText(text.data(), UINT32(text.size()), Format(style), Native(rect), Paint(color), D2D1_DRAW_TEXT_OPTIONS_CLIP | D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
    if (isIcon) context_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_DEFAULT);
}

void Canvas::Text(std::string_view text, const Rect& rect, const TextStyle& style, Color color) { Text(std::wstring_view(ToWide(text)), rect, style, color); }

Point Canvas::Measure(std::string_view text, const TextStyle& style, float width) {
    constexpr size_t kMostMeasured = 5000;
    if (measuredCount_ >= kMostMeasured) measured_.clear(), measuredCount_ = 0;
    const auto [place, isNew] = measured_[{style, width}].try_emplace(std::string(text));
    if (!isNew) return place->second;
    ++measuredCount_;
    const std::wstring wide = ToWide(text);
    ComPtr<IDWriteTextLayout> layout;
    Check(write_->CreateTextLayout(wide.data(), UINT32(wide.size()), Format(style), width, 10'000, &layout));
    DWRITE_TEXT_METRICS metrics{};
    Check(layout->GetMetrics(&metrics));
    return place->second = {std::ceil(metrics.widthIncludingTrailingWhitespace), std::ceil(metrics.height)};
}

IDWriteTextFormat* Canvas::Format(const TextStyle& style) {
    ComPtr<IDWriteTextFormat>& format = formats_[style];
    if (format) return format.Get();
    constexpr DWRITE_FONT_WEIGHT kWeights[] = {DWRITE_FONT_WEIGHT_LIGHT, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_WEIGHT_MEDIUM, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    const DWRITE_FONT_WEIGHT weight = kWeights[size_t(style.weight)];
    Check(write_->CreateTextFormat(families_[size_t(style.family)].c_str(), nullptr, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, style.size, L"en-us", &format));
    format->SetTextAlignment(style.align == Align::Start ? DWRITE_TEXT_ALIGNMENT_LEADING : style.align == Align::Middle ? DWRITE_TEXT_ALIGNMENT_CENTER : DWRITE_TEXT_ALIGNMENT_TRAILING);
    if (style.wraps) {
        format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
    } else {
        format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        ComPtr<IDWriteInlineObject> sign;
        const DWRITE_TRIMMING trimming{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
        if (SUCCEEDED(write_->CreateEllipsisTrimmingSign(format.Get(), &sign))) format->SetTrimming(&trimming, sign.Get());
    }
    return format.Get();
}

}
