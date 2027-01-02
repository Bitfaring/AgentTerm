#include "Pictures.h"

#include <windows.h>

#include <aclapi.h>
#include <sddl.h>
#include <shlobj.h>

#include <charconv>
#include <vector>

#include "Channel.h"
#include "ComputerFiles.h"
#include "Crypto.h"
#include "Files.h"
#include "Programs.h"
#include "Text.h"
#include "WebSocket.h"

namespace agentterm {

namespace fs = std::filesystem;

namespace {

bool HasSpace(const fs::path& path) { return path.wstring().find(L' ') != std::wstring::npos; }

fs::path FolderIn(const fs::path& state) {
    if (!HasSpace(state)) return state / L"pictures";
    wchar_t brief[MAX_PATH * 4];
    const DWORD length = GetShortPathNameW(state.c_str(), brief, DWORD(std::size(brief)));
    if (length > 0 && length < std::size(brief) && !HasSpace(brief)) return fs::path(brief) / L"pictures";
    wchar_t* shared = nullptr;
    fs::path apart;
    // Named by the folder it stands for: each user, each build and each test has its own.
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_ProgramData, 0, nullptr, &shared)))
        apart = fs::path(shared) / ToWide(std::string(channel::kSetupName) + "-pictures-" + ToHex(Sha256(AsBytes(FromPath(state)))).substr(0, 12));
    CoTaskMemFree(shared);
    return apart.empty() || HasSpace(apart) ? state / L"pictures" : apart;
}

/// What is freed with LocalFree.
template <typename Pointer>
struct LocalMemory {
    Pointer pointer = nullptr;
    LocalMemory() = default;
    LocalMemory(const LocalMemory&) = delete;
    LocalMemory& operator=(const LocalMemory&) = delete;
    ~LocalMemory() { LocalFree(pointer); }
};

/// The user this runs as, as Windows numbers one; empty when it does not say.
std::vector<uint8_t> OwnUser() {
    HANDLE opened = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &opened)) return {};
    const OwnedHandle token(opened);
    DWORD size = 0;
    GetTokenInformation(token.Get(), TokenUser, nullptr, 0, &size);
    std::vector<uint8_t> user(size);
    if (size == 0 || !GetTokenInformation(token.Get(), TokenUser, user.data(), size, &size)) return {};
    return user;
}

PSID SidIn(std::vector<uint8_t>& user) { return reinterpret_cast<TOKEN_USER*>(user.data())->User.Sid; }

/// The session whose picture a file is, by its name: "3-0a1b2c3d.jpg".
std::optional<SessionId> SessionOf(const fs::path& file) {
    const std::string name = ToUtf8(file.filename().wstring());
    const size_t dash = name.find('-');
    if (dash == std::string::npos || name.find('-', dash + 1) != std::string::npos || !(name.ends_with(".jpg") || name.ends_with(".png"))) return std::nullopt;
    SessionId session = 0;
    const auto read = std::from_chars(name.data(), name.data() + dash, session);
    return read.ec == std::errc() && read.ptr == name.data() + dash ? std::optional(session) : std::nullopt;
}

}

Pictures::Pictures(const fs::path& state) {
    std::error_code ignored;
    // A folder has a short name once it is there.
    fs::create_directories(state, ignored);
    folder_ = FolderIn(state);
}

std::string Pictures::MakeFolder() const {
    std::vector<uint8_t> user = OwnUser();
    LocalMemory<wchar_t*> sid;
    if (user.empty() || !ConvertSidToStringSidW(SidIn(user), &sid.pointer)) return ErrorWords(GetLastError());
    // The user's own, for them and for Windows alone, whatever the folder it is in lets in.
    const std::wstring who = sid.pointer, rights = L"O:" + who + L"D:P(A;OICI;FA;;;" + who + L")(A;OICI;FA;;;SY)";
    LocalMemory<PSECURITY_DESCRIPTOR> security;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(rights.c_str(), SDDL_REVISION_1, &security.pointer, nullptr)) return ErrorWords(GetLastError());
    SECURITY_ATTRIBUTES attributes{sizeof attributes, security.pointer, FALSE};
    if (CreateDirectoryW(folder_.c_str(), &attributes)) return {};
    if (const DWORD error = GetLastError(); error != ERROR_ALREADY_EXISTS) return ErrorWords(error);
    // Made by another user of this PC before, it is not ours to trust, nor is a link to elsewhere.
    const DWORD found = GetFileAttributesW(folder_.c_str());
    PSID owner = nullptr;
    LocalMemory<PSECURITY_DESCRIPTOR> held;
    const bool isOwn = found != INVALID_FILE_ATTRIBUTES && (found & FILE_ATTRIBUTE_DIRECTORY) && !(found & FILE_ATTRIBUTE_REPARSE_POINT) &&
        GetNamedSecurityInfoW(folder_.c_str(), SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION, &owner, nullptr, nullptr, nullptr, &held.pointer) == ERROR_SUCCESS && owner && EqualSid(owner, SidIn(user));
    return isOwn ? std::string() : "its folder is another user's.";
}

Pictures::Kept Pictures::Keep(SessionId session, ByteView picture) const {
    const auto refuse = [](std::string why) { return Kept{std::nullopt, std::move(why)}; };
    if (picture.size() > sent_picture::kMost) return refuse(file_words::PictureTooLarge(picture.size()));
    const auto ending = sent_picture::EndingOf(picture);
    if (!ending) return refuse(file_words::kNotAPicture);
    if (const std::string problem = MakeFolder(); !problem.empty()) return refuse(file_words::NotKept(problem));
    const fs::path file = folder_ / ToWide(std::to_string(session) + "-" + ToHex(RandomBytes(4)) + "." + *ending);
    DWORD error = ERROR_SUCCESS, written = 0;
    {
        const OwnedHandle made(CreateFileW(file.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
        if (!made) return refuse(file_words::NotKept(ErrorWords(GetLastError())));
        if (!WriteFile(made.Get(), picture.data(), DWORD(picture.size()), &written, nullptr)) error = GetLastError();
        else if (written != picture.size()) error = ERROR_DISK_FULL;
    }
    if (error == ERROR_SUCCESS) return {FromPath(file), std::nullopt};
    DeleteFileW(file.c_str());
    return refuse(file_words::NotKept(ErrorWords(error)));
}

void Pictures::Remove(std::optional<SessionId> session) const {
    std::error_code ignored;
    std::vector<fs::path> gone;
    for (const auto& entry : fs::directory_iterator(folder_, ignored))
        if (const auto of = SessionOf(entry.path()); of && (!session || of == session)) gone.push_back(entry.path());
    for (const fs::path& one : gone) fs::remove(one, ignored);
    // Gone with the last of them: one with anything else in it stays.
    if (!session) RemoveDirectoryW(folder_.c_str());
}

}
