import CoreGraphics
import Foundation
import ImageIO
import PendaEngine

// MARK: - The artwork file (step 4.7)

/// What an artwork's package holds besides its simulation state: `Artwork.json`. The package
/// (`<uuid>.penda`, a folder Finder shows as one file) also holds `State.bin` (ArtworkSnapshot)
/// and `Thumbnail.png` (512 px on the long side).
public struct ArtworkInfo: Codable, Sendable, Equatable, Identifiable {
    public static let formatVersion = 1

    public var format = ArtworkInfo.formatVersion
    public var id: UUID
    public var name: String
    public var materialID: String
    public var width: Int
    public var height: Int
    /// The palette: pigment ids per ink slot, and the Dropper panel's weights by slot.
    public var pigments: [String]
    public var inkWeights: [Int: Float]
    /// The material's physics values and light, as the panels left them.
    public var material: MaterialParams
    /// The tool settings: the tool (its All tools entry), ink slot, brush and the other panels.
    public var tool: String
    public var inkSlot: Int
    public var brush: BrushSettings
    public var options: ToolOptions
    public var pattern: MarblingPattern
    /// Step HM2: the left hand's colour (sRGB 0xRRGGBB); the primary is in the state. Nil in
    /// files from before: the document's default secondary.
    public var secondaryColour: UInt32?
    public var created: Date
    public var modified: Date

    public init(id: UUID = UUID(), name: String, materialID: String, canvas: GridSize, pigments: [String],
                inkWeights: [Int: Float] = [:], material: MaterialParams, tool: String, inkSlot: Int,
                brush: BrushSettings, options: ToolOptions, pattern: MarblingPattern = .free,
                created: Date = Date(), modified: Date = Date()) {
        self.id = id
        self.name = name
        self.materialID = materialID
        width = canvas.width
        height = canvas.height
        self.pigments = pigments
        self.inkWeights = inkWeights
        self.material = material
        self.tool = tool
        self.inkSlot = inkSlot
        self.brush = brush
        self.options = options
        self.pattern = pattern
        self.created = created
        self.modified = modified
    }

    public var canvas: GridSize { GridSize(width: width, height: height) }
}

/// One artwork in the store.
public struct ArtworkRecord: Sendable, Equatable, Identifiable {
    public var info: ArtworkInfo
    public var url: URL
    public var id: UUID { info.id }

    public var thumbnailURL: URL { url.appendingPathComponent(ArtworkStore.thumbnailName) }
    public var stateURL: URL { url.appendingPathComponent(ArtworkStore.stateName) }
}

public enum ArtworkStoreError: Error, Equatable {
    case notFound
    case notAnArtwork
    case emptyName
}

/// The artworks, one `.penda` package each in Application Support/Penda/Artworks (step 4.7).
/// Every write goes to a new package beside the old one, which then replaces it, so a crash
/// mid-save leaves the last whole save.
public final class ArtworkStore: @unchecked Sendable {
    public static let fileExtension = "penda"
    public static let typeIdentifier = "pro.penda.artwork"
    static let infoName = "Artwork.json"
    static let stateName = "State.bin"
    static let thumbnailName = "Thumbnail.png"

    public let directory: URL
    private let lock = NSLock()
    private var records: [ArtworkRecord] = []

    /// `~/Library/Application Support/Penda/Artworks` (in the sandbox, the container's).
    public static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Penda/Artworks", isDirectory: true)
    }

    public init(directory: URL = ArtworkStore.defaultDirectory) {
        self.directory = directory
        reload()
    }

    /// The artworks, newest change first.
    public var artworks: [ArtworkRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public var isEmpty: Bool { artworks.isEmpty }

    public func record(_ id: UUID) -> ArtworkRecord? { artworks.first { $0.id == id } }

    /// Reads the folder again.
    public func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let found = urls.filter { $0.pathExtension == Self.fileExtension }.compactMap { url -> ArtworkRecord? in
            guard let info = try? Self.readInfo(at: url) else { return nil }
            return ArtworkRecord(info: info, url: url)
        }
        lock.lock()
        records = Self.sorted(found)
        lock.unlock()
    }

    static func sorted(_ records: [ArtworkRecord]) -> [ArtworkRecord] {
        records.sorted { $0.info.modified != $1.info.modified ? $0.info.modified > $1.info.modified : $0.info.name < $1.info.name }
    }

    static func readInfo(at url: URL) throws -> ArtworkInfo {
        let data = try Data(contentsOf: url.appendingPathComponent(infoName))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return try decoder.decode(ArtworkInfo.self, from: data)
    }

    static func encode(_ info: ArtworkInfo) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(info)
    }

    /// The package's place for an artwork.
    public func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).\(Self.fileExtension)", isDirectory: true)
    }

    // MARK: Names

    /// The name for a new canvas: "Untitled 1", "Untitled 2"… one past the highest in use.
    public func nextUntitledName() -> String {
        Self.nextUntitledName(after: artworks.map(\.info.name))
    }

    public static func nextUntitledName(after names: [String]) -> String {
        let used = names.compactMap { name -> Int? in
            guard name.hasPrefix("Untitled ") else { return nil }
            return Int(name.dropFirst("Untitled ".count))
        }
        return "Untitled \((used.max() ?? 0) + 1)"
    }

    // MARK: Writing

    /// Writes an artwork whole: its info, state and thumbnail. Safe from any thread.
    @discardableResult
    public func write(_ info: ArtworkInfo, state: Data, thumbnail: Data?) throws -> ArtworkRecord {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = url(for: info.id)
        let staging = directory.appendingPathComponent(".\(info.id.uuidString)-\(UUID().uuidString).saving", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try Self.encode(info).write(to: staging.appendingPathComponent(Self.infoName))
            try state.write(to: staging.appendingPathComponent(Self.stateName))
            if let thumbnail {
                try thumbnail.write(to: staging.appendingPathComponent(Self.thumbnailName))
            } else if fileManager.fileExists(atPath: target.appendingPathComponent(Self.thumbnailName).path) {
                try fileManager.copyItem(at: target.appendingPathComponent(Self.thumbnailName),
                                         to: staging.appendingPathComponent(Self.thumbnailName))
            }
            if fileManager.fileExists(atPath: target.path) {
                _ = try fileManager.replaceItemAt(target, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: target)
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        let record = ArtworkRecord(info: info, url: target)
        update(record)
        return record
    }

    /// Changes the info only (a rename), keeping the state and thumbnail.
    private func writeInfo(_ info: ArtworkInfo) throws -> ArtworkRecord {
        let target = url(for: info.id)
        try Self.encode(info).write(to: target.appendingPathComponent(Self.infoName), options: .atomic)
        let record = ArtworkRecord(info: info, url: target)
        update(record)
        return record
    }

    private func update(_ record: ArtworkRecord) {
        lock.lock()
        records.removeAll { $0.id == record.id }
        records = Self.sorted(records + [record])
        lock.unlock()
    }

    /// Renames an artwork (trimmed; empty is refused). Its place in the Gallery stays: a rename
    /// is not a change to the picture.
    @discardableResult
    public func rename(_ id: UUID, to name: String) throws -> ArtworkRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ArtworkStoreError.emptyName }
        guard var info = record(id)?.info else { throw ArtworkStoreError.notFound }
        info.name = trimmed
        return try writeInfo(info)
    }

    /// A copy with its own id, named "<name> copy", new from now.
    @discardableResult
    public func duplicate(_ id: UUID, now: Date = Date()) throws -> ArtworkRecord {
        guard let original = record(id) else { throw ArtworkStoreError.notFound }
        var info = original.info
        info.id = UUID()
        info.name = "\(original.info.name) copy"
        info.created = now
        info.modified = now
        let target = url(for: info.id)
        try FileManager.default.copyItem(at: original.url, to: target)
        return try writeInfo(info)
    }

    /// Moves an artwork to the Trash (recoverable there); returns where it went.
    @discardableResult
    public func delete(_ id: UUID) throws -> URL? {
        guard let record = record(id) else { throw ArtworkStoreError.notFound }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: record.url, resultingItemURL: &trashed)
        lock.lock()
        records.removeAll { $0.id == id }
        lock.unlock()
        return trashed as URL?
    }

    /// Writes a copy of an artwork's package at `destination` (File > Export Artwork File…).
    public func export(_ id: UUID, to destination: URL) throws {
        guard let record = record(id) else { throw ArtworkStoreError.notFound }
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: try temporaryCopy(of: record.url))
        } else {
            try fileManager.copyItem(at: record.url, to: destination)
        }
    }

    private func temporaryCopy(of url: URL) throws -> URL {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(Self.fileExtension)")
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }

    /// An artwork file opened from outside (Finder): the store's own if it is one, else a copy
    /// taken in with its own id (the file outside is left as it is).
    @discardableResult
    public func open(fileAt url: URL, now: Date = Date()) throws -> ArtworkRecord {
        guard var info = try? Self.readInfo(at: url),
              FileManager.default.fileExists(atPath: url.appendingPathComponent(Self.stateName).path) else {
            throw ArtworkStoreError.notAnArtwork
        }
        if let own = record(info.id), own.url.standardizedFileURL == url.standardizedFileURL { return own }
        info.id = UUID()
        info.modified = now
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: self.url(for: info.id))
        return try writeInfo(info)
    }

    // MARK: Reading

    public func state(of id: UUID) throws -> ArtworkSnapshot {
        guard let record = record(id) else { throw ArtworkStoreError.notFound }
        return try ArtworkSnapshot(data: Data(contentsOf: record.stateURL))
    }

    public func thumbnail(of id: UUID) -> CGImage? {
        guard let record = record(id),
              let source = CGImageSourceCreateWithURL(record.thumbnailURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Bytes on disk of an artwork's package.
    public func size(of id: UUID) -> Int {
        guard let record = record(id) else { return 0 }
        let names = [Self.infoName, Self.stateName, Self.thumbnailName]
        return names.reduce(0) { total, name in
            let path = record.url.appendingPathComponent(name).path
            return total + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0)
        }
    }
}

// MARK: - Dates

/// The Gallery's "Today", "Yesterday", "3 days ago", "Last week" (Gallery board).
public enum ArtworkDates {
    public static func relative(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...6: return "\(days) days ago"
        case 7...13: return "Last week"
        case 14...30: return "\(days / 7) weeks ago"
        default:
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
            return formatter.string(from: date)
        }
    }
}

// MARK: - Autosave

/// When an artwork is saved (step 4.7): `delay` after the last gesture ends (a new gesture's end
/// starts the wait again), or at once when leaving the Studio, going to the background or
/// quitting.
@MainActor
public final class Autosave {
    public let delay: Duration
    private let save: @MainActor () -> Void
    private var task: Task<Void, Never>?

    public init(delay: Duration = .seconds(2), save: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.save = save
    }

    /// A save is waiting.
    public var isPending: Bool { task != nil }

    /// A gesture ended (or undo, redo, a clear): the save waits `delay` from now.
    public func gestureEnded() {
        task?.cancel()
        task = Task { @MainActor [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            task = nil
            save()
        }
    }

    /// Saves now (leaving the Studio, the background, quitting); a waiting save is done by it.
    public func saveNow() {
        cancel()
        save()
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
