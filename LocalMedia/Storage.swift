import Foundation
import CryptoKit
import Darwin

struct Journal: Codable {
    var version = 1
    let id: UUID
    var state: String
    var destinationID: String? = nil
}
final class JobStorage: @unchecked Sendable {
    let root: URL
    init(root: URL? = nil) {
        self.root = (root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalMediaJobs", isDirectory: true)).resolvingSymlinksInPath()
    }
    func make() throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        let id = UUID()
        // Directory name is the sole ownership token; journal must match it.
        let owned = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false)
        try state(owned, "inspecting")
        return owned
    }
    func state(_ dir: URL, _ state: String, destinationID: String? = nil) throws {
        guard let id = UUID(uuidString: dir.lastPathComponent), isOwnedPath(dir) else { throw MediaFailure.invalid("Invalid job ownership") }
        try JSONEncoder().encode(Journal(id: id, state: state, destinationID: destinationID)).write(to: dir.appendingPathComponent("journal.json"), options: .atomic)
    }
    func isOwnedPath(_ dir: URL) -> Bool {
        dir.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL &&
        dir.resolvingSymlinksInPath().standardizedFileURL == dir.standardizedFileURL &&
        UUID(uuidString: dir.lastPathComponent) != nil
    }
    private func journal(_ dir: URL) -> Journal? {
        guard isOwnedPath(dir) else { return nil }
        let file = dir.appendingPathComponent("journal.json")
        guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
              values.isSymbolicLink != true, values.isRegularFile == true,
              let size = values.fileSize, size <= 65536,
              let data = try? Data(contentsOf: file),
              let j = try? JSONDecoder().decode(Journal.self, from: data),
              j.version == 1, j.id.uuidString == dir.lastPathComponent else { return nil }
        return j
    }
    func clean(_ dir: URL) throws {
        guard journal(dir) != nil else { throw MediaFailure.invalid("Cleanup refused: ownership not verified") }
        try FileManager.default.removeItem(at: dir)
    }
    func recover() -> String? {
        var interrupted = 0, uncertain = 0, deletionUncertain = 0
        for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let j = journal(dir) else { continue }
            if j.state == "exporting" { uncertain += 1 }
            if j.state == "deleting" { deletionUncertain += 1 }
            interrupted += 1
            try? clean(dir)
        }
        return interrupted == 0 ? nil : "Recovered \(interrupted) interrupted job(s). \(uncertain) save(s) may have committed: check the destination before retrying. \(deletionUncertain) replacement operation(s) may have committed. No save or deletion is automatically replayed."
    }
    static func size(_ url: URL) throws -> Int64 {
        let v = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, let n = v.fileSize, n > 0 else { throw MediaFailure.invalid("Not a nonempty regular file") }
        return Int64(n)
    }
    static func budget(at url: URL, bytes: Int64) throws {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        guard let free = attrs[.systemFreeSize] as? NSNumber, free.int64Value > bytes else { throw MediaFailure.disk }
    }
    static func hash(_ url: URL, stop: StopFlag) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try stop.check()
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func copy(_ source: URL, to target: URL, stop: StopFlag) throws {
        guard !FileManager.default.fileExists(atPath: target.path) else { throw MediaFailure.invalid("Destination already exists") }
        let input = try FileHandle(forReadingFrom: source); defer { try? input.close() }
        // POSIX O_EXCL ensures a collision never truncates an existing destination.
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw MediaFailure.invalid("Cannot create a new destination file") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? output.close() }
        while true {
            try stop.check()
            let data = try input.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            try budget(at: target.deletingLastPathComponent(), bytes: Int64(data.count) + 16 * 1024 * 1024)
            try output.write(contentsOf: data)
        }
        try output.synchronize()
    }
}
