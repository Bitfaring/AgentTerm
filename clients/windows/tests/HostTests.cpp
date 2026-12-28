#include <windows.h>

#include "DeviceRegistry.h"
#include "Files.h"
#include "OutputTracker.h"
#include "Programs.h"
#include "RecentOutput.h"
#include "ScreenMirror.h"
#include "SizeArbiter.h"
#include "TerminalReply.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;

namespace {

constexpr TermSize kSize{40, 10};

/// What a client shows after attaching to a mirror, and what the mirror shows itself.
std::string Attached(const ScreenMirror& mirror, TermSize size = kSize) {
    ScreenEmulator client(size, 1000);
    client.Feed(mirror.Snapshot());
    return client.Text();
}

void Feed(ScreenMirror& mirror, std::string_view text) { mirror.Feed(AsBytes(text)); }

}

TEST(TheOneInUseDecidesTheSize) {
    SizeArbiter arbiter({80, 24});
    CHECK(arbiter.Update(1, {100, 30}));
    CHECK(!arbiter.Update(2, {50, 40}));
    CHECK(arbiter.Driver() == 1u);
    CHECK(arbiter.Activity(2));
    CHECK((arbiter.CurrentSize() == TermSize{50, 40}));
    CHECK(!arbiter.Activity(2));
    // It leaves: its size stays until someone uses the session.
    CHECK(!arbiter.Remove(2));
    CHECK(!arbiter.Driver() && arbiter.Answerer() == 1u);
    CHECK(!arbiter.Update(1, {101, 30}));
    CHECK((arbiter.CurrentSize() == TermSize{50, 40}));
    CHECK(arbiter.TakeControl(1, {101, 30}));
    CHECK((arbiter.CurrentSize() == TermSize{101, 30}));
}

TEST(RecentOutputKeepsItsLimit) {
    RecentOutput recent(100'000);
    for (int i = 0; i < 1000; ++i) recent.Add(AsBytes(std::string(999, char('a' + i % 26)) + "\n"));
    CHECK(recent.Count() >= 100'000 && recent.Count() < 150'000);
    CHECK_EQUAL(recent.Suffix(3).size(), 3u);
    CHECK_EQUAL(AsText(recent.Suffix(2)).back(), '\n');
    CHECK_EQUAL(recent.Suffix(10'000'000).size(), recent.Count());
}

TEST(OutputIsFollowed) {
    OutputTracker tracker;
    const auto feed = [&](std::string_view text) { tracker.Consume(AsBytes(text)); };
    feed("\x1b[?1049h\x1b[?25;7l\x1b[1;31m\x1b[4 q");
    CHECK(tracker.Modes().at(1049) && !tracker.Modes().at(25) && !tracker.Modes().at(7));
    CHECK((tracker.Pen() == std::vector<std::string>{"1;31"}));
    CHECK(tracker.CursorStyle() == "4");
    feed("\x1b[>4m");
    CHECK_EQUAL(tracker.Pen().size(), 1u);
    feed("\x1b[0mabc\x1b]2;a ti");
    CHECK(tracker.Pen().empty());
    CHECK_EQUAL(AsText(tracker.Pending()), "\x1b]2;a ti");
    feed("tle");
    CHECK_EQUAL(AsText(tracker.Pending()), "\x1b]2;a title");
    feed("\x07 \xe1\xba");
    CHECK_EQUAL(AsText(tracker.Pending()), "\xe1\xba");
    feed("\xbf");
    CHECK(tracker.Pending().empty());
}

TEST(RepliesAreNoTyping) {
    for (const char* reply : {"\x1b[?62;c", "\x1b[12;40R", "\x1b[I", "\x1b[O", "\x1b]11;rgb:00/00/00\x07", "\x1b[?2026;2$y", "\x1b[<35;4;5M", "\x1b[?1u", "\x1b[0n\x1b[1;1R"})
        CHECK(IsTerminalReply(AsBytes(reply)));
    for (const char* typed : {"a", "", "\x1b", "\x1b[A", "\x1b[R", "\x1b[<0;4;5M", "\x1b[<64;4;5M", "\x1b[97u", "\x1b[I\r"})
        CHECK(!IsTerminalReply(AsBytes(typed)));
}

TEST(AScreenIsWrittenOutAgain) {
    ScreenMirror mirror(kSize, 1000);
    for (int i = 1; i <= 60; ++i) Feed(mirror, "\x1b[1;3" + std::to_string(i % 8) + "mline " + std::to_string(i) + "\x1b[0m plain\r\n");
    Feed(mirror, "$ typed so far");
    CHECK_EQUAL(mirror.LinesAbove(), 51);
    CHECK_EQUAL(Attached(mirror), mirror.Text());
    CHECK(mirror.Text().find("$ typed so far") != std::string::npos);

    ScreenEmulator client(kSize, 1000);
    client.Feed(mirror.Snapshot(20));
    CHECK_EQUAL(client.LinesAbove(), 20);
    // What the session writes next lands where it does in its own terminal.
    const std::string next = " and more\r\ndone\r\n$ ";
    Feed(mirror, next);
    client.Feed(AsBytes(next));
    CHECK_EQUAL(client.Text(), mirror.Text());
}

TEST(AWindowsConsoleStillAsksForItsKeys) {
    ScreenMirror mirror({20, 4}, 100);
    CHECK(AsText(mirror.Snapshot()).find("9001") == std::string_view::npos);
    Feed(mirror, "\x1b[?9001h$ ");
    CHECK(AsText(mirror.Snapshot()).find("\x1b[?9001h") != std::string_view::npos);
}

TEST(AFullScreenProgramIsWrittenOutWithWhatIsBehindIt) {
    ScreenMirror mirror(kSize, 1000);
    Feed(mirror, "before the program\r\n$ agent\r\n\x1b[?1049h\x1b[?25l\x1b[?1002h\x1b[?1006h\x1b[?2004h\x1b[2;3H\x1b[7m title \x1b[0m\x1b[4;1H> ask anything");
    ScreenEmulator client(kSize, 1000);
    const Bytes snapshot = mirror.Snapshot();
    client.Feed(snapshot);
    CHECK(client.IsAlternate());
    CHECK(client.IsOn(1006) && client.IsOn(1002) && client.IsOn(2004) && !client.IsOn(25));
    CHECK_EQUAL(client.Text(), mirror.Text());
    // Nothing in it that a client's terminal would answer.
    CHECK(AsText(snapshot).find("\x1b[c") == std::string_view::npos && AsText(snapshot).find("\x1b[6n") == std::string_view::npos);
    const std::string leaving = "\x1b[?25h\x1b[?1049l$ ";
    Feed(mirror, leaving);
    client.Feed(AsBytes(leaving));
    CHECK(!client.IsAlternate());
    CHECK_EQUAL(client.Text(), mirror.Text());
    CHECK(client.Text().starts_with("before the program"));
}

TEST(OutputCutInASequenceGoesOnWhereItWas) {
    const std::pair<std::string, std::string> kCuts[] = {
        {"abc\x1b[3", "1mred"}, {"abc\x1b", "[31mred"}, {"abc\xe2\x82", "\xac!"}, {"abc\x1b]2;a tit", "le\x07" "after"}, {"abc\x1b]2;a title\x1b", "\\after"}};
    for (const auto& [before, after] : kCuts) {
        ScreenMirror mirror(kSize, 100);
        Feed(mirror, before);
        ScreenEmulator client(kSize, 100);
        client.Feed(mirror.Snapshot());
        Feed(mirror, after);
        client.Feed(AsBytes(after));
        CHECK_EQUAL(client.Text(), mirror.Text());
    }
}

TEST(ALineIsFoldedToAnotherWidth) {
    ScreenMirror mirror({80, 10}, 1000);
    Feed(mirror, std::string(70, 'x') + "\r\nshort\r\n$ ");
    mirror.Resize(kSize);
    CHECK_EQUAL(Attached(mirror), mirror.Text());
    CHECK(mirror.Text().starts_with(std::string(40, 'x') + "\n" + std::string(30, 'x')) || mirror.Text().starts_with(std::string(40, 'x')));
}

TEST(TitlesAreRead) {
    ScreenMirror mirror(kSize, 100);
    CHECK_EQUAL(mirror.Title(), "");
    Feed(mirror, "\x1b]0;✳ Sửa lỗi\x07");
    CHECK_EQUAL(mirror.Title(), "✳ Sửa lỗi");
}

TEST(DevicesArePairedOnce) {
    const auto folder = std::filesystem::temp_directory_path() / ("agentterm-devices-" + std::to_string(GetCurrentProcessId()));
    const auto file = folder / "devices.json";
    double now = 1000;
    DeviceRegistry registry("local-token-of-this-computer", file, [&] { return now; });
    CHECK(!registry.Redeem("", "x", std::nullopt));
    const auto code = registry.CreateCode();
    CHECK(registry.KeyOf(ChannelKey::OfText(code.value).id).has_value());
    CHECK(!registry.Redeem("wrong", "x", std::nullopt));
    const auto made = registry.Redeem(code.value, "  Điện thoại  ", "iphone");
    CHECK(made && made->first.name == "Điện thoại");
    CHECK(!registry.Redeem(code.value, "x", std::nullopt));
    CHECK(!registry.KeyOf(ChannelKey::OfText(code.value).id));
    CHECK(registry.KeyOf(ChannelKey::OfText(made->second).id).has_value());

    const auto late = registry.CreateCode();
    now += DeviceRegistry::kCodeLifetime;
    CHECK(!registry.Redeem(late.value, "x", std::nullopt));

    CHECK(registry.Authenticate("local-token-of-this-computer", true, std::nullopt) == DeviceRegistry::Identity{});
    CHECK(!registry.Authenticate("local-token-of-this-computer", false, std::nullopt));
    // Read again from its file, which holds no token.
    DeviceRegistry again("t", file, [&] { return now; });
    CHECK(ReadText(file)->find(made->second) == std::string::npos);
    const auto identity = again.Authenticate(made->second, false, std::nullopt);
    CHECK(identity && identity->device == made->first.id);
    CHECK_EQUAL(again.Devices({made->first.id}).front().isConnected, true);
    CHECK(again.Revoke(made->first.id) && !again.Revoke(made->first.id));
    CHECK(!again.Authenticate(made->second, false, std::nullopt));

    CHECK(WriteText(file, "{ not json"));
    DeviceRegistry broken("t", file);
    CHECK(broken.WasSetAside().has_value() && broken.Devices({}).empty());
    std::filesystem::remove_all(folder);
}

TEST(WhatStaysIsNotGuardedAsAnInstallerIs) {
    // Without Explorer, as on a machine nobody is signed in to, there is nobody to start it for us.
    if (!GetShellWindow()) return;
    wchar_t own[1024];
    GetModuleFileNameW(nullptr, own, DWORD(std::size(own)));
    const auto ran = Run(own, {L"--guarded"}, std::chrono::seconds(20));
    CHECK(ran.has_value());
    if (ran) CHECK_EQUAL(ran->status, DWORD(0));
}
