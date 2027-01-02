#include <windows.h>

#include <filesystem>
#include <fstream>

#include "ComputerFiles.h"
#include "FileReader.h"
#include "Files.h"
#include "Pictures.h"
#include "ProcessTree.h"
#include "Programs.h"
#include "Protocol.h"
#include "Test.h"
#include "Text.h"

// What a device asks of the computer's files: the cases of
// clients/Tests/AgentTermHostTests/Files/ComputerFilesTests.swift, and what is Windows' own.

using namespace agentterm;
namespace fs = std::filesystem;

namespace {

struct Folder {
    fs::path path;
    explicit Folder(const std::string& name) : path(fs::temp_directory_path() / (name + "-" + std::to_string(GetCurrentProcessId()))) { fs::remove_all(path), fs::create_directories(path); }
    ~Folder() {
        std::error_code ignored;
        fs::remove_all(path, ignored);
    }
    std::string Text() const { return NormalizedPath(FromPath(path)); }
    void Write(const fs::path& name, std::string_view text) const {
        fs::create_directories((path / name).parent_path());
        std::ofstream(path / name, std::ios::binary) << text;
    }
    size_t Count() const { return size_t(std::distance(fs::directory_iterator(path), fs::directory_iterator())); }
};

Bytes Jpeg(size_t size) {
    Bytes data(size);
    for (size_t at = 0; at < size; ++at) data[at] = uint8_t(at * 31);
    data[0] = 0xFF, data[1] = 0xD8, data[2] = 0xFF;
    return data;
}
const Bytes kPng = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1};

using Places = std::vector<std::string>;

}

TEST(SizesAreWrittenAsMacOSWritesThem) {
    // As ByteCountFormatter of macOS 27 wrote them.
    const std::pair<uint64_t, const char*> sizes[] = {{0, "Zero KB"}, {1, "1 byte"}, {999, "999 bytes"}, {1000, "1 KB"}, {1499, "1 KB"}, {1500, "2 KB"}, {65'536, "66 KB"}, {999'499, "999 KB"}, {999'500, "1 MB"},
        {1'049'000, "1 MB"}, {1'050'000, "1.1 MB"}, {1'949'999, "1.9 MB"}, {1'950'000, "2 MB"}, {2'097'153, "2.1 MB"}, {10'485'763, "10.5 MB"}, {20'971'520, "21 MB"}, {999'949'999, "999.9 MB"}, {999'950'000, "1 GB"},
        {1'004'999'999, "1 GB"}, {1'005'000'000, "1.01 GB"}, {4'294'967'296, "4.29 GB"}, {12'345'678'901, "12.35 GB"}, {999'995'000'000, "1 TB"}, {1'230'000'000'000, "1.23 TB"}, {45'678'000'000'000, "45.68 TB"}};
    for (const auto& [bytes, words] : sizes) CHECK_EQUAL(SizeWords(bytes), words);
    CHECK_EQUAL(file_words::TooLarge(2'097'153, MostOf(ReadableKind::Markdown)), "The file is 2.1 MB. Up to 2.1 MB is shown here.");
    CHECK_EQUAL(file_words::PictureTooLarge(sent_picture::kMost + 3), "The picture is 10.5 MB. Up to 10.5 MB can be sent.");
    CHECK_EQUAL(web_words::NothingListens(3000, "PC"), "Nothing answers on port 3000 of PC. Is the server running?");
}

TEST(WhatCanBeReadIsKnownByItsName) {
    for (const char* name : {"plan.md", "C:\\a\\PLAN.MD", "a/b.markdown"}) CHECK(ReadableKindOf(name) == ReadableKind::Markdown);
    for (const char* name : {"a.png", "a.JPG", "a.jpeg", "a.gif", "a.webp", "a.heic", "a.svg"}) CHECK(ReadableKindOf(name) == ReadableKind::Picture);
    for (const char* name : {"", "md", ".md", "a.md/b", "a.md\\b", "key.pem", "a.md.txt", "a.md:12"}) CHECK(!ReadableKindOf(name));
    CHECK(sent_picture::EndingOf(Jpeg(10)) == "jpg" && sent_picture::EndingOf(kPng) == "png");
    CHECK(!sent_picture::EndingOf(AsBytes("#!/bin/sh")) && !sent_picture::EndingOf({}) && !sent_picture::EndingOf(ByteView(kPng).first(7)));
}

// FILE-3
TEST(APathOfATerminalIsLookedForInItsPlaces) {
    const Places folders = {"D:/app/sub", "C:/work"};
    const auto of = [&](const char* written) { return PlacesOf(written, folders, "C:/Users/me"); };
    CHECK((of("docs\\plan.md") == Places{"D:/app/sub/docs/plan.md", "C:/work/docs/plan.md"}));
    CHECK((of("./a.md") == Places{"D:/app/sub/./a.md", "C:/work/./a.md"}));
    CHECK((of("~/a.md") == Places{"C:/Users/me/a.md"}) && (of("~\\a.md") == Places{"C:/Users/me/a.md"}));
    CHECK((of("E:\\x\\a.md") == Places{"E:/x/a.md"}) && (of("e:/x/a.md") == Places{"e:/x/a.md"}));
    // Of "file:///E:/x/a.md", as the iPhone asks for it.
    CHECK((of("/E:/x/a.md") == Places{"E:/x/a.md"}));
    // From the root of the drive the folder is on.
    CHECK((of("\\x\\a.md") == Places{"D:/x/a.md", "C:/x/a.md"}));
    CHECK((of("\\\\server\\share\\a.md") == Places{"//server/share/a.md"}));
}

// FILE-3
TEST(APathFindsItsFile) {
    const Folder folder("agentterm-read"), home("agentterm-home");
    folder.Write("sub/docs/plan.md", "# In sub");
    folder.Write("top.md", "# In the folder");
    home.Write("top.md", "# At home");
    const Places folders = {folder.Text() + "/sub", folder.Text()};
    const auto read = [&](const std::string& path) { return ReadComputerFile(path, folders, home.Text()); };
    const auto text = [&](const std::string& path) {
        const FileRead file = read(path);
        return file.data ? std::string(AsText(*file.data)) : file.problem.value_or("nothing");
    };
    CHECK_EQUAL(text("docs/plan.md"), "# In sub");
    CHECK_EQUAL(text("docs\\plan.md"), "# In sub");
    CHECK_EQUAL(read(".\\docs\\..\\docs\\plan.md").path, folder.Text() + "/sub/docs/plan.md");
    CHECK_EQUAL(text("top.md"), "# In the folder");
    CHECK_EQUAL(text("~/top.md"), "# At home");
    CHECK_EQUAL(text(folder.Text() + "/top.md"), "# In the folder");
    CHECK_EQUAL(text(ReplaceAll(folder.Text(), "/", "\\") + "\\top.md"), "# In the folder");
    // Written as on another computer it is not opened, though this one is this PC's own; but the
    // session's folder may be on one.
    const std::string elsewhere = "//?/" + folder.Text();
    CHECK_EQUAL(text(elsewhere + "/top.md"), file_words::kNotFound);
    CHECK(ReadComputerFile("top.md", {elsewhere}, home.Text()).data.has_value());
    CHECK(ReadComputerFile(elsewhere + "/sub/docs/plan.md", {elsewhere}, home.Text()).data.has_value());
    const FileRead file = read("top.md");
    CHECK(file.modifiedAt && std::abs(*file.modifiedAt - Now()) < 60 && !file.problem);
    const Json json = file;
    CHECK(json["data"] == ToBase64(AsBytes("# In the folder")) && !json.contains("problem"));
}

// FILE-4
TEST(AFileThatIsNotShownSaysWhy) {
    const Folder folder("agentterm-refused");
    folder.Write("key.pem", "secret");
    folder.Write("large.md", std::string(MostOf(ReadableKind::Markdown) + 1, 'a'));
    folder.Write("whole.md", std::string(MostOf(ReadableKind::Markdown), 'a'));
    fs::create_directories(folder.path / "folder.md");
    const auto read = [&](const std::string& path) { return ReadComputerFile(path, {folder.Text()}, folder.Text()); };
    std::vector<std::pair<std::string, std::string>> refused = {{"none.md", file_words::kNotFound}, {"folder.md", file_words::kIsFolder}, {"key.pem", file_words::kOtherKind}, {"large.md", "The file is 2.1 MB. Up to 2.1 MB is shown here."},
        {"\\\\server\\share\\a.md", file_words::kNotFound}, {"//./pipe/a.md", file_words::kNotFound}};
    // A link that is called so leads to what it is. Windows lets only some users make one.
    std::error_code error;
    fs::create_symlink(folder.path / "key.pem", folder.path / "link.md", error);
    if (!error) refused.push_back({"link.md", file_words::kOtherKind});
    for (const auto& [path, problem] : refused) {
        const FileRead file = read(path);
        CHECK_EQUAL(path + ": " + file.problem.value_or("shown"), path + ": " + problem);
        CHECK(!file.data && !file.path.empty());
    }
    CHECK_EQUAL(read("whole.md").data.value_or(Bytes()).size(), MostOf(ReadableKind::Markdown));

    // Held by another program that shares it with nobody.
    folder.Write("held.md", "x");
    const OwnedHandle held(CreateFileW((folder.path / "held.md").c_str(), GENERIC_READ, 0, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    CHECK_EQUAL(read("held.md").problem.value_or(""), file_words::kNotReadable);
}

// FILE-1, FILE-2. A space, as in the name of many a user.
TEST(PicturesAreKeptWhileTheirSessionRuns) {
    const Folder folder("agentterm pictures");
    const Pictures pictures(folder.path);
    CHECK(pictures.Folder().wstring().find(L' ') == std::wstring::npos);
    const Bytes picture = Jpeg(900'000);
    const auto first = pictures.Keep(1, picture), second = pictures.Keep(12, kPng);
    CHECK(first.path && first.path->ends_with(".jpg") && !first.problem && first.path->find(' ') == std::string::npos && first.path->find('\\') == std::string::npos);
    CHECK(second.path && second.path->ends_with(".png"));
    if (!first.path || !second.path) return;
    CHECK(ReadText(ToPath(*first.path)) == std::string(AsText(picture)));

    // Not the host's own, whatever it is doing there.
    for (const char* strange : {"notes.jpg", "1-a-b.jpg", "1-notes.txt", "-1.jpg"}) std::ofstream(pictures.Folder() / strange) << "x";
    pictures.Remove(1);
    CHECK(!fs::exists(ToPath(*first.path)) && fs::exists(ToPath(*second.path)));
    pictures.Remove();
    CHECK(!fs::exists(ToPath(*second.path)) && fs::exists(pictures.Folder() / "notes.jpg"));
    CHECK_EQUAL(size_t(std::distance(fs::directory_iterator(pictures.Folder()), fs::directory_iterator())), 4u);
    fs::remove_all(pictures.Folder());

    CHECK(pictures.Keep(1, AsBytes("#!/bin/sh")).problem == file_words::kNotAPicture);
    CHECK(pictures.Keep(1, Jpeg(sent_picture::kMost + 3)).problem == file_words::PictureTooLarge(sent_picture::kMost + 3));
    CHECK(pictures.Keep(1, Jpeg(sent_picture::kMost)).path.has_value());
    pictures.Remove();
    CHECK(!fs::exists(pictures.Folder()));
    std::ofstream(pictures.Folder()) << "a file";
    const auto refused = pictures.Keep(1, kPng);
    CHECK(!refused.path && refused.problem && refused.problem->starts_with("The computer could not keep the picture: "));
    fs::remove(pictures.Folder());
}

TEST(TheProgramInFrontIsTheOneStartedLast) {
    const ProcessTree all = {{1, {0, L"explorer.exe"}}, {10, {1, L"pwsh.exe"}}, {11, {10, L"OpenConsole.exe"}}, {12, {10, L"ping.exe"}}, {13, {10, L"cmd.exe"}}, {14, {13, L"node.exe"}}, {15, {14, L"node.exe"}},
        {16, {13, L"conhost.exe"}}, {20, {1, L"cmd.exe"}}, {21, {20, L"old.exe"}}, {30, {31, L"bash.exe"}}, {31, {30, L"bash.exe"}}};
    const auto started = [](DWORD one) -> std::optional<uint64_t> { return one == 21 ? 5 : one == 15 ? std::nullopt : std::optional<uint64_t>(one); };
    // Past the shells to npm's script of an agent, and not on to what that one started.
    CHECK_EQUAL(ProgramInFront(all, 10, started), 14u);
    CHECK_EQUAL(ProgramInFront(all, 14, started), 14u);
    // At its prompt: what has its number for a parent was started before it was.
    CHECK_EQUAL(ProgramInFront(all, 20, started), 20u);
    CHECK_EQUAL(ProgramInFront(all, 99, started), 99u);
    // A ring ends.
    CHECK_EQUAL(ProgramInFront(all, 30, [](DWORD) { return std::optional<uint64_t>(1); }), 30u);
    CHECK((WithDescendants(all, {10, 20}) == std::set<DWORD>{10, 11, 12, 13, 14, 15, 16, 20, 21}));
    CHECK((WithDescendants(all, {30}) == std::set<DWORD>{30, 31}));
}
