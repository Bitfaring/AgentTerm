#pragma once
#include <optional>
#include <vector>

#include "Bytes.h"

namespace agentterm {

using SessionId = uint32_t;

/// A binary WebSocket message: 1 byte of kind, 4 of the session's number (big endian), the payload.
struct DataFrame {
    enum class Kind : uint8_t {
        /// What the program in a terminal writes.
        Output = 0,
        /// Keys and pasted text.
        Input = 1,
        /// A piece of a message too large for one frame; `session` numbers the message.
        MessagePart = 2,
        /// Its last piece.
        MessageEnd = 3,
        /// Bytes of a connection to a web server of this computer's, either way; `session` is the number the
        /// client opened it with.
        Tunnel = 4,
    };
    static constexpr size_t kHeaderSize = 5;

    Kind kind = Kind::Output;
    SessionId session = 0;
    Bytes payload;

    Bytes Encoded() const;
    static std::optional<DataFrame> Decode(ByteView data);
};

namespace message_parts {

/// The largest frame sent, header included.
inline constexpr size_t kLimit = 256 * 1024;
/// The largest message joined from a client's pieces.
inline constexpr size_t kLargestFromAClient = 64 * 1024 * 1024;

/// The frames of a message; empty when it fits in one.
std::vector<DataFrame> Frames(ByteView data, uint32_t id);

class Joiner {
public:
    size_t Joined() const { return pieces_.size(); }
    void Reset();
    /// The whole message once its last piece came.
    std::optional<Bytes> Add(const DataFrame& frame);

private:
    std::optional<uint32_t> id_;
    Bytes pieces_;
};

}

}
