import Foundation
import os

/// Appends plain-text lines to Application Support/Penda/logs/engine.log.
/// Writes happen on a private serial queue so the render loop never touches the disk.
final class EngineLog: Sendable {
    static let logger = Logger(subsystem: "pro.penda.app", category: "engine")

    let fileURL: URL
    private let handle: FileHandle?
    private let queue = DispatchQueue(label: "pro.penda.engine.log", qos: .utility)

    init() {
        let fileManager = FileManager.default
        let supportDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let logsDirectory = supportDirectory
            .appending(path: "Penda", directoryHint: .isDirectory)
            .appending(path: "logs", directoryHint: .isDirectory)
        fileURL = logsDirectory.appending(path: "engine.log", directoryHint: .notDirectory)

        var openedHandle: FileHandle?
        do {
            try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) {
                fileManager.createFile(atPath: fileURL.path(percentEncoded: false), contents: nil)
            }
            let fileHandle = try FileHandle(forWritingTo: fileURL)
            try fileHandle.seekToEnd()
            openedHandle = fileHandle
        } catch {
            Self.logger.error("Could not open engine log at \(self.fileURL.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        handle = openedHandle

        Self.logger.notice("Engine log: \(self.fileURL.path(percentEncoded: false), privacy: .public)")
    }

    func append(_ line: String) {
        append { line }
    }

    /// Builds the line on the log queue, so formatting never runs on the caller's thread.
    func append(_ makeLine: @escaping @Sendable () -> String) {
        guard let handle else { return }
        queue.async {
            do {
                try handle.write(contentsOf: Data((makeLine() + "\n").utf8))
            } catch {
                Self.logger.error("Could not write engine log: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func timestamp(_ date: Date = .now) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }
}
