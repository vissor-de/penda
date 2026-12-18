import Combine
import Foundation
import Sparkle
import SwiftUI

/// Step RL1: Sparkle updates from the GitHub releases' appcast (SUFeedURL), checked daily.
/// The updater only starts once a real public key is in Info.plist: until scripts/sparkle-keys.sh
/// has been run, Check for Updates… stays off and nothing is shown at launch.
@MainActor
final class Updates: ObservableObject {
    static let placeholderKey = "SET_BY_sparkle-keys.sh"

    private let controller: SPUStandardUpdaterController
    @Published private(set) var canCheck = false

    init(bundle: Bundle = .main) {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        guard Self.hasKey(bundle) else { return }
        controller.startUpdater()
        controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
    }

    /// A real EdDSA public key: set, and not the placeholder.
    static func hasKey(_ bundle: Bundle) -> Bool {
        guard let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else { return false }
        return !key.isEmpty && key != placeholderKey
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}

/// The Penda menu's Check for Updates…, after About.
struct UpdateCommands: Commands {
    @ObservedObject var updates: Updates

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updates.checkForUpdates() }
                .disabled(!updates.canCheck)
        }
    }
}
