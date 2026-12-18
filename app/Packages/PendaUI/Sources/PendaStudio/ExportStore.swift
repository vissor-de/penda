import Foundation
import PendaEngine
import PendaUI

/// What the Machine section makes (ExportMachine board): a relief or vectors. The board's
/// Separations, 3MF and Height map are not built.
public enum MachineOutput: String, Sendable, Codable, CaseIterable {
    case relief
    case vectors

    public var title: String { self == .relief ? "Relief" : "Vectors" }
}

/// One export as run: what it makes, with its settings (step 4.8). Export again repeats it.
public enum ExportRequest: Sendable, Equatable, Codable {
    case picture(PictureSettings)
    case vectors(VectorSettings)
    case relief(ReliefSettings)

    public var fileExtension: String {
        switch self {
        case let .picture(settings): settings.format.fileExtension
        case .vectors: "svg"
        case .relief: "stl"
        }
    }

    /// The format's name for the folder it is remembered by.
    public var formatKey: String { fileExtension }
}

/// The Export sheet's choices, kept between exports and launches.
public struct ExportChoices: Sendable, Equatable, Codable {
    public var tab: ExportTab = .image
    public var image = PictureSettings()
    public var print: PictureSettings = {
        var settings = PictureSettings()
        settings.size = .paper(.a3)
        settings.dpi = 300
        settings.format = .pdf
        return settings
    }()
    public var machine: MachineOutput = .relief
    public var vectors = VectorSettings()
    public var relief = ReliefSettings()

    public init() {}

    /// The export the sheet's section and choices describe.
    public var request: ExportRequest {
        switch tab {
        case .image: .picture(image)
        case .print: .picture(print)
        case .machine: machine == .relief ? .relief(relief) : .vectors(vectors)
        }
    }
}

/// Where exports go and what was last exported (step 4.8): a folder per format (default
/// ~/Pictures/Penda), kept as security-scoped bookmarks; the sheet's choices; the last request.
public final class ExportStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "export.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    /// ~/Pictures/Penda in the user's own home (not the sandbox's container).
    public static var defaultFolder: URL {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Pictures").appendingPathComponent("Penda")
    }

    private func load<Value: Decodable>(_ key: String, as type: Value.Type) -> Value? {
        guard let data = defaults.data(forKey: prefix + key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save(_ value: some Encodable, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: prefix + key) }
    }

    public var choices: ExportChoices {
        get { load("choices", as: ExportChoices.self) ?? ExportChoices() }
        set { save(newValue, "choices") }
    }

    /// The last export run, for Export again; nil before the first.
    public var last: ExportRequest? {
        get { load("last", as: ExportRequest.self) }
        set { if let newValue { save(newValue, "last") } else { defaults.removeObject(forKey: prefix + "last") } }
    }

    /// The folder `format` exports go to: the one chosen last for it, else Settings' export
    /// folder, else ~/Pictures/Penda.
    public func folder(for format: String) -> URL {
        guard let data = defaults.data(forKey: prefix + "folder." + format) else { return exportFolder }
        return resolve(data) ?? exportFolder
    }

    /// Settings' export folder (step 4.9): where every format goes until another folder is chosen
    /// for it in Export; ~/Pictures/Penda until one is set.
    public var exportFolder: URL {
        defaults.data(forKey: prefix + "folder.default").flatMap(resolve) ?? Self.defaultFolder
    }

    /// Sets Settings' export folder; the folders chosen per format are let go, so every export
    /// goes there.
    public func setExportFolder(_ folder: URL) {
        guard let data = bookmark(folder) else { return }
        defaults.set(data, forKey: prefix + "folder.default")
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix + "folder.") && key != prefix + "folder.default" {
            defaults.removeObject(forKey: key)
        }
    }

    private func bookmark(_ folder: URL) -> Data? {
        (try? folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
    }

    private func resolve(_ data: Data) -> URL? {
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
                               bookmarkDataIsStale: &stale) {
            return url
        }
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
            return url
        }
        return nil
    }

    /// Remembers `folder` for `format` (a security-scoped bookmark, so it opens again next launch).
    public func setFolder(_ folder: URL, for format: String) {
        if let data = bookmark(folder) { defaults.set(data, forKey: prefix + "folder." + format) }
    }

    /// A folder as the sheet says it: "Pictures › Penda", or the last two parts of its path.
    public static func displayName(_ folder: URL, separator: String = " › ") -> String {
        let parts = folder.standardizedFileURL.pathComponents.filter { $0 != "/" }
        return parts.suffix(2).joined(separator: separator)
    }
}
