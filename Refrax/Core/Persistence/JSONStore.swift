import Foundation

/// A record that a `JSONStore` can save: it has a stable identity and can be encoded.
protocol StoredRecord: Codable {
    /// Stable key that identifies the record (a UUID string, or a natural key such as a host).
    var storeKey: String { get }
}

/// File-backed store for one record type, used on macOS versions without SwiftData.
///
/// All records for a type live in one JSON file under Application Support.
/// Reads are served from memory; every mutation rewrites the file atomically.
/// Not thread-safe on its own: callers should use it from one actor (the main actor).
final class JSONStore<Record: StoredRecord> {
    private(set) var records: [Record] = []
    private let fileURL: URL

    init(fileName: String, directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("Refrax", isDirectory: true)
        self.fileURL = base.appendingPathComponent("\(fileName).json")
        self.records = load()
    }

    // MARK: - Reads

    func fetch(where predicate: (Record) -> Bool = { _ in true }) -> [Record] {
        records.filter(predicate)
    }

    func first(where predicate: (Record) -> Bool) -> Record? {
        records.first(where: predicate)
    }

    func record(key: String) -> Record? {
        records.first { $0.storeKey == key }
    }

    // MARK: - Writes

    /// Inserts a new record, or replaces the existing one with the same id.
    func upsert(_ record: Record) {
        if let index = records.firstIndex(where: { $0.storeKey == record.storeKey }) {
            records[index] = record
        } else {
            records.append(record)
        }
        save()
    }

    func delete(key: String) {
        records.removeAll { $0.storeKey == key }
        save()
    }

    func deleteAll(where predicate: (Record) -> Bool) {
        records.removeAll(where: predicate)
        save()
    }

    // MARK: - Disk

    private func load() -> [Record] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            return try JSONDecoder().decode([Record].self, from: data)
        } catch {
            // Keep the unreadable file so nothing is lost, then start empty.
            let backup = fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            return []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Logger.error("JSONStore save failed for \(fileURL.lastPathComponent): \(error)", category: Logger.navigation)
        }
    }
}
