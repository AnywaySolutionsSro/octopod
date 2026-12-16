import Foundation

/// The laptop benchmark's launch arguments (`--octopod-benchmark scroll`, LOOP1). Without
/// the flag there is no benchmark and the app behaves as always.
///
/// `open -a Octopod --args --octopod-benchmark scroll [--benchmark-session <id>]
/// [--benchmark-seconds <5…300>] [--benchmark-screen current|builtin|external]
/// [--benchmark-tag <name>]`
///
/// The Studio loop (PERF2) adds `--octopod-benchmark transitions`, `--benchmark-fixture` (the
/// app's own made-up data instead of a host), `--benchmark-repeats <1…100>`,
/// `--benchmark-leak-cycles <0…500>` and `--benchmark-out <absolute folder>`.
public struct BenchmarkOptions: Equatable, Sendable {
    /// What the run does: scrolling, then the panels and a resize (`scroll`); or every
    /// transition several times, a live resize and a leak check (`transitions`).
    public enum Scenario: String, Sendable, Codable {
        case scroll, transitions
    }

    /// Which screen the window is moved to before measuring.
    public enum Screen: String, Sendable, Codable {
        case current, builtin, external
    }

    public static let flag = "--octopod-benchmark"
    static let sessionFlag = "--benchmark-session"
    static let secondsFlag = "--benchmark-seconds"
    static let screenFlag = "--benchmark-screen"
    static let tagFlag = "--benchmark-tag"
    public static let fixtureFlag = "--benchmark-fixture"
    static let repeatsFlag = "--benchmark-repeats"
    static let leakFlag = "--benchmark-leak-cycles"
    static let outFlag = "--benchmark-out"
    static let secondsRange = 5...300
    static let repeatsRange = 1...100
    static let leakRange = 0...500
    public static let defaultSeconds = 20
    public static let defaultRepeats = 6
    public static let defaultLeakCycles = 50
    /// Session ids and tags: plain names that are safe in a file name and a log.
    static let maxNameBytes = 64

    public var scenario: Scenario
    /// The session to scroll; nil picks the longest conversation.
    public var sessionId: String?
    /// How long the conversation scrolls.
    public var seconds: Int
    public var screen: Screen
    /// Names the result file (`result-<tag>.json`); nil names it by the time.
    public var tag: String?
    /// The run uses `BenchmarkFixture` and starts no role: no host, no connection, nothing of
    /// the owner's (the Studio loop).
    public var fixture = false
    /// How many times each transition runs (`transitions`).
    public var repeats = defaultRepeats
    /// Session switches and panel toggles in the leak check (`transitions`); 0 skips it.
    public var leakCycles = defaultLeakCycles
    /// Where the result goes instead of `~/octopod-loop`.
    public var outputDirectory: URL?

    public init(scenario: Scenario = .scroll, sessionId: String? = nil, seconds: Int = defaultSeconds, screen: Screen = .current, tag: String? = nil) {
        self.scenario = scenario
        self.sessionId = sessionId
        self.seconds = seconds
        self.screen = screen
        self.tag = tag
    }

    /// Whether the launch asks for a fixture run, read before anything else starts (the app's
    /// entry point keeps such a run away from the data folder). A bad `--benchmark-…` flag
    /// does not matter here: the run then stops before measuring.
    public static func wantsFixture(_ arguments: [String]) -> Bool {
        let words = arguments.dropFirst()
        return words.contains(flag) && words.contains(fixtureFlag)
    }

    /// nil without the flag; otherwise the options, or what is wrong with them. Other
    /// arguments (AppKit's own) are ignored.
    public static func parse(_ arguments: [String]) -> Result<BenchmarkOptions, BenchmarkOptionsError>? {
        let words = Array(arguments.dropFirst())
        guard let start = words.firstIndex(of: flag) else { return nil }
        var options = BenchmarkOptions()
        guard let scenario = value(after: start, in: words).flatMap(Scenario.init(rawValue:)) else {
            return .failure(.invalid(flag))
        }
        options.scenario = scenario
        for (index, word) in words.enumerated() where word != flag && word.hasPrefix("--benchmark-") {
            if let error = options.read(word, value: value(after: index, in: words)) { return .failure(error) }
        }
        return .success(options)
    }

    /// Takes one flag and its value; the error, if either is wrong.
    private mutating func read(_ word: String, value raw: String?) -> BenchmarkOptionsError? {
        typealias Options = BenchmarkOptions
        switch word {
        case Options.sessionFlag:
            guard let raw, Options.isPlainName(raw) else { return .invalid(word) }
            sessionId = raw
        case Options.secondsFlag:
            guard let seconds = raw.flatMap(Int.init), Options.secondsRange.contains(seconds) else { return .invalid(word) }
            self.seconds = seconds
        case Options.screenFlag:
            guard let screen = raw.flatMap(Screen.init(rawValue:)) else { return .invalid(word) }
            self.screen = screen
        case Options.tagFlag:
            guard let raw, Options.isPlainName(raw) else { return .invalid(word) }
            tag = raw
        case Options.fixtureFlag:
            fixture = true
        case Options.repeatsFlag:
            guard let repeats = raw.flatMap(Int.init), Options.repeatsRange.contains(repeats) else { return .invalid(word) }
            self.repeats = repeats
        case Options.leakFlag:
            guard let cycles = raw.flatMap(Int.init), Options.leakRange.contains(cycles) else { return .invalid(word) }
            leakCycles = cycles
        case Options.outFlag:
            guard let raw, let folder = Options.plainFolder(raw) else { return .invalid(word) }
            outputDirectory = folder
        default:
            return .unknown(word)
        }
        return nil
    }

    /// An absolute folder path without `.` or `..` parts, NUL or a newline.
    static func plainFolder(_ path: String) -> URL? {
        guard path.hasPrefix("/"), path.utf8.count <= 1_024, !path.contains("\0"), !path.contains("\n") else { return nil }
        let parts = path.split(separator: "/")
        guard !parts.contains(".."), !parts.contains(".") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func value(after index: Int, in words: [String]) -> String? {
        words.indices.contains(index + 1) ? words[index + 1] : nil
    }

    /// 1 to 64 of A-Z, a-z, 0-9, `.`, `_` and `-`, not starting with `-` or `.`.
    static func isPlainName(_ name: String) -> Bool {
        guard (1...maxNameBytes).contains(name.utf8.count), let first = name.utf8.first,
              first != UInt8(ascii: "-"), first != UInt8(ascii: ".")
        else { return false }
        return name.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
        }
    }
}

public enum BenchmarkOptionsError: Error, Equatable, Sendable {
    /// The flag's value is missing or out of range.
    case invalid(String)
    /// A `--benchmark-…` flag that does not exist.
    case unknown(String)

    public var message: String {
        switch self {
        case .invalid(let flag): "\(flag) has a missing or invalid value"
        case .unknown(let flag): "\(flag) is not a benchmark option"
        }
    }
}
