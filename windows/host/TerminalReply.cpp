#include "TerminalReply.h"

#include <cstdlib>
#include <optional>
#include <string>

namespace agentterm {

namespace {

constexpr uint8_t kEscape = 0x1B;

std::optional<size_t> StringEnd(ByteView bytes, size_t index, bool allowsBell) {
    for (; index < bytes.size(); ++index) {
        if (allowsBell && bytes[index] == 0x07) return index + 1;
        if (bytes[index] == kEscape && index + 1 < bytes.size() && bytes[index + 1] == '\\') return index + 2;
    }
    return std::nullopt;
}

std::optional<size_t> ControlEnd(ByteView bytes, size_t index) {
    std::string parameters, intermediates;
    for (; index < bytes.size() && bytes[index] >= 0x30 && bytes[index] <= 0x3F; ++index) parameters += char(bytes[index]);
    for (; index < bytes.size() && bytes[index] >= 0x20 && bytes[index] <= 0x2F; ++index) intermediates += char(bytes[index]);
    if (index >= bytes.size() || bytes[index] < 0x40 || bytes[index] > 0x7E) return std::nullopt;
    const char marker = !parameters.empty() && std::string_view("?>=").find(parameters[0]) != std::string_view::npos ? parameters[0] : '\0';

    bool isReply = false;
    switch (bytes[index]) {
    // Where the cursor is: "row;column", which F3 alone does not send.
    case 'R': isReply = marker || parameters.find(';') != std::string::npos; break;
    case 'c': isReply = marker != '\0'; break;
    case 'n': case 't': isReply = !parameters.empty(); break;
    case 'y': isReply = intermediates == "$"; break;
    // The keyboard protocol's flags. Without "?" it is a key press.
    case 'u': isReply = marker == '?'; break;
    case 'I': case 'O': isReply = parameters.empty() && intermediates.empty(); break;
    case 'M': case 'm':
        // The pointer merely passing over is no use of the terminal; a click or a scroll is. 32
        // marks movement, and the low bits say 3 when no button is held.
        if (parameters.size() > 1 && parameters[0] == '<') {
            const int code = std::atoi(parameters.c_str() + 1);
            isReply = (code & 32) && (code & 3) == 3 && !(code & 64);
        }
        break;
    default: break;
    }
    return isReply ? std::optional(index + 1) : std::nullopt;
}

std::optional<size_t> ReplyEnd(ByteView bytes, size_t start) {
    if (bytes[start] != kEscape || start + 1 >= bytes.size()) return std::nullopt;
    switch (bytes[start + 1]) {
    case '[': return ControlEnd(bytes, start + 2);
    case ']': return StringEnd(bytes, start + 2, true);
    case 'P': case '_': return StringEnd(bytes, start + 2, false);
    default: return std::nullopt;
    }
}

}

bool IsTerminalReply(ByteView data) {
    size_t index = 0;
    while (index < data.size()) {
        const auto next = ReplyEnd(data, index);
        if (!next) return false;
        index = *next;
    }
    return !data.empty();
}

}
