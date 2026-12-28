#pragma once
#include <cstdint>

namespace agentterm {

struct Color {
    uint8_t red = 0, green = 0, blue = 0, alpha = 255;

    static constexpr Color Rgb(uint32_t value) { return {uint8_t(value >> 16), uint8_t(value >> 8), uint8_t(value), 255}; }
    static constexpr Color Argb(uint32_t value) { return {uint8_t(value >> 16), uint8_t(value >> 8), uint8_t(value), uint8_t(value >> 24)}; }
    constexpr Color Faded(float part) const { return {red, green, blue, uint8_t(float(alpha) * part + 0.5f)}; }
    constexpr bool operator==(const Color&) const = default;
};

/// The window's colors: those of the Mac app, which is dark whatever the system is.
namespace theme {
inline constexpr Color kTerminal = Color::Rgb(0x14161D);
inline constexpr Color kTerminalText = Color::Rgb(0xDFE2EA);
inline constexpr Color kSelection = Color::Rgb(0x34466B);
inline constexpr Color kFound = Color::Rgb(0x5C5226);
inline constexpr Color kCursor = Color::Rgb(0x85AFFA);
inline constexpr Color kBar = Color::Rgb(0x262932);
inline constexpr Color kPlaces = Color::Rgb(0x13141A);
inline constexpr Color kChrome = Color::Rgb(0x1A1C23);
inline constexpr Color kRaised = Color::Argb(0x1CFFFFFF);
inline constexpr Color kMain = Color::Rgb(0x4A74DA);
inline constexpr Color kAway = Color::Rgb(0xD0701A);
inline constexpr Color kPanel = Color::Rgb(0x252834);
inline constexpr Color kField = Color::Rgb(0x14161D);
inline constexpr Color kEdge = Color::Rgb(0x2E3240);
inline constexpr Color kHover = Color::Argb(0x14FFFFFF);
inline constexpr Color kChosen = Color::Argb(0x1F85AFFA);
inline constexpr Color kText = Color::Rgb(0xE6E8F0);
inline constexpr Color kDim = Color::Rgb(0x969BAD);
inline constexpr Color kFaint = Color::Rgb(0x6B7082);
inline constexpr Color kBlue = Color::Rgb(0x85AFFA);
inline constexpr Color kOrange = Color::Rgb(0xE59A70);
inline constexpr Color kGreen = Color::Rgb(0x78D1C4);
inline constexpr Color kRed = Color::Rgb(0xF07178);
inline constexpr Color kDestructive = Color::Rgb(0xC5444D);
inline constexpr Color kYellow = Color::Rgb(0xE8C547);
inline constexpr Color kPurple = Color::Rgb(0xC5A5F7);
inline constexpr Color kShade = Color::Argb(0x8C0A0B10);
/// Windows' own, under the pointer on the button that closes a window.
inline constexpr Color kClose = Color::Rgb(0xC42B1C);
}

}
