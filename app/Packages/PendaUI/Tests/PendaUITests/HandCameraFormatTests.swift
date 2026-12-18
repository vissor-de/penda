import Foundation
import PendaStudio
import Testing

/// Step HS3: the camera format the hands ask for, from fake device format lists.
@Suite("HandCameraFormatTests")
struct HandCameraFormatTests {
    typealias F = HandCameraFormat

    /// A FaceTime-like list: 30 fps only, from 640×480 to 1920×1080.
    static let only30 = [F(width: 640, height: 480, rates: [1...30]), F(width: 1280, height: 720, rates: [1...30]),
                         F(width: 1920, height: 1080, rates: [1...30])]
    /// A webcam with 60 fps at 720p and 1080p (and 30 fps at 4K).
    static let with60 = [F(width: 640, height: 480, rates: [5...60]), F(width: 1280, height: 720, rates: [5...30, 60...60]),
                         F(width: 1920, height: 1080, rates: [5...60]), F(width: 3840, height: 2160, rates: [5...30])]

    @Test func sixtyAt720pWhenOffered() {
        let choice = HandCameraFormats.choose(Self.with60)
        #expect(choice == HandCameraChoice(index: 1, fps: 60, range: 60...60))
        // 640×480 at 60 is too small for Vision; it is not taken.
        #expect(HandCameraFormats.choose([Self.with60[0], Self.only30[1]]) == HandCameraChoice(index: 1, fps: 30, range: 1...30))
    }

    @Test func thirtyWhenNothingRuns60() {
        #expect(HandCameraFormats.choose(Self.only30) == HandCameraChoice(index: 1, fps: 30, range: 1...30))
    }

    /// A 59.94 fps range counts as 60 (the app then uses the range's own frame duration).
    @Test func ntscRatesCount() {
        let formats = [F(width: 1280, height: 720, rates: [7.5...29.97, 59.94...59.94])]
        #expect(HandCameraFormats.choose(formats) == HandCameraChoice(index: 0, fps: 59.94, range: 59.94...59.94))
    }

    /// Only small formats, or only slow ones: the best there is; none: nil.
    @Test func fallbacks() {
        #expect(HandCameraFormats.choose([F(width: 640, height: 480, rates: [1...30]), F(width: 320, height: 240, rates: [1...30])])?.index == 0)
        #expect(HandCameraFormats.choose([F(width: 1280, height: 720, rates: [1...15])]) == HandCameraChoice(index: 0, fps: 15, range: 1...15))
        #expect(HandCameraFormats.choose([]) == nil)
    }

    /// The session header records the camera's format and rate, and reads it back.
    @Test func headerRecordsTheCamera() {
        let header = HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0), settings: HandTrackingSettings(),
                                        displayScale: 2, camera: .init(width: 1280, height: 720, fps: 59.94))
        let line = HandSession.encode(.header(header))
        #expect(line.contains("\"camera\":{\"width\":1280,\"height\":720,\"fps\":59.94}"), "\(line)")
        guard case let .header(decoded)? = HandSession.decode(line) else {
            Issue.record("no header")
            return
        }
        #expect(decoded.camera == header.camera)
        // Before HS3: none.
        let old = HandSession.encode(.header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0),
                                                                settings: HandTrackingSettings(), displayScale: 2)))
        #expect(!old.contains("camera"))
    }
}
