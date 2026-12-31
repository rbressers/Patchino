import Foundation

/// "6.0.3-20260619" -> [6, 0, 3, 20260619]; "0.4.0-beta.6" -> [0, 4] + "beta.6"; "latest" -> nil.
struct Version: Comparable {
    let numbers: [Int]
    let prerelease: String?

    init?(_ raw: String) {
        // "XQuartz-2.8.2" and "X11-2.6.3" start with a product name that may contain digits itself.
        guard let match = raw.replacing(/^[A-Za-z]\w*-/, with: "").drop(while: { !$0.isNumber })
            .prefixMatch(of: /(\d+(?:[.-]\d+)*)(?:[._-]?([A-Za-z][\w.-]*))?/) else { return nil }
        var numbers: [Int] = []
        for part in match.1.split(whereSeparator: { ".-".contains($0) }) {
            guard let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.last == 0 { numbers.removeLast() }  // 3.7.0 == 3.7
        self.numbers = numbers
        prerelease = match.2.map(String.init)
    }

    static func < (a: Version, b: Version) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        guard let pa = a.prerelease else { return false }
        guard let pb = b.prerelease else { return true }
        return pa.compare(pb, options: .numeric) == .orderedAscending
    }
}

extension Version {
    /// The macOS on this Mac.
    static let macOS: Version = {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return Version("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")!
    }()

    func isAtLeast(_ minimum: String?) -> Bool { minimum.flatMap(Version.init).map { self >= $0 } ?? true }
}

/// nil when either side has no comparable version.
func isUpdate(latest: String, installed: String, build: String?) -> Bool? {
    guard let new = Version(latest), let current = Version(installed) else { return nil }
    if current >= new { return false }
    // Office, Zoom, Sonos and OneDrive publish the build number as their version, some with other punctuation.
    if let build, build.contains("."), let buildVersion = Version(build) {
        let published = latest.prefix { $0 != "," }
        if build.filter(\.isNumber) == published.filter(\.isNumber) { return false }
        if buildVersion.numbers.first == new.numbers.first, buildVersion >= new { return false }
    }
    return true
}
