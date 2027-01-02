#if os(macOS)
import Foundation

/// The order an object's keys were written in, which `JSONSerialization`
/// does not keep.
enum JSONKeys {
    /// The keys of the object at `path`, from the top of `json`; none when
    /// there is no such object.
    static func order(ofObjectAt path: [String], in json: Data) -> [String] {
        var reader = Reader(bytes: [UInt8](json))
        return reader.keys(at: path[...])
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        /// Of a value that starts here. It goes through values that
        /// `JSONSerialization` has read already, so it only has to tell where
        /// each ends.
        mutating func keys(at path: ArraySlice<String>) -> [String] {
            skipSpace()
            guard take(UInt8(ascii: "{")) else { return [] }
            var keys: [String] = []
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { return keys }
                let key = string()
                skipSpace()
                guard take(UInt8(ascii: ":")) else { return keys }
                if let first = path.first, key == first { return self.keys(at: path.dropFirst()) }
                keys.append(key)
                skipValue()
                skipSpace()
                guard take(UInt8(ascii: ",")) else { return path.isEmpty ? keys : [] }
            }
        }

        private mutating func take(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }

        private mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        private mutating func string() -> String {
            let start = index
            index += 1
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
            index = min(index + 1, bytes.count)
            return (try? JSONSerialization.jsonObject(with: Data(bytes[start..<index]), options: .fragmentsAllowed)) as? String ?? ""
        }

        private mutating func skipValue() {
            var depth = 0
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\""): _ = string()
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    index += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    guard depth > 0 else { return }
                    depth -= 1
                    index += 1
                case UInt8(ascii: ",") where depth == 0: return
                default: index += 1
                }
                if depth == 0, index < bytes.count, [UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]")].contains(bytes[index]) { return }
            }
        }
    }
}
#endif
