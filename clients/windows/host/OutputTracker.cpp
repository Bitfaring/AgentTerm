#include "OutputTracker.h"

#include <algorithm>
#include <charconv>

#include "Text.h"

namespace agentterm {

namespace {

/// More than any sequence a terminal acts on; an image, for one, may be longer and is not kept.
constexpr size_t kPendingLimit = 1024 * 1024;
/// Stands in for a string too long to keep: what follows of the real one is read as its rest.
constexpr uint8_t kDroppedString[] = {0x1B, 0x5D};
constexpr size_t kParameterLimit = 256;
constexpr size_t kPenLimit = 64;

bool IsContinuation(uint8_t byte) {
    return (byte & 0xC0) == 0x80;
}

}

void OutputTracker::Consume(ByteView data) {
    // Where what is unfinished began in `data`, or nothing while it began in an earlier piece.
    std::optional<size_t> start;
    for (size_t index = 0; index < data.size(); ++index) {
        const uint8_t byte = data[index];
        if (state_ == State::Ground && byte < 0x80 && byte != 0x1B) continue;
        const State was = state_;
        Step(byte);
        if (state_ == State::Ground)
            start.reset();
        else if (was == State::Ground || Begins(byte, was))
            start = index;
    }

    if (state_ == State::Ground) {
        pending_.clear();
        isPendingDropped_ = false;
    } else if (start) {
        pending_.assign(data.begin() + ptrdiff_t(*start), data.end());
        isPendingDropped_ = false;
    } else if (!isPendingDropped_) {
        Append(pending_, data);
    }
    if (pending_.size() > kPendingLimit) {
        isPendingDropped_ = true;
        pending_.clear();
        if (state_ == State::String) pending_.assign(std::begin(kDroppedString), std::end(kDroppedString));
    }
}

bool OutputTracker::Begins(uint8_t byte, State was) const {
    switch (was) {
    case State::Character: return state_ != State::Ground && !IsContinuation(byte);
    case State::Ground: return false;
    // The escape that ends a string too, or cuts it short: what came before it is over.
    default: return byte == 0x1B;
    }
}

void OutputTracker::Step(uint8_t byte) {
    switch (state_) {
    case State::Ground:
        Ground(byte);
        break;
    case State::Character:
        if (IsContinuation(byte)) {
            if (--left_ == 0) state_ = State::Ground;
        } else {
            state_ = State::Ground;
            Ground(byte);
        }
        break;
    case State::Escape:
        switch (byte) {
        case '[':
            state_ = State::Control;
            parameters_.clear();
            hasOverflowed_ = false;
            break;
        case ']':
            state_ = State::String;
            endsWithBell_ = true;
            break;
        case 'P': case 'X': case '^': case '_':
            state_ = State::String;
            endsWithBell_ = false;
            break;
        case 0x1B:
            break;
        case 'c':
            modes_.clear();
            pen_.clear();
            cursorStyle_.reset();
            state_ = State::Ground;
            break;
        default:
            // After an intermediate byte the sequence goes on.
            if (byte < 0x20 || byte > 0x2F) state_ = State::Ground;
        }
        break;
    case State::Control:
        if (byte >= 0x40 && byte <= 0x7E) {
            if (!hasOverflowed_) FinishControl(byte);
            state_ = State::Ground;
        } else if (byte == 0x1B) {
            state_ = State::Escape;
        } else if (byte == 0x18 || byte == 0x1A) {
            state_ = State::Ground;
        } else if (parameters_.size() < kParameterLimit) {
            parameters_ += char(byte);
        } else {
            hasOverflowed_ = true;
        }
        break;
    case State::String:
        if ((byte == 0x07 && endsWithBell_) || byte == 0x18 || byte == 0x1A)
            state_ = State::Ground;
        else if (byte == 0x1B)
            state_ = State::StringEscape;
        break;
    case State::StringEscape:
        if (byte == '\\') {
            state_ = State::Ground;
        } else if (byte != 0x1B) {
            // Not its end but the start of something else: the string is over all the same.
            state_ = State::Escape;
            Step(byte);
        }
        break;
    }
}

void OutputTracker::Ground(uint8_t byte) {
    if (byte == 0x1B) {
        state_ = State::Escape;
        return;
    }
    left_ = byte >= 0xC2 && byte <= 0xDF ? 1 : byte >= 0xE0 && byte <= 0xEF ? 2 : byte >= 0xF0 && byte <= 0xF4 ? 3 : 0;
    if (left_ > 0) state_ = State::Character;
}

void OutputTracker::FinishControl(uint8_t final) {
    const std::string& text = parameters_;
    switch (final) {
    case 'h': case 'l':
        if (!text.starts_with('?')) return;
        for (const std::string& part : Split(std::string_view(text).substr(1), ';')) {
            int mode = 0;
            const auto [end, error] = std::from_chars(part.data(), part.data() + part.size(), mode);
            if (error == std::errc() && end == part.data() + part.size()) modes_[mode] = final == 'h';
        }
        break;
    case 'm':
        // Only digits and separators: with a prefix it is another command.
        if (text.find_first_not_of("0123456789;:") != std::string::npos) return;
        if (text.empty() || text == "0") {
            pen_.clear();
        } else if (text.starts_with("0;")) {
            pen_ = {text};
        } else {
            pen_.push_back(text);
            if (pen_.size() > kPenLimit) pen_.erase(pen_.begin());
        }
        break;
    case 'q':
        if (text.ends_with(' ') && !text.starts_with('?') && !text.starts_with('>')) cursorStyle_ = text.substr(0, text.size() - 1);
        break;
    case 'p':
        // A soft reset: the cursor shows again, lines wrap, text is plain.
        if (text == "!") {
            modes_.erase(25);
            modes_.erase(7);
            pen_.clear();
            cursorStyle_.reset();
        }
        break;
    default:
        break;
    }
}

}
