import Foundation

let unknownCategory = "Other"

/// Days since 1970-01-01 to a "YYYY-MM-DD" text (proleptic Gregorian calendar).
func dayText(_ days: Int) -> String {
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shifted = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * shifted + 2) / 5 + 1
    let month = shifted < 10 ? shifted + 3 : shifted - 9
    let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    return String(format: "%04d-%02d-%02d", year, month, day)
}

/// Pieces (local day, local hour, seconds) of one session. `offset` is seconds east of UTC.
func splitByHour(start: Double, end: Double, offset: Int) -> [(day: String, hour: Int, seconds: Double)] {
    var pieces: [(day: String, hour: Int, seconds: Double)] = []
    var cursor = start
    let shift = Double(offset)
    while cursor < end {
        let local = cursor + shift
        let nextHour = local - local.truncatingRemainder(dividingBy: 3600) + 3600 - shift
        let pieceEnd = min(end, nextHour)
        let whole = Int(local.rounded(.down))
        pieces.append((dayText(whole / 86_400), whole % 86_400 / 3600, pieceEnd - cursor))
        cursor = pieceEnd
    }
    return pieces
}

/// Pieces (local day, first second, last second) of one session. Seconds count from local midnight.
func splitByDay(start: Double, end: Double, offset: Int) -> [(day: String, first: Int, last: Int)] {
    var pieces: [(day: String, first: Int, last: Int)] = []
    var cursor = start
    let shift = Double(offset)
    while cursor < end {
        let local = cursor + shift
        let midnight = local - local.truncatingRemainder(dividingBy: 86_400)
        let pieceEnd = min(end, midnight + 86_400 - shift)
        pieces.append((dayText(Int(local.rounded(.down)) / 86_400),
                       Int(local - midnight), Int(pieceEnd + shift - midnight)))
        cursor = pieceEnd
    }
    return pieces
}

private struct Bucket: Hashable {
    let device: Int
    let day: String
    let hour: Int
    let app: Int
}

/// Aggregate sessions into hour buckets, the data format of the HTML template.
public func buildPayload(
    sessions: [Session],
    categories: [String: String],
    names: [String: String],
    deviceNames: [String: String]
) -> [String: Any] {
    var devices: [String] = []
    var apps: [String] = []
    var deviceIndex: [String: Int] = [:]
    var appIndex: [String: Int] = [:]
    var buckets: [Bucket: Double] = [:]
    var spans: [(device: Int, day: String, first: Int, last: Int, app: Int)] = []
    for session in sessions where session.end > session.start {
        if deviceIndex[session.device] == nil {
            deviceIndex[session.device] = devices.count
            devices.append(session.device)
        }
        if appIndex[session.app] == nil {
            appIndex[session.app] = apps.count
            apps.append(session.app)
        }
        let offset = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: session.start))
        for piece in splitByHour(start: session.start, end: session.end, offset: offset) {
            let key = Bucket(device: deviceIndex[session.device]!, day: piece.day,
                             hour: piece.hour, app: appIndex[session.app]!)
            buckets[key, default: 0] += piece.seconds
        }
        for piece in splitByDay(start: session.start, end: session.end, offset: offset) where piece.last > piece.first {
            spans.append((deviceIndex[session.device]!, piece.day, piece.first, piece.last, appIndex[session.app]!))
        }
    }
    let categoryOf = apps.map { categories[$0] ?? unknownCategory }
    let cats = Array(Set(categoryOf)).sorted()
    func extra(_ table: [String: String], _ seen: [String]) -> [String: String] {
        table.filter { !seen.contains($0.key) }
    }
    let rows = buckets.sorted {
        ($0.key.device, $0.key.day, $0.key.hour, $0.key.app)
            < ($1.key.device, $1.key.day, $1.key.hour, $1.key.app)
    }.map { [$0.key.device, $0.key.day, $0.key.hour, $0.key.app, Int($0.value)] as [Any] }
    return [
        // Map entries without data now. The HTML export keeps them.
        "extra": ["app": extra(names, apps), "cat": extra(categories, apps),
                  "dev": extra(deviceNames, devices)],
        "deviceKeys": devices,
        "devices": devices.map { deviceNames[$0] ?? $0 },
        "apps": apps,
        "names": apps.map { names[$0] ?? $0 },
        "cats": cats,
        "appCat": categoryOf.map { cats.firstIndex(of: $0)! },
        "rows": rows,
        "sessions": spans.sorted { ($0.device, $0.day, $0.first, $0.app) < ($1.device, $1.day, $1.first, $1.app) }
            .map { [$0.device, $0.day, $0.first, $0.last, $0.app] as [Any] },
    ]
}

/// Put the payload into the HTML template.
public func renderReport(template: String, payload: [String: Any]) throws -> String {
    let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    return template.replacingOccurrences(of: "__DATA__", with: String(decoding: json, as: UTF8.self))
}
