#include "ComputerFiles.h"

#include <algorithm>
#include <array>

#include "Text.h"

namespace agentterm {

void to_json(Json& json, const FileRead& value) {
    json = {{"path", value.path}};
    if (value.data) json["data"] = ToBase64(*value.data);
    SetOptional(json, "modifiedAt", value.modifiedAt);
    SetOptional(json, "problem", value.problem);
}

std::optional<ReadableKind> ReadableKindOf(std::string_view path) {
    const std::string_view name = path.substr(path.find_last_of("/\\") + 1);
    const size_t dot = name.rfind('.');
    // ".md" is a name without an ending.
    if (dot == std::string_view::npos || dot == 0) return std::nullopt;
    const std::string ending = ToLower(name.substr(dot + 1));
    if (ending == "md" || ending == "markdown") return ReadableKind::Markdown;
    for (const char* picture : {"png", "jpg", "jpeg", "gif", "webp", "heic", "svg"})
        if (ending == picture) return ReadableKind::Picture;
    return std::nullopt;
}

size_t MostOf(ReadableKind kind) {
    return (kind == ReadableKind::Markdown ? 2 : 20) * 1024 * 1024;
}

static bool HasDrive(std::string_view path) {
    return path.size() >= 2 && path[1] == ':' && ((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z'));
}

std::vector<std::string> PlacesOf(std::string written, const std::vector<std::string>& folders, const std::string& home) {
    std::replace(written.begin(), written.end(), '\\', '/');
    // "/C:/Users/me" is what an app makes of "file:///C:/Users/me".
    if (written.starts_with('/') && HasDrive(std::string_view(written).substr(1))) written.erase(0, 1);
    if (written == "~" || written.starts_with("~/")) return {home + written.substr(1)};
    if (HasDrive(written) || written.starts_with("//")) return {written};
    std::vector<std::string> places;
    for (const std::string& folder : folders) {
        // From the root, which is that of the folder's drive.
        if (!written.starts_with('/')) places.push_back(folder + "/" + written);
        else if (HasDrive(folder)) places.push_back(folder.substr(0, 2) + written);
    }
    return places;
}

std::optional<std::string> sent_picture::EndingOf(ByteView data) {
    constexpr std::array<uint8_t, 3> kJpeg = {0xFF, 0xD8, 0xFF};
    constexpr std::array<uint8_t, 8> kPng = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
    const auto begins = [&](ByteView sign) { return data.size() >= sign.size() && std::equal(sign.begin(), sign.end(), data.begin()); };
    if (begins(kJpeg)) return "jpg";
    if (begins(kPng)) return "png";
    return std::nullopt;
}

std::string SizeWords(uint64_t bytes) {
    if (bytes == 0) return "Zero KB";
    if (bytes < 1000) return std::to_string(bytes) + (bytes == 1 ? " byte" : " bytes");
    struct Unit {
        const char* name;
        uint64_t size;
        /// One digit after the point is one of ten, two are one of a hundred.
        uint64_t parts;
    };
    constexpr Unit kUnits[] = {{" KB", 1'000, 1}, {" MB", 1'000'000, 10}, {" GB", 1'000'000'000, 100}, {" TB", 1'000'000'000'000, 100}};
    const Unit* unit = kUnits;
    const auto rounded = [&] {
        const uint64_t part = unit->size / unit->parts;
        return bytes / part + (bytes % part >= part / 2 ? 1 : 0);
    };
    // "999,999 bytes" is 1 MB and not 1000 KB.
    while (unit != std::end(kUnits) - 1 && rounded() >= 1000 * unit->parts) ++unit;
    const uint64_t count = rounded();
    std::string digits = unit->parts == 1 ? "" : std::to_string(unit->parts + count % unit->parts).substr(1);
    while (digits.ends_with('0')) digits.pop_back();
    return std::to_string(count / unit->parts) + (digits.empty() ? "" : "." + digits) + unit->name;
}

std::string file_words::TooLarge(uint64_t bytes, size_t most) {
    return "The file is " + SizeWords(bytes) + ". Up to " + SizeWords(most) + " is shown here.";
}

std::string file_words::PictureTooLarge(size_t bytes) {
    return "The picture is " + SizeWords(bytes) + ". Up to " + SizeWords(sent_picture::kMost) + " can be sent.";
}

std::string file_words::NotKept(const std::string& reason) {
    return "The computer could not keep the picture: " + reason;
}

std::string web_words::NothingListens(int64_t port, const std::string& computer) {
    return "Nothing answers on port " + std::to_string(port) + " of " + computer + ". Is the server running?";
}

}
