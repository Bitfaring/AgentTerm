# Third-party notices

AgentTerm is released under the [MIT License](LICENSE). It is built with the
open source software below, each under its own license. The versions are the
ones `Package.resolved` pins, and `Package.swift` for libghostty-vt.

## Swift packages

| Package | Used for | License |
|---|---|---|
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | The terminal of the iPhone app | MIT |
| [libghostty-vt](https://github.com/ghostty-org/ghostty) | The terminal emulator of the host and the Mac app, a part of Ghostty | MIT |
| [swift-cmark](https://github.com/swiftlang/swift-cmark) | Markdown as HTML in the iPhone app (cmark-gfm) | BSD 2-Clause |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) | A dependency of SwiftTerm's tools | Apache 2.0 |
| [swift-png](https://github.com/tayloraswift/swift-png) and [h](https://github.com/rarestype/h) | Dependencies of SwiftTerm | Apache 2.0 |

The Mac's key codes (`MacKeys.swift`) and the rules by which the lines of a box
join (`GlyphAtlas.swift`) follow Ghostty's `keycodes.zig` and `box.zig`, MIT.

The released apps also link [Firebase](https://github.com/firebase/firebase-ios-sdk)
(Analytics and Crashlytics, Apache 2.0) and the libraries it brings with it,
each under the license in its own repository: GoogleAppMeasurement,
GoogleUtilities, GoogleDataTransport, nanopb (zlib license), Promises and
others listed in `Package.resolved`.

## The Windows app

| Software | Used for | License |
|---|---|---|
| [libghostty-vt](https://github.com/ghostty-org/ghostty) | The terminal emulator of the host and the app | MIT |
| [Windows Console, ConPTY](https://github.com/microsoft/terminal) | Running programs in a terminal | MIT |
| [Monocypher](https://monocypher.org) | The encrypted channel | BSD 2-Clause or CC0 |
| [JSON for Modern C++](https://github.com/nlohmann/json) | Messages and settings | MIT |

The full text of each license is in that project's repository, at the links
above.
