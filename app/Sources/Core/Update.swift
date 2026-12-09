import Foundation

/// True when the version text `latest` is higher than `current`. A leading "v" is allowed: "v0.2.0".
public func isNewer(_ latest: String, than current: String) -> Bool {
    func parts(_ text: String) -> [Int] {
        text.drop { $0 == "v" }.split(separator: ".").map { Int($0) ?? 0 }
    }
    let (a, b) = (parts(latest), parts(current))
    for index in 0..<max(a.count, b.count) {
        let (x, y) = (index < a.count ? a[index] : 0, index < b.count ? b[index] : 0)
        if x != y { return x > y }
    }
    return false
}
