// The app's terminal: what a person sees, chooses and types.
#include "../app/Terminal.h"

#include "Test.h"
#include "Text.h"

using namespace agentterm;

namespace {

constexpr TermSize kSize{20, 4};

std::string Text(const Bytes& bytes) { return std::string(bytes.begin(), bytes.end()); }

TerminalPoint At(int column, int row) { return {column * 10.0 + 2, row * 20.0 + 10, 10, 20}; }

void Show(Terminal& terminal, std::string_view text) {
    terminal.Feed(ToBytes(std::string(text)));
    terminal.Update();
}

KeyPress Return(GhosttyMods mods) {
    KeyPress press;
    press.key = GHOSTTY_KEY_ENTER;
    press.mods = mods;
    press.virtualKey = 0x0D;
    press.scanCode = 0x1C;
    return press;
}

}

TEST(TheScreenIsRead) {
    Terminal terminal(kSize, 1000);
    Show(terminal, "a\x1b[1;31mb\x1b[0m \xE6\x97\xA5 e\xCC\x81");
    const Screen& screen = terminal.View();
    CHECK_EQUAL(screen.cols, 20);
    CHECK_EQUAL(screen.rows, 4);
    CHECK(screen.cells[0].character == U'a');
    CHECK(screen.cells[1].flags & Cell::kBold);
    CHECK(screen.cells[1].flags & Cell::kHasForeground);
    CHECK(screen.cells[3].character == U'\x65E5');
    CHECK(screen.cells[3].flags & Cell::kWide);
    CHECK(screen.cells[6].flags & Cell::kCluster);
    CHECK(screen.cursor && screen.cursor->x == 7 && screen.cursor->y == 0);
    CHECK(!terminal.Update());
}

TEST(TextIsChosenAndCopied) {
    Terminal terminal(kSize, 1000);
    terminal.Resize(kSize, 10, 20);
    Show(terminal, "first line\r\nsecond line");
    CHECK(!terminal.SelectedText());
    terminal.SelectFrom(At(6, 0), 1);
    terminal.SelectTo({At(6, 1).x + 6, At(6, 1).y, 10, 20}, false);
    terminal.EndSelect(At(6, 1));
    const auto chosen = terminal.SelectedText();
    CHECK(chosen.has_value());
    CHECK_EQUAL(chosen.value_or(""), std::string("line\nsecond"));
    terminal.SelectNothing();
    CHECK(!terminal.SelectedText());
    terminal.SelectAll();
    CHECK(terminal.SelectedText().value_or("").starts_with("first line\nsecond line"));
}

TEST(ShiftReturnIsAnotherKeyInAWindowsConsole) {
    Terminal terminal(kSize, 1000);
    CHECK_EQUAL(Text(terminal.Encode(Return(0))), std::string("\r"));
    // What ConPTY asks for as it starts.
    Show(terminal, "\x1b[?9001h");
    CHECK_EQUAL(Text(terminal.Encode(Return(0))), std::string("\x1b[13;28;13;1;0;1_"));
    CHECK_EQUAL(Text(terminal.Encode(Return(GHOSTTY_MODS_SHIFT))), std::string("\x1b[13;28;13;1;16;1_"));
}

TEST(APasteCannotEndItself) {
    Terminal terminal(kSize, 1000);
    CHECK_EQUAL(Text(terminal.EncodePaste("a\nb")), std::string("a\rb"));
    Show(terminal, "\x1b[?2004h");
    CHECK_EQUAL(Text(terminal.EncodePaste("a\r\nb\x1b[201~rm\x1b")), std::string("\x1b[200~a\rbrm\x1b[201~"));
    // A short line is typed: a question that takes keys takes it so.
    CHECK_EQUAL(Text(terminal.EncodePaste("1")), std::string("1"));
    CHECK(Text(terminal.EncodePaste(std::string(65, 'a'))).starts_with("\x1b[200~"));
}

TEST(APictureDrawnInStepsIsNotSeenHalfway) {
    Terminal terminal(kSize, 1000);
    Show(terminal, "old");
    terminal.Feed(AsBytes("\x1b[?2026h\x1b[2J\x1b[Hnew"));
    terminal.Update();
    CHECK(terminal.IsHeld() && terminal.Holds() == 1);
    CHECK(terminal.View().cells[0].character == U'o');
    Show(terminal, " one\x1b[?2026l");
    CHECK(!terminal.IsHeld() && terminal.View().cells[4].character == U'o');
    // All at once: nothing was drawn between its beginning and its end.
    Show(terminal, "\x1b[?2026h\x1b[Htwo\x1b[?2026l");
    CHECK(terminal.View().cells[0].character == U't');
    // One that never says it is done.
    Show(terminal, "\x1b[?2026h\x1b[Hend");
    CHECK(terminal.View().cells[0].character == U't');
    terminal.EndHold();
    terminal.Update();
    CHECK(!terminal.IsHeld() && terminal.View().cells[0].character == U'e');
}

TEST(LinesMoveByPixels) {
    Terminal terminal(kSize, 1000);
    std::string lines;
    for (int line = 1; line <= 20; ++line) lines += std::to_string(line % 10) + "\r\n";
    Show(terminal, lines);
    const uint64_t last = terminal.View().above;
    terminal.ScrollByPixels(5, 20);
    terminal.Update();
    const Screen& screen = terminal.View();
    CHECK_EQUAL(screen.above, last);
    CHECK_EQUAL(screen.shift, 5);
    CHECK(screen.hasRowAbove && screen.cells[size_t(screen.rows) * screen.cols].character == U'7');
    CHECK(!terminal.IsAtBottom());
    terminal.ScrollByPixels(20, 20);
    terminal.Update();
    CHECK_EQUAL(screen.above, last - 1);
    CHECK_EQUAL(screen.shift, 5);
    terminal.ScrollByPixels(-1000, 20);
    terminal.Update();
    CHECK(terminal.IsAtBottom() && screen.shift == 0);
    terminal.ScrollByPixels(100'000, 20);
    terminal.Update();
    CHECK(screen.above == 0 && screen.shift == 0 && !screen.hasRowAbove);
}

TEST(ColorsAreTheProgramsOwn) {
    Terminal terminal(kSize, 1000);
    Show(terminal, "\x1b[1;31ma\x1b[0;31mb\x1b[0;4;58;2;1;2;3mc\x1b[0;53md");
    const Screen& screen = terminal.View();
    CHECK(screen.cells[0].foreground == Color::Rgb(theme::kPalette[9]) && screen.cells[1].foreground == Color::Rgb(theme::kPalette[1]));
    CHECK((screen.cells[2].flags & Cell::kHasLineColor) && screen.cells[2].line == Color::Rgb(0x010203));
    CHECK(screen.cells[3].flags & Cell::kOverline);
    Show(terminal, "\x1b]10;#112233\x1b\\\x1b]11;#445566\x1b\\\x1b]12;#778899\x1b\\");
    CHECK(screen.text == Color::Rgb(0x112233) && screen.ground == Color::Rgb(0x445566) && screen.cursorColor == Color::Rgb(0x778899));
}

TEST(OnlySoManyLinesAreKept) {
    Terminal terminal(kSize, 20'000);
    std::string lines;
    for (int line = 0; line < 12'000; ++line) lines += "x\r\n";
    terminal.Feed(ToBytes(lines));
    CHECK(terminal.LinesAbove() >= 11'990);
    terminal.KeepLines(500);
    terminal.Feed(AsBytes("x\r\n"));
    CHECK(terminal.LinesAbove() >= 500 && terminal.LinesAbove() < 11'000);
}

TEST(KeysAreWrittenAsTheProgramAsked) {
    Terminal terminal(kSize, 1000);
    KeyPress question{.key = GHOSTTY_KEY_SLASH, .mods = GHOSTTY_MODS_ALT | GHOSTTY_MODS_SHIFT, .plain = U'/', .text = "?"};
    CHECK_EQUAL(Text(terminal.Encode(question)), std::string("\x1b?"));
    question.isRelease = true;
    CHECK(terminal.Encode(question).empty());
    KeyPress letter{.key = GHOSTTY_KEY_A, .plain = U'a', .text = "a"};
    CHECK(terminal.TakesPlainKeys());
    // Kitty's protocol: which keys come up again, and every key as a sequence.
    Show(terminal, "\x1b[>11u");
    CHECK(!terminal.TakesPlainKeys());
    CHECK_EQUAL(Text(terminal.Encode(letter)), std::string("\x1b[97u"));
    letter.isRelease = true;
    CHECK_EQUAL(Text(terminal.Encode(letter)), std::string("\x1b[97;1:3u"));
}

TEST(TheMouseIsToldOnlyWhenAskedFor) {
    Terminal terminal(kSize, 1000);
    terminal.Resize(kSize, 10, 20);
    CHECK(!terminal.WantsMouse());
    CHECK(terminal.EncodeFocus(true).empty());
    Show(terminal, "\x1b[?1000h\x1b[?1006h\x1b[?1004h");
    CHECK(terminal.WantsMouse());
    CHECK_EQUAL(Text(terminal.EncodeMouse(Terminal::MouseAction::Press, GHOSTTY_MOUSE_BUTTON_LEFT, At(2, 1), 0)), std::string("\x1b[<0;3;2M"));
    CHECK_EQUAL(Text(terminal.EncodeFocus(true)), std::string("\x1b[I"));
}

TEST(TheTerminalScrollsBack) {
    Terminal terminal(kSize, 1000);
    std::string lines;
    for (int line = 1; line <= 50; ++line) lines += "line " + std::to_string(line) + "\r\n";
    Show(terminal, lines);
    CHECK(terminal.IsAtBottom());
    terminal.Scroll(-10);
    terminal.Update();
    CHECK(!terminal.IsAtBottom());
    CHECK_EQUAL(terminal.View().above, uint64_t(37));
    terminal.ScrollToRow(0);
    terminal.Update();
    CHECK(terminal.View().cells[5].character == U'1');
    terminal.ScrollToBottom();
    CHECK(terminal.IsAtBottom());
}

TEST(TextIsFound) {
    Terminal terminal(kSize, 1000);
    Show(terminal, "one two\r\nTwo three\r\ntwo");
    terminal.Find("two");
    CHECK_EQUAL(terminal.WhatIsFound().count, size_t(3));
    terminal.Update();
    CHECK(terminal.View().cells[4].flags & Cell::kFound);
    terminal.Find({});
    CHECK_EQUAL(terminal.WhatIsFound().count, size_t(0));
}

TEST(AddressesAreFoundInText) {
    CHECK_EQUAL(AddressIn("https://a.b/c").value_or(""), std::string("https://a.b/c"));
    CHECK_EQUAL(AddressIn("(https://a.b/c).").value_or(""), std::string("https://a.b/c"));
    CHECK(!AddressIn("file:///C:/Windows/System32/calc.exe"));
    CHECK(!AddressIn("plain"));
    Terminal terminal(kSize, 1000);
    Show(terminal, "at http://a.b/c now");
    CHECK_EQUAL(terminal.LinkAt(At(6, 0)).value_or(""), std::string("http://a.b/c"));
    CHECK(!terminal.LinkAt(At(17, 0)));
    // A link says one thing and leads elsewhere: only the web's are opened.
    Show(terminal, "\r\n\x1b]8;;file:///C:/x.exe\x1b\\click\x1b]8;;\x1b\\");
    CHECK(!terminal.LinkAt(At(1, 1)));
}

TEST(TheScreenIsReadOutAsText) {
    Terminal terminal({20, 4}, 100);
    Show(terminal, "Ti\u1EBFng Vi\u1EC7t  \r\n\u65E5\u672C a\r\n\r\n\U0001F44D\U0001F3FD ok");
    CHECK_EQUAL(terminal.View().Text(), std::string("Ti\u1EBFng Vi\u1EC7t\n\u65E5\u672C a\n\n\U0001F44D\U0001F3FD ok"));
}
