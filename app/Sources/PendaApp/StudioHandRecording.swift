import AppKit
import PendaEngine
import PendaStudio
import PendaUI

/// Step HR2: hand sessions record by themselves. While ~/Desktop/Penda/debug/sessions/ exists
/// (checked at launch, in the real home, not the sandbox's container), a session starts when the
/// camera starts and ends when hands go off, the camera is lost, the studio closes or Penda
/// quits. Sessions under 2 seconds are dropped; the newest 20 are kept. Nothing shows on screen.
/// docs/19-hand-sessions.md.
extension StudioModel {
    /// A session this short is not kept.
    static let handSessionMinimum: TimeInterval = 2
    /// The newest this many sessions stay in the folder.
    static let handSessionsKept = 20

    /// The sessions folder, when it exists at launch; nil, nothing is recorded.
    static let handSessionsFolder: URL? = {
        let folder = realHome.appending(path: "Desktop/Penda/debug/sessions", directoryHint: .isDirectory)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return folder
    }()

    /// The person's real home (the sandbox's is its container).
    private static var realHome: URL {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
    }

    /// The camera started: a session begins (one at a time; a camera switch keeps it going).
    func startHandSession() {
        guard let folder = Self.handSessionsFolder, !handCamera.recorder.isRecording else { return }
        let now = Date()
        let info = Bundle.main.infoDictionary
        let app = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let header = HandSession.Header(app: app, date: now, settings: appSettings.handTracking,
                                        displayScale: Double(canvasGeometry?.displayScale ?? NSScreen.main?.backingScaleFactor ?? 2),
                                        homes: appSettings.homes, camera: handCamera.mode)
        feedRecordingLayout()
        feedRecordingQuality()
        handCamera.recorder.start(url: folder.appending(path: HandSessionWriter.fileName(for: now)), header: header) {}
    }

    /// Hands off, the camera lost, the studio closed: the session ends. `wait`: Penda is quitting,
    /// so the file is finished before this returns.
    func endHandSession(wait: Bool = false) {
        handCamera.recorder.stop(minimumLength: Self.handSessionMinimum, keepNewest: Self.handSessionsKept, wait: wait)
    }

    /// The window and zoom go with each recorded layout line.
    func feedRecordingLayout() {
        guard Self.handSessionsFolder != nil else { return }
        let window = canvasGeometry?.window ?? .zero
        let percent = Double(shownZoomPercent)
        handCamera.update { inputs in
            inputs.window = window
            inputs.zoomPercent = percent
        }
    }
}
