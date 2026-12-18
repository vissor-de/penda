// Step 4.10: the camera's states (Camera, CameraDenied, NoCamera, CameraLost, HandNotSeen), the
// hands guide (GuideHands1–3), two hands on the canvas (one pinching) and Settings > Hands.

import AppKit
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

@MainActor
func render410(to output: URL) throws {
    let window = PendaTokens.Layout.boardWindow
    let picture = try canvasFrame(scene: "strokes", material: "water")
    let actions = HandsSpecs.Actions()
    func file(_ name: String) -> URL { output.appendingPathComponent("\(name).png") }

    // The dialogs, over the studio.
    for (state, name) in [(CameraState.asking, "camera"), (.denied, "camera-denied"), (.noCamera, "no-camera")] {
        try write(studio49(picture: picture) {
            $0.hands = HandsSpecs.chip(state, left: nil, right: nil, leftHanded: false)
            $0.handsOverlay.dialog = HandsSpecs.dialog(state, actions: actions)
        }, size: window, to: file(name))
    }

    // The camera unplugged mid-session.
    try write(studio49(picture: picture) {
        $0.hands = HandsSpecs.chip(.lost, left: nil, right: nil, leftHanded: false)
        $0.handsOverlay.lost = HandsSpecs.lost(.lost, actions: actions)
    }, size: window, to: file("camera-lost"))

    // No hand for 3 s, in full screen as the board shows it; left-handed, so it asks for the left.
    try write(studio49(picture: picture) {
        $0.fullScreen = .rest
        $0.hands = HandsSpecs.chip(.running, left: nil, right: nil, leftHanded: true)
        $0.handsOverlay.hint = SettingsSpecs.handNotSeen(leftHanded: true)
    }, size: window, to: file("hand-not-seen"))

    // The hands guide: show a hand, pinch (the Dropper), pinch and move (the Finger).
    var guide = HandsGuideFlow(dropperWorks: true, fingerWorks: true)
    try write(studio49(picture: try blankWater(), title: "Untitled", tool: .dropper) {
        $0.hands = HandsSpecs.chip(.running, left: nil, right: nil, leftHanded: false)
        $0.guide = SettingsSpecs.handsGuide(guide, skip: {})
        $0.handsOverlay.showTarget = true
    }, size: window, to: file("hands-guide-1"))
    let seen = HandOutput(hand: .right, contactID: 1, position: SIMD2(0.5, 0.3), isInside: true, isPinching: false,
                          pressure: 0, event: .hover)
    guide.frame([seen])
    try write(studio49(picture: try blankWater(), title: "Untitled", tool: .dropper) {
        $0.hands = HandsSpecs.chip(.running, left: nil, right: .pinching, leftHanded: false)
        $0.guide = SettingsSpecs.handsGuide(guide, skip: {})
        $0.handsOverlay.pointers = HandPointers(pointers: [.init(id: "right", position: CGPoint(x: 0.5, y: 0.3), isPinching: true)])
    }, size: window, to: file("hands-guide-2"))
    var touch = seen
    touch.event = .touch
    guide.frame([touch])
    try write(studio49(picture: picture, tool: .finger) {
        $0.hands = HandsSpecs.chip(.running, left: nil, right: .seen, leftHanded: false)
        $0.guide = SettingsSpecs.handsGuide(guide, skip: {})
        $0.handsOverlay.pointers = HandPointers(pointers: [.init(id: "right", position: CGPoint(x: 0.4, y: 0.6), isPinching: false)])
    }, size: window, to: file("hands-guide-3"))

    // Two hands on the canvas: the left pinching (dropping ink), the right hovering.
    try write(studio49(picture: picture) {
        $0.hands = HandsSpecs.chip(.running, left: .pinching, right: .seen, leftHanded: false)
        $0.handsOverlay.pointers = HandPointers(pointers: [
            .init(id: "left", position: CGPoint(x: 0.34, y: 0.46), isPinching: true),
            .init(id: "right", position: CGPoint(x: 0.68, y: 0.56), isPinching: false),
        ])
    }, size: window, to: file("studio-hands"))

    // Settings > Hands.
    var settings = AppSettings()
    settings.handsAtLaunch = true
    let rows = SettingsSpecs.rows(.hands, settings: settings, tier: .high, exportFolder: "Pictures › Penda",
                                  systemReducesMotion: false, cameras: [("built-in", "Built-in camera")],
                                  actions: SettingsSpecs.Actions())
    try write(over(studio49(picture: picture), SettingsDialog(spec: SettingsSpec(tab: .hands, rows: rows))), size: window,
              to: file("settings-hands"))
}
