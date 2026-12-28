import Foundation
import MachO

/// The compiler's sanitizer these tests run with (`scripts/test/test-sanitized.sh`).
enum Sanitizer {
    /// Its library, which this process was started with; nil without one.
    static let library: String? = (0..<_dyld_image_count()).lazy
        .compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
        .first { $0.contains("libclang_rt.") && $0.contains("san_") }

    /// Everything is some times slower, and takes some times the memory.
    static var isOn: Bool { library != nil }
}
