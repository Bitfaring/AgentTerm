#include "Files.h"

#include <windows.h>

#include <shlobj.h>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <sstream>

#include "Channel.h"
#include "Crypto.h"
#include "Text.h"

namespace agentterm {

namespace fs = std::filesystem;

std::optional<std::string> Variable(const char* name) {
    const std::wstring wide = ToWide(name);
    std::wstring value(GetEnvironmentVariableW(wide.c_str(), nullptr, 0), L'\0');
    if (value.empty()) return std::nullopt;
    value.resize(GetEnvironmentVariableW(wide.c_str(), value.data(), DWORD(value.size())));
    if (value.empty()) return std::nullopt;
    return ToUtf8(value);
}

static fs::path KnownFolder(const KNOWNFOLDERID& id) {
    wchar_t* path = nullptr;
    fs::path found;
    if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &path))) found = path;
    CoTaskMemFree(path);
    return found;
}

fs::path StateDirectory() {
    if (const auto given = Variable("AGENTTERM_STATE_DIR")) return ToPath(*given);
    return KnownFolder(FOLDERID_LocalAppData) / ToWide(channel::kAppName);
}

std::string HomeDirectory() {
    if (const auto given = Variable("AGENTTERM_HOME")) return NormalizedPath(*given);
    return NormalizedPath(FromPath(KnownFolder(FOLDERID_Profile)));
}

uint16_t LocalPort() {
    if (const auto given = Variable("AGENTTERM_PORT")) {
        const int port = std::atoi(given->c_str());
        if (port > 0 && port <= 65535) return uint16_t(port);
    }
    return channel::kDefaultPort;
}

fs::path ProgramDirectory() {
    std::wstring path(32'768, L'\0');
    path.resize(GetModuleFileNameW(nullptr, path.data(), DWORD(path.size())));
    return fs::path(path).parent_path();
}

std::string ComputerName() {
    DWORD length = 0;
    GetComputerNameExW(ComputerNamePhysicalDnsHostname, nullptr, &length);
    std::wstring name(length, L'\0');
    if (length == 0 || !GetComputerNameExW(ComputerNamePhysicalDnsHostname, name.data(), &length)) return "PC";
    name.resize(length);
    return ToUtf8(name);
}

std::optional<std::string> ReadText(const fs::path& file) {
    // Also while another program puts a new one in its place, which it is not kept from either.
    const HANDLE opened = CreateFileW(file.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (opened == INVALID_HANDLE_VALUE) return std::nullopt;
    std::string text;
    char piece[16 * 1024];
    DWORD count = 0;
    while (ReadFile(opened, piece, sizeof piece, &count, nullptr) && count > 0) text.append(piece, count);
    CloseHandle(opened);
    return text;
}

bool WriteText(const fs::path& file, std::string_view text) {
    std::error_code ignored;
    fs::create_directories(file.parent_path(), ignored);
    const fs::path fresh = file.native() + L".new";
    {
        std::ofstream out(fresh, std::ios::binary | std::ios::trunc);
        out.write(text.data(), std::streamsize(text.size()));
        out.close();
        if (!out) return false;
    }
    return MoveFileExW(fresh.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
}

bool WriteThroughLinks(const fs::path& file, std::string_view text) {
    std::error_code error;
    const fs::path real = fs::weakly_canonical(file, error);
    return WriteText(error ? file : real, text);
}

std::optional<fs::path> SetAside(const fs::path& file) {
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
    const fs::path aside = file.native() + L".unreadable-" + std::to_wstring(seconds);
    std::error_code error;
    fs::rename(file, aside, error);
    if (error) return std::nullopt;
    return aside;
}

std::string LocalToken() {
    const fs::path file = StateDirectory() / "token";
    for (int attempt = 0; attempt < 50; ++attempt) {
        if (const auto kept = ReadText(file))
            if (std::string token = Trim(*kept); token.size() >= 32) return token;
        std::error_code ignored;
        fs::create_directories(file.parent_path(), ignored);
        // The window and the host may look for it at the same moment: only one of them makes it.
        const HANDLE made = CreateFileW(file.c_str(), GENERIC_WRITE, 0, nullptr, attempt < 40 ? CREATE_NEW : CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (made == INVALID_HANDLE_VALUE) {
            Sleep(20);
            continue;
        }
        const std::string token = ToBase64Url(RandomBytes(32));
        DWORD written = 0;
        const bool isWritten = WriteFile(made, token.data(), DWORD(token.size()), &written, nullptr) && written == token.size();
        CloseHandle(made);
        if (isWritten) return token;
    }
    throw std::runtime_error("The host's token could not be read or made in " + FromPath(file.parent_path()));
}

fs::path ToPath(std::string_view text) {
    return fs::path(ToWide(text)).make_preferred();
}

std::string FromPath(const fs::path& path) {
    return ToUtf8(path.generic_wstring());
}

std::string NormalizedPath(std::string_view text) {
    std::wstring given = ToWide(text);
    std::replace(given.begin(), given.end(), L'/', L'\\');
    // A drive alone is its root, not the folder last used on it.
    if (given.size() == 2 && given[1] == L':') given += L'\\';
    std::wstring full(GetFullPathNameW(given.c_str(), 0, nullptr, nullptr), L'\0');
    if (full.empty()) return std::string(text);
    full.resize(GetFullPathNameW(given.c_str(), DWORD(full.size()), full.data(), nullptr));
    std::replace(full.begin(), full.end(), L'\\', L'/');
    if (full.size() >= 2 && full[1] == L':') full[0] = wchar_t(towupper(full[0]));
    while (full.size() > 3 && full.back() == L'/') full.pop_back();
    return ToUtf8(full);
}

std::string LastPart(std::string_view path) {
    while (path.size() > 1 && path.back() == '/') path.remove_suffix(1);
    const size_t slash = path.rfind('/');
    return std::string(slash == std::string_view::npos || slash + 1 == path.size() ? path : path.substr(slash + 1));
}

std::string ShortPath(std::string_view path, std::string_view home) {
    if (path == home) return "~";
    if (!home.empty() && path.size() > home.size() && path.starts_with(home) && path[home.size()] == '/') return "~" + std::string(path.substr(home.size()));
    return std::string(path);
}

bool IsFolder(std::string_view path) {
    const DWORD attributes = GetFileAttributesW(ToPath(path).c_str());
    return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

std::string QuotedPath(const std::string& path) {
    const auto isPlain = [](char character) { return std::isalnum(uint8_t(character)) || std::string_view("/\\._-+%:").find(character) != std::string_view::npos; };
    if (std::all_of(path.begin(), path.end(), isPlain)) return path;
    bool isRead = path.find_first_of("$`") != std::string::npos;
    // PowerShell takes the quotes of printed text for its own.
    for (const char* quote : {"\u201C", "\u201D", "\u201E"}) isRead = isRead || path.find(quote) != std::string::npos;
    if (!isRead) return "\"" + path + "\"";
    std::string kept = path;
    for (const std::string quote : {"'", "\u2018", "\u2019", "\u201A", "\u201B"}) kept = ReplaceAll(kept, quote, quote + quote);
    return "'" + kept + "'";
}

}
