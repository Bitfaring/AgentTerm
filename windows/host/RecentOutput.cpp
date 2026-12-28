#include "RecentOutput.h"

namespace agentterm {

void RecentOutput::Add(ByteView data) {
    count_ += data.size();
    if (!pieces_.empty() && pieces_.back().size() + data.size() <= kPieceSize)
        Append(pieces_.back(), data);
    else
        pieces_.emplace_back(data.begin(), data.end());
    while (pieces_.size() > 1 && count_ - pieces_.front().size() >= limit_) {
        count_ -= pieces_.front().size();
        pieces_.pop_front();
    }
}

Bytes RecentOutput::Suffix(size_t length) const {
    size_t skipped = count_ > length ? count_ - length : 0;
    Bytes all;
    for (const Bytes& piece : pieces_) {
        if (skipped >= piece.size()) {
            skipped -= piece.size();
        } else {
            Append(all, ByteView(piece).subspan(skipped));
            skipped = 0;
        }
    }
    return all;
}

}
