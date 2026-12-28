#include "SentText.h"

#include "Text.h"

namespace agentterm {

std::string SentText(const std::string& text, bool takesPaste) {
    constexpr size_t kTypedLength = 64;
    std::string kept = ReplaceAll(ReplaceAll(text, "\r\n", "\r"), "\n", "\r");
    // Neither the end of a paste nor a key may be in it.
    while (kept.find("\x1b[201~") != std::string::npos) kept = ReplaceAll(kept, "\x1b[201~", "");
    std::string typed;
    ForEachCharacter(kept, [&](uint32_t character, std::string_view bytes) {
        if (character == '\t' || character == '\r' || (character >= 0x20 && !(character >= 0x7F && character <= 0x9F))) typed += bytes;
    });
    if (!takesPaste || (typed.find('\r') == std::string::npos && Length(typed) <= kTypedLength)) return typed;
    return "\x1b[200~" + typed + "\x1b[201~";
}

}
