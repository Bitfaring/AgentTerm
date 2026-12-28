#pragma once
#include <cstdint>

namespace agentterm {

struct Color {
    uint8_t red = 0, green = 0, blue = 0, alpha = 255;

    static constexpr Color Rgb(uint32_t value) { return {uint8_t(value >> 16), uint8_t(value >> 8), uint8_t(value), 255}; }
    static constexpr Color Argb(uint32_t value) { return {uint8_t(value >> 16), uint8_t(value >> 8), uint8_t(value), uint8_t(value >> 24)}; }
    /// So much of white over what is under it.
    static constexpr Color White(float part) { return {255, 255, 255, uint8_t(255 * part + 0.5f)}; }
    constexpr Color Faded(float part) const { return {red, green, blue, uint8_t(float(alpha) * part + 0.5f)}; }
    constexpr bool operator==(const Color&) const = default;
};

/// The window's colors: those of the Mac app (`Theme` and `TerminalStyle` there), which is dark
/// whatever the system is.
namespace theme {
inline constexpr Color kTerminal = Color::Rgb(0x131419);
inline constexpr Color kTerminalText = Color::Rgb(0xDBDEE6);
inline constexpr Color kCursor = Color::Rgb(0xDBDEE6);
inline constexpr Color kSelection = Color::Rgb(0x3A4A6B);
inline constexpr Color kFound = Color::Rgb(0x5C5226);
/// The title bar, as macOS makes one.
inline constexpr Color kBar = Color::Rgb(0x393839);
inline constexpr Color kPlaces = Color::Rgb(0x131419);
inline constexpr Color kPanel = Color::Rgb(0x191A20);
inline constexpr Color kRaised = Color::White(0.06f);
inline constexpr Color kHairline = Color::White(0.08f);
inline constexpr Color kChosen = Color::White(0.11f);
inline constexpr Color kChosenTab = Color::White(0.12f);
inline constexpr Color kHover = Color::White(0.05f);
/// Between two parts of the window, with its edges and its grip.
inline constexpr Color kGutter = Color::Rgb(0x2B2B2B);
/// What comes in front of the window: questions, menus, pairing.
inline constexpr Color kSheet = Color::Rgb(0x26272D);
inline constexpr Color kSheetEdge = Color::Rgb(0x3A3B42);
inline constexpr Color kField = Color::Rgb(0x1C1D22);
inline constexpr Color kText = Color::Rgb(0xE4E4E6);
inline constexpr Color kDim = Color::Rgb(0x9C9CA3);
inline constexpr Color kFaint = Color::Rgb(0x65666E);
/// The system's own on a Mac.
inline constexpr Color kAccent = Color::Rgb(0x3478F6);
inline constexpr Color kMain = Color::Rgb(0x5B7AD8);
inline constexpr Color kAway = Color::Rgb(0xE5801F);
inline constexpr Color kDestructive = Color::Rgb(0xD6484B);
inline constexpr Color kBlue = Color::Rgb(0x3B8CFF);
inline constexpr Color kOrange = Color::Rgb(0xFF9F0A);
inline constexpr Color kGreen = Color::Rgb(0x69D168);
inline constexpr Color kRed = Color::Rgb(0xF57378);
inline constexpr Color kAmber = Color::Rgb(0xF2B859);
inline constexpr Color kYellow = Color::Rgb(0xF5C945);
inline constexpr Color kMeter = Color::Rgb(0x739EFA);
inline constexpr Color kClaude = Color::Rgb(0xDE875C);
inline constexpr Color kCodex = Color::Rgb(0x66C7B8);
inline constexpr Color kAntigravity = Color::Rgb(0x739EFA);
inline constexpr Color kCopilot = Color::Rgb(0xB88FF5);
inline constexpr Color kShell = Color::White(0.55f);
inline constexpr Color kShade = Color::Argb(0x73000000);
/// Windows' own, under the pointer on the button that closes a window.
inline constexpr Color kClose = Color::Rgb(0xC42B1C);
/// The sixteen that programs name, as the other apps' terminals have them.
inline constexpr uint32_t kPalette[16] = {0x000000, 0xC23621, 0x25BC24, 0xADAD27, 0x492EE1, 0xD338D3, 0x33BBC8, 0xCBCCCD, 0x818383, 0xFC391F, 0x31E722, 0xEAEC23, 0x5833FF, 0xF935F8, 0x14F0F0, 0xE9EBEB};
}

}
