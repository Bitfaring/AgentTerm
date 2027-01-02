#include "FileReader.h"

#include <windows.h>

#include <algorithm>

#include "Files.h"
#include "Programs.h"
#include "Text.h"

namespace agentterm {

namespace {

/// "//server/share/…", and devices of Windows' own, "//./…".
bool IsElsewhere(const std::string& path) { return path.starts_with("//"); }

bool IsIn(const std::string& path, const std::string& folder) {
    return path.size() > folder.size() && path[folder.size()] == '/' && SameIgnoringCase(std::string_view(path).substr(0, folder.size()), folder);
}

double Moment(FILETIME time) {
    constexpr uint64_t kTicks = 10'000'000, kFrom1601To1970 = 11'644'473'600;
    return double(uint64_t(time.dwHighDateTime) << 32 | time.dwLowDateTime) / double(kTicks) - double(kFrom1601To1970);
}

/// The file itself, where the path is a link to one or a short name.
std::string RealPath(HANDLE file, const std::string& path) {
    std::wstring real(32'768, L'\0');
    const DWORD length = GetFinalPathNameByHandleW(file, real.data(), DWORD(real.size()), FILE_NAME_NORMALIZED);
    // Some file systems do not tell.
    if (length == 0 || length >= real.size()) return path;
    real.resize(length);
    return ToUtf8(real);
}

FileRead Read(HANDLE file, const std::string& path) {
    const auto refuse = [&](std::string why) { return FileRead{path, std::nullopt, std::nullopt, std::move(why)}; };
    BY_HANDLE_FILE_INFORMATION about{};
    // What is no file on a disk has none.
    if (GetFileType(file) != FILE_TYPE_DISK) return refuse(file_words::kOtherKind);
    if (!GetFileInformationByHandle(file, &about)) return refuse(file_words::kNotReadable);
    if (about.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) return refuse(file_words::kIsFolder);
    const auto kind = ReadableKindOf(RealPath(file, path));
    if (!kind) return refuse(file_words::kOtherKind);
    const uint64_t size = uint64_t(about.nFileSizeHigh) << 32 | about.nFileSizeLow;
    const size_t most = MostOf(*kind);
    if (size > most) return refuse(file_words::TooLarge(size, most));
    // The same file, whatever has its name by now.
    const OwnedHandle opened(ReOpenFile(file, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, 0));
    if (!opened) return refuse(file_words::kNotReadable);
    Bytes data;
    // One more than it is to have: it may be growing.
    data.reserve(size_t(size) + 1);
    uint8_t piece[64 * 1024];
    DWORD count = 0;
    while (data.size() <= most) {
        if (!ReadFile(opened.Get(), piece, sizeof piece, &count, nullptr)) return refuse(file_words::kNotReadable);
        if (count == 0) return {path, std::move(data), Moment(about.ftLastWriteTime), std::nullopt};
        Append(data, ByteView(piece, count));
    }
    return refuse(file_words::kNotReadable);
}

}

FileRead ReadComputerFile(const std::string& written, const std::vector<std::string>& folders, const std::string& home) {
    std::vector<std::string> own = {home}, paths;
    own.insert(own.end(), folders.begin(), folders.end());
    for (const std::string& place : PlacesOf(written, folders, home)) paths.push_back(NormalizedPath(place));
    for (const std::string& path : paths) {
        if (IsElsewhere(path) && std::none_of(own.begin(), own.end(), [&](const std::string& folder) { return IsIn(path, folder); })) continue;
        // Only to look at it, which needs no right to read it: why it is not shown is said all the same.
        const OwnedHandle file(CreateFileW(ToPath(path).c_str(), FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr));
        if (file) return Read(file.Get(), path);
    }
    return {paths.empty() ? written : paths.front(), std::nullopt, std::nullopt, file_words::kNotFound};
}

}
