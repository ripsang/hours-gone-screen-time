import Foundation
import SQLite3

/// Seconds from 1970-01-01 to 2001-01-01.
let appleEpoch = 978_307_200.0
let platformNames = [1: "iPad", 2: "iPhone", 3: "Mac"]

public struct Event: Hashable {
    public let time: Double  // unix time
    public let app: String
    public let isBegin: Bool
}

/// One continuous foreground period of one app on one device.
public struct Session {
    public let app: String
    public let start: Double
    public let end: Double
    public let device: String
}

public enum BiomeError: Error, CustomStringConvertible {
    case unreadable(URL, String)

    public var description: String {
        switch self {
        case let .unreadable(url, reason):
            // Show ~ and not the home folder, so a screenshot does not show the user name.
            let path = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            return "Cannot read \(path): \(reason)"
        }
    }
}

// MARK: - SEGB records

// A record has the fields: 2 varint, 3 varint (1 = begin, 0 = end), 4 double, 6 string.
// The byte pattern is: 10 xx 18 (00|01) 21 <8 bytes> 32 <length 1...7f>.
private let recordLength = 15
private let appleTimeRange = 6.0e8..<1.0e9  // years 2020 to 2032, drops false matches

private func isBundleId(_ text: String) -> Bool {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count >= 2 && parts.allSatisfy { part in
        !part.isEmpty && part.unicodeScalars.allSatisfy(allowed.contains)
    }
}

/// Find the begin and end events in the bytes of one SEGB file.
public func parseEvents(_ data: Data) -> [Event] {
    guard data.starts(with: Array("SEGB".utf8)) else { return [] }
    let bytes = [UInt8](data)
    var events: [Event] = []
    var i = 0
    while i + recordLength <= bytes.count {
        guard bytes[i] == 0x10, bytes[i + 1] <= 0x7F, bytes[i + 2] == 0x18, bytes[i + 3] <= 1,
              bytes[i + 4] == 0x21, bytes[i + 13] == 0x32,
              (1...0x7F).contains(bytes[i + 14]) else {
            i += 1
            continue
        }
        let bits = (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[i + 5 + $1]) << (8 * UInt64($1)) }
        let appleTime = Double(bitPattern: bits)
        let nameStart = i + recordLength
        let nameEnd = min(nameStart + Int(bytes[i + 14]), bytes.count)
        i += recordLength
        if let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8),
           appleTimeRange.contains(appleTime), isBundleId(name) {
            events.append(Event(time: appleTime + appleEpoch, app: name, isBegin: bytes[i - 12] == 1))
        }
    }
    return events
}

/// Turn begin and end events into spans. Unmatched events are dropped.
public func pairEvents(_ events: [Event]) -> [(app: String, start: Double, end: Double)] {
    let ordered = Set(events).sorted {
        ($0.time, $0.app, $0.isBegin ? 1 : 0) < ($1.time, $1.app, $1.isBegin ? 1 : 0)
    }
    var begun: [String: Double] = [:]
    var spans: [(app: String, start: Double, end: Double)] = []
    for event in ordered {
        if event.isBegin {
            begun[event.app] = event.time
        } else if let start = begun.removeValue(forKey: event.app) {
            spans.append((event.app, start, event.time))
        }
    }
    return spans
}

// MARK: - Devices

/// Map a Biome peer id to a label such as "iPhone (24B156)".
func peerLabels(syncDB: URL) -> [String: String] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(syncDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(db)
        warn("cannot read Biome sync.db")
        return [:]
    }
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    let sql = "SELECT device_identifier, platform, model FROM DevicePeer"
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
        warn("cannot read Biome sync.db")
        return [:]
    }
    defer { sqlite3_finalize(statement) }
    func text(_ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
    var labels: [String: String] = [:]
    while sqlite3_step(statement) == SQLITE_ROW {
        let kind = platformNames[Int(sqlite3_column_int(statement, 1))] ?? "Device"
        labels[text(0)] = "\(kind) (\(text(2)))"
    }
    return labels
}

func localLabel() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.model", &buffer, &size, nil, 0)
    let model = String(cString: buffer)
    return "\(model.isEmpty ? "Mac" : model) (this Mac)"
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data("warn: \(message)\n".utf8))
}

// MARK: - Sessions

private func sortedFiles(in folder: URL, directories: Bool) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.isDirectoryKey]
    )
    .filter { ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false) == directories }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

/// Read the sessions of this Mac and of every synced device, sorted by start time.
public func biomeSessions(stream: URL, syncDB: URL) throws -> [Session] {
    let remote: [URL]
    do {
        remote = try sortedFiles(in: stream.appendingPathComponent("remote"), directories: true)
    } catch {
        throw BiomeError.unreadable(stream, error.localizedDescription)
    }
    let labels = peerLabels(syncDB: syncDB)
    var folders = remote.map { (url: $0, device: labels[$0.lastPathComponent] ?? $0.lastPathComponent) }
    folders.append((stream.appendingPathComponent("local"), localLabel()))
    var sessions: [Session] = []
    for (folder, device) in folders {
        let files = (try? sortedFiles(in: folder, directories: false)) ?? []
        let events = files.flatMap { file in (try? Data(contentsOf: file)).map(parseEvents) ?? [] }
        sessions += pairEvents(events).map { Session(app: $0.app, start: $0.start, end: $0.end, device: device) }
    }
    // Stable sort: sessions with the same start keep their folder order.
    return sessions.enumerated()
        .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
        .map(\.element)
}
