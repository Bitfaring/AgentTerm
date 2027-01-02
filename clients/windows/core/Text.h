#pragma once
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "Bytes.h"

namespace agentterm {

std::wstring ToWide(std::string_view text);
std::string ToUtf8(std::wstring_view text);

std::string ToHex(ByteView bytes);
std::optional<Bytes> FromHex(std::string_view text);
std::string ToBase64(ByteView bytes);
std::optional<Bytes> FromBase64(std::string_view text);
/// Without padding, and safe in a link.
std::string ToBase64Url(ByteView bytes);

std::string UrlEncode(std::string_view text);
std::string UrlDecode(std::string_view text);

std::string Trim(std::string_view text);
std::vector<std::string> Split(std::string_view text, char separator);
std::string ToLower(std::string_view text);
/// The first characters of a text, never half of one.
std::string Prefix(std::string_view text, size_t characters);
/// The last ones.
std::string Suffix(std::string_view text, size_t characters);
/// How many characters a text has.
size_t Length(std::string_view text);
/// The same for ASCII whatever their case, as Windows compares paths and variables.
bool SameIgnoringCase(std::string_view a, std::string_view b);
/// Without spaces and line ends, which a terminal's width decides.
std::string WithoutSpaces(std::string_view text);
/// With a capital at its beginning, for words in ASCII.
std::string Capitalized(std::string text);
std::string ReplaceAll(std::string text, std::string_view from, std::string_view to);

/// "14:05", or "2:05 PM": as the user has Windows write it.
std::string ClockTime(double at);
/// Seconds since 1970 of "2026-11-20T01:02:03.123Z", or with "+07:00" at its end.
std::optional<double> DateIn(const std::string& text);

/// Each character of a text by its number.
template <typename Each>
void ForEachCharacter(std::string_view text, Each each) {
    for (size_t at = 0; at < text.size();) {
        const uint8_t first = uint8_t(text[at]);
        const size_t length = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4;
        uint32_t character = length == 1 ? first : first & (0x7F >> length);
        for (size_t next = 1; next < length && at + next < text.size(); ++next) character = character << 6 | (uint8_t(text[at + next]) & 0x3F);
        each(character, text.substr(at, length));
        at += length;
    }
}

}
