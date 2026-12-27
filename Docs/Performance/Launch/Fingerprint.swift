// Independent diagnostic. No app container access, no downloaded pages, no network.
import Foundation

struct Stamp: Codable, Equatable {
    let birth: Date?
    let changed: Date?
    let manifestChanged: Date?

    init(_ folder: URL) throws {
        let info = try folder.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let manifest = folder.appendingPathComponent("fixture.json", isDirectory: false)
        birth = info.creationDate
        changed = info.contentModificationDate
        manifestChanged = try manifest.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    var values: [Date] { [birth, changed, manifestChanged].compactMap { $0 } }
}

func check(_ dates: [Stamp], epoch: Bool) throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    if epoch {
        encoder.dateEncodingStrategy = .secondsSince1970
        decoder.dateDecodingStrategy = .secondsSince1970
    }
    let data = try encoder.encode(dates)
    let decoded = try decoder.decode([Stamp].self, from: data)
    let mismatch = zip(dates, decoded).filter { $0 != $1 }.count
    let errors = zip(dates.flatMap(\.values), decoded.flatMap(\.values)).map { abs($0.timeIntervalSince($1)) }
    precondition(errors.count == 3 * dates.count)
    print("epoch=\(epoch ? 1970 : 2001) directories=\(dates.count) mismatches=\(mismatch) "
          + "fields=\(errors.count) differing=\(errors.filter { $0 > 0 }.count) maxNs=\((errors.max() ?? 0) * 1e9)")
    if !epoch { precondition(dates == decoded) }
}

let files = FileManager.default
let root = files.temporaryDirectory.appendingPathComponent("EH-Fingerprint-" + UUID().uuidString, isDirectory: true)
try files.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? files.removeItem(at: root) }
var stamps = [Stamp]()
for number in 0..<256 {
    let folder = root.appendingPathComponent(String(number), isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data([1]).write(to: folder.appendingPathComponent("fixture.json", isDirectory: false))
    try Data([1]).write(to: folder.appendingPathComponent("page", isDirectory: false))
    stamps.append(try Stamp(folder))
}
try check(stamps, epoch: true)
try check(stamps, epoch: false)
