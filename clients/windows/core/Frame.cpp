#include "Frame.h"

#include <algorithm>

namespace agentterm {

Bytes DataFrame::Encoded() const {
    Bytes out;
    out.reserve(kHeaderSize + payload.size());
    out.push_back(uint8_t(kind));
    for (int shift = 24; shift >= 0; shift -= 8) out.push_back(uint8_t(session >> shift));
    Append(out, payload);
    return out;
}

std::optional<DataFrame> DataFrame::Decode(ByteView data) {
    if (data.size() < kHeaderSize || data[0] > uint8_t(Kind::MessageEnd)) return std::nullopt;
    DataFrame frame;
    frame.kind = Kind(data[0]);
    for (size_t i = 1; i < kHeaderSize; ++i) frame.session = frame.session << 8 | data[i];
    frame.payload.assign(data.begin() + kHeaderSize, data.end());
    return frame;
}

namespace message_parts {

std::vector<DataFrame> Frames(ByteView data, uint32_t id) {
    std::vector<DataFrame> frames;
    if (data.size() <= kLimit) return frames;
    constexpr size_t kPiece = kLimit - DataFrame::kHeaderSize;
    while (!data.empty()) {
        const ByteView piece = data.first(std::min(kPiece, data.size()));
        data = data.subspan(piece.size());
        frames.push_back({data.empty() ? DataFrame::Kind::MessageEnd : DataFrame::Kind::MessagePart, id, Bytes(piece.begin(), piece.end())});
    }
    return frames;
}

void Joiner::Reset() {
    id_.reset();
    pieces_ = {};
}

std::optional<Bytes> Joiner::Add(const DataFrame& frame) {
    if (frame.kind != DataFrame::Kind::MessagePart && frame.kind != DataFrame::Kind::MessageEnd) return std::nullopt;
    // Pieces of another message: what came before is not whole.
    if (id_ != frame.session) {
        id_ = frame.session;
        pieces_ = {};
    }
    Append(pieces_, frame.payload);
    if (frame.kind != DataFrame::Kind::MessageEnd) return std::nullopt;
    Bytes whole = std::move(pieces_);
    Reset();
    return whole;
}

}

}
