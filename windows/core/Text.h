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
std::string ReplaceAll(std::string text, std::string_view from, std::string_view to);

}
