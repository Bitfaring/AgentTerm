import Foundation

/// The last of what a session wrote, as it wrote it, for a client that lost
/// its connection a moment ago and is sent only what it missed.
///
/// Kept in the pieces it came in, small ones joined: appending copies
/// nothing that is there, and what is past the limit goes a piece at a time.
struct RecentOutput {
    private var pieces: [Data] = []
    private(set) var count = 0
    let limit: Int
    private static let pieceSize = 16 * 1024

    init(limit: Int) { self.limit = limit }

    mutating func append(_ data: Data) {
        count += data.count
        if let last = pieces.last, last.count + data.count <= Self.pieceSize {
            pieces[pieces.count - 1].append(data)
        } else {
            pieces.append(data)
        }
        // No fewer than the limit are kept.
        var gone = 0
        while gone < pieces.count - 1, count - pieces[gone].count >= limit {
            count -= pieces[gone].count
            gone += 1
        }
        if gone > 0 { pieces.removeFirst(gone) }
    }

    /// The last `length` bytes, or all there are.
    func suffix(_ length: Int) -> Data {
        var skipped = max(0, count - length)
        var all = Data(capacity: min(length, count))
        for piece in pieces {
            if skipped >= piece.count {
                skipped -= piece.count
            } else {
                all += piece.dropFirst(skipped)
                skipped = 0
            }
        }
        return all
    }
}
