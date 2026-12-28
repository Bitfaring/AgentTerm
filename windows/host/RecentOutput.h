#pragma once
#include <deque>

#include "Bytes.h"

namespace agentterm {

/// The last of what a session wrote, for a client that lost its connection a moment ago and is
/// sent only what it missed. No fewer bytes than the limit are kept.
class RecentOutput {
public:
    explicit RecentOutput(size_t limit) : limit_(limit) {}
    void Add(ByteView data);
    size_t Count() const { return count_; }
    /// The last bytes, or all there are.
    Bytes Suffix(size_t length) const;

private:
    static constexpr size_t kPieceSize = 16 * 1024;
    std::deque<Bytes> pieces_;
    size_t count_ = 0;
    size_t limit_;
};

}
