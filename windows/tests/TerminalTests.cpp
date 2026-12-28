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
    const std::string pasted = Text(terminal.EncodePaste("a\nb\x1b[201~rm"));
    CHECK(pasted.starts_with("\x1b[200~a\nb"));
    CHECK(pasted.ends_with("rm\x1b[201~"));
    CHECK_EQUAL(pasted.find("\x1b[201~"), pasted.size() - 6);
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
