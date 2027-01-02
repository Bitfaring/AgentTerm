#include "Text.h"

#include <windows.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <ctime>

namespace agentterm {

std::wstring ToWide(std::string_view text) {
    if (text.empty()) return {};
    const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0);
    std::wstring out(size_t(length), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text.data(), int(text.size()), out.data(), length);
    return out;
}

std::string ToUtf8(std::wstring_view text) {
    if (text.empty()) return {};
    const int length = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size_t(length), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), length, nullptr, nullptr);
    return out;
}

std::string ToHex(ByteView bytes) {
    constexpr char kDigits[] = "0123456789abcdef";
    std::string out;
    out.reserve(bytes.size() * 2);
    for (const uint8_t byte : bytes) {
        out += kDigits[byte >> 4];
        out += kDigits[byte & 15];
    }
    return out;
}

static int HexDigit(char character) {
    if (character >= '0' && character <= '9') return character - '0';
    if (character >= 'a' && character <= 'f') return character - 'a' + 10;
    if (character >= 'A' && character <= 'F') return character - 'A' + 10;
    return -1;
}

std::optional<Bytes> FromHex(std::string_view text) {
    if (text.size() % 2 != 0) return std::nullopt;
    Bytes out;
    for (size_t i = 0; i < text.size(); i += 2) {
        const int high = HexDigit(text[i]), low = HexDigit(text[i + 1]);
        if (high < 0 || low < 0) return std::nullopt;
        out.push_back(uint8_t(high << 4 | low));
    }
    return out;
}

static std::string Base64(ByteView bytes, const char* last, bool pads) {
    std::string alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    alphabet += last;
    std::string out;
    out.reserve(bytes.size() / 3 * 4 + 4);
    for (size_t i = 0; i < bytes.size(); i += 3) {
        const size_t count = std::min<size_t>(3, bytes.size() - i);
        uint32_t group = 0;
        for (size_t k = 0; k < 3; ++k) group = group << 8 | (k < count ? bytes[i + k] : 0u);
        for (size_t k = 0; k < 4; ++k) {
            if (k <= count)
                out += alphabet[group >> (18 - 6 * k) & 63];
            else if (pads)
                out += '=';
        }
    }
    return out;
}

std::string ToBase64(ByteView bytes) {
    return Base64(bytes, "+/", true);
}

std::optional<Bytes> FromBase64(std::string_view text) {
    // By a table: a picture has millions of letters.
    static const auto kValues = [] {
        std::array<uint8_t, 256> values;
        values.fill(0xFF);
        uint8_t value = 0;
        for (const char letter : std::string_view("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")) values[uint8_t(letter)] = value++;
        return values;
    }();
    if (text.size() % 4 != 0) return std::nullopt;
    while (text.ends_with('=')) text.remove_suffix(1);
    Bytes out;
    out.reserve(text.size() / 4 * 3 + 3);
    uint32_t bits = 0;
    int count = 0;
    for (const char character : text) {
        const uint8_t value = kValues[uint8_t(character)];
        if (value == 0xFF) return std::nullopt;
        bits = bits << 6 | value;
        count += 6;
        if (count < 8) continue;
        count -= 8;
        out.push_back(uint8_t(bits >> count));
    }
    return out;
}

std::string ToBase64Url(ByteView bytes) {
    return Base64(bytes, "-_", false);
}

std::string UrlEncode(std::string_view text) {
    std::string out;
    for (const char character : text) {
        const auto byte = uint8_t(character);
        if (byte < 0x80 && (std::isalnum(byte) || std::string_view("-._~").find(character) != std::string_view::npos)) {
            out += character;
        } else {
            out += '%';
            const std::string hex = ToHex(ByteView(&byte, 1));
            out += char(std::toupper(hex[0]));
            out += char(std::toupper(hex[1]));
        }
    }
    return out;
}

std::string UrlDecode(std::string_view text) {
    std::string out;
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '%' && i + 2 < text.size() && HexDigit(text[i + 1]) >= 0 && HexDigit(text[i + 2]) >= 0) {
            out += char(HexDigit(text[i + 1]) << 4 | HexDigit(text[i + 2]));
            i += 2;
        } else {
            out += text[i];
        }
    }
    return out;
}

std::string Trim(std::string_view text) {
    constexpr std::string_view kBlank = " \t\r\n\v\f";
    const size_t first = text.find_first_not_of(kBlank);
    if (first == std::string_view::npos) return {};
    return std::string(text.substr(first, text.find_last_not_of(kBlank) - first + 1));
}

std::vector<std::string> Split(std::string_view text, char separator) {
    std::vector<std::string> parts;
    size_t start = 0;
    while (true) {
        const size_t end = text.find(separator, start);
        parts.emplace_back(text.substr(start, end == std::string_view::npos ? end : end - start));
        if (end == std::string_view::npos) return parts;
        start = end + 1;
    }
}

std::string ToLower(std::string_view text) {
    std::string out(text);
    for (char& character : out)
        if (character >= 'A' && character <= 'Z') character = char(character + 32);
    return out;
}

std::string Prefix(std::string_view text, size_t characters) {
    size_t end = 0;
    while (end < text.size() && characters > 0) {
        ++end;
        while (end < text.size() && (uint8_t(text[end]) & 0xC0) == 0x80) ++end;
        --characters;
    }
    return std::string(text.substr(0, end));
}

std::string Suffix(std::string_view text, size_t characters) {
    size_t at = text.size(), count = 0;
    while (at > 0 && count < characters) {
        --at;
        if ((uint8_t(text[at]) & 0xC0) != 0x80) ++count;
    }
    return std::string(text.substr(at));
}

size_t Length(std::string_view text) {
    return size_t(std::count_if(text.begin(), text.end(), [](char byte) { return (uint8_t(byte) & 0xC0) != 0x80; }));
}

bool SameIgnoringCase(std::string_view a, std::string_view b) {
    const std::wstring x = ToWide(a), y = ToWide(b);
    return CompareStringOrdinal(x.data(), int(x.size()), y.data(), int(y.size()), TRUE) == CSTR_EQUAL;
}

std::string WithoutSpaces(std::string_view text) {
    std::string bare;
    ForEachCharacter(text, [&](uint32_t character, std::string_view bytes) {
        const bool isSpace = character == 0x20 || (character >= 0x09 && character <= 0x0D) || character == 0x85 || character == 0xA0 || character == 0x1680 || (character >= 0x2000 && character <= 0x200A) || character == 0x2028 ||
            character == 0x2029 || character == 0x202F || character == 0x205F || character == 0x3000;
        if (!isSpace) bare += bytes;
    });
    return bare;
}

std::string Capitalized(std::string text) {
    if (!text.empty() && text[0] >= 'a' && text[0] <= 'z') text[0] = char(text[0] - 'a' + 'A');
    return text;
}

std::string ReplaceAll(std::string text, std::string_view from, std::string_view to) {
    for (size_t at = 0; (at = text.find(from, at)) != std::string::npos; at += to.size())
        text.replace(at, from.size(), to);
    return text;
}

std::string ClockTime(double at) {
    const time_t moment = time_t(at);
    tm parts{};
    localtime_s(&parts, &moment);
    SYSTEMTIME time{};
    time.wHour = WORD(parts.tm_hour), time.wMinute = WORD(parts.tm_min);
    wchar_t text[64];
    if (!GetTimeFormatEx(LOCALE_NAME_USER_DEFAULT, TIME_NOSECONDS, &time, nullptr, text, int(std::size(text)))) return {};
    return ToUtf8(text);
}

std::optional<double> DateIn(const std::string& text) {
    std::tm day{};
    double seconds = 0;
    int length = 0;
    if (sscanf_s(text.c_str(), "%4d-%2d-%2dT%2d:%2d:%lf%n", &day.tm_year, &day.tm_mon, &day.tm_mday, &day.tm_hour, &day.tm_min, &seconds, &length) != 6) return std::nullopt;
    day.tm_year -= 1900, day.tm_mon -= 1;
    const std::string zone = text.substr(size_t(length));
    int hours = 0, minutes = 0;
    if (zone != "Z" && sscanf_s(zone.c_str(), "%3d:%2d", &hours, &minutes) != 2) return std::nullopt;
    const int64_t began = _mkgmtime64(&day);
    if (began < 0) return std::nullopt;
    return double(began) + seconds - (hours * 60 + (zone.starts_with('-') ? -minutes : minutes)) * 60;
}

}
