import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

/// Records one owned native window. Every card, account and clipboard is synthetic.
final class NativeScreencastTests: XCTestCase {
    @MainActor func testRecordSyntheticWindow() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_RECORD_NATIVE"] == "1" else {
            throw XCTSkip("Native recording is explicitly requested through the recording workflow")
        }
        guard #available(macOS 15.0, *) else { throw XCTSkip("Recording requires macOS 15") }
        guard CGPreflightScreenCaptureAccess() else {
            XCTFail("Screen Recording permission is unavailable for the runner")
            return
        }
        _ = NSApplication.shared
        _ = NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let build = try MediaBuild.load()
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName(), deviceID: "recording-fixture",
                             testVersion: build.version)
        XCTAssertEqual(model.updates.currentVersion, build.version)
        model.deviceName = "Тестовый Mac"
        model.sidebarCollapsed = false
        model.setSidebarWidth(230)
        model.paused = false
        try model.createCollection("Идеи", select: false)
        let noteID = UUID(), linkID = UUID(), imageID = UUID()
        let note = ClipContent(kind: .text, text: "Хорошие идеи стоит сохранить.\nВсё полезное — под рукой.",
                               source: "Заметки", deviceName: model.deviceName, fingerprint: "demo-note")
        model.change(.insert(note), clip: noteID)
        model.change(.insert(ClipContent(kind: .link, text: "https://example.org/design-notes",
                                        source: "Браузер", deviceName: model.deviceName, fingerprint: "demo-link")), clip: linkID)
        let image = NSImage(size: NSSize(width: 480, height: 320))
        image.lockFocus()
        NSColor(calibratedRed: 0.97, green: 0.83, blue: 0.61, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 480, height: 320).fill()
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: NSRect(x: 300, y: 170, width: 90, height: 90)).fill()
        NSColor(calibratedRed: 0.22, green: 0.39, blue: 0.39, alpha: 1).setFill()
        let hill = NSBezierPath()
        hill.move(to: .zero); hill.line(to: NSPoint(x: 0, y: 100))
        hill.curve(to: NSPoint(x: 480, y: 90), controlPoint1: NSPoint(x: 160, y: 260), controlPoint2: NSPoint(x: 320, y: 60))
        hill.line(to: NSPoint(x: 480, y: 0)); hill.close(); hill.fill()
        image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let picture = ClipContent(kind: .image, text: "Вечерняя палитра", source: "Просмотр",
                                  deviceName: model.deviceName, fingerprint: "demo-image", representations: ["public.png": png])
        model.change(.insert(picture), clip: imageID)
        model.selected = noteID

        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/screencast")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let movie = output.appendingPathComponent("lenta-native-ru.mp4")
        try? FileManager.default.removeItem(at: movie)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Lenta — синтетическая демонстрация"
        window.appearance = NSAppearance(named: .aqua)
        window.center()
        defer { window.orderOut(nil) }
        func show<V: View>(_ view: V, _ caption: String) {
            let body = VStack(spacing: 0) {
                Text(caption).font(.system(size: 17, weight: .medium)).padding(16)
                Divider()
                view.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: body.environment(\.locale, L10n.locale))
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
            window.contentView = host
            window.contentView?.layoutSubtreeIfNeeded()
        }
        let shelf = ClipboardView(model: model, paste: { _,_ in }, settings: {}, connectMac: {}, synchronize: {})
        show(shelf, "Lenta · нативный интерфейс · тестовые данные")
        window.orderFront(nil)
        try await pause(1)

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let owned = try XCTUnwrap(content.windows.first {
            $0.windowID == CGWindowID(window.windowNumber) &&
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        })
        let configuration = SCStreamConfiguration()
        configuration.width = 1280
        configuration.height = 720
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = false
        configuration.capturesAudio = false
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: owned),
                              configuration: configuration, delegate: nil)
        let movieConfiguration = SCRecordingOutputConfiguration()
        movieConfiguration.outputURL = movie
        movieConfiguration.outputFileType = .mp4
        movieConfiguration.videoCodecType = .h264
        let observer = NativeRecordingObserver()
        let recording = SCRecordingOutput(configuration: movieConfiguration, delegate: observer)
        try stream.addRecordingOutput(recording)
        try await stream.startCapture()
        do {
            for _ in 0..<100 {
                if observer.state.started || observer.state.error != nil { break }
                try await pause(0.05)
            }
            _ = try XCTUnwrap(observer.state.started ? true : nil, observer.state.error ?? "Recording did not start")
            try await pause(4)
            model.query = "идеи"
            try await pause(4)
            model.query = ""
            model.change(.favorite(true), clip: noteID)
            model.section = "Избранное"
            try await pause(4)
            model.section = "История"
            model.change(.collection("Идеи"), clip: linkID)
            model.section = "Идеи"
            try await pause(4)
            show(ClipPreviewView(content: picture, copy: {}, close: {}, fullscreen: {}), "Предпросмотр · изображение целиком")
            try await pause(7)
            model.section = "История"
            model.sidebarCollapsed = true
            show(shelf, "Компактное меню")
            try await pause(5)
            model.sidebarCollapsed = false
            show(shelf, "История, избранное и коллекции")
            try await pause(7)
            try await stream.stopCapture()
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        for _ in 0..<200 {
            if observer.state.finished || observer.state.error != nil { break }
            try await pause(0.05)
        }
        XCTAssertNil(observer.state.error)
        XCTAssertTrue(observer.state.finished)
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        XCTAssertGreaterThanOrEqual(duration, 34)
        XCTAssertLessThanOrEqual(duration, 40)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let frame = try generator.copyCGImage(at: CMTime(seconds: 3, preferredTimescale: 600), actualTime: nil)
        try XCTUnwrap(NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent("poster.png"))
        let manifest: [String: Any] = ["duration": duration, "width": 1280, "height": 720,
            "capture": "ScreenCaptureKit desktop-independent owned NSWindow", "audio": false,
            "source": ProcessInfo.processInfo.environment["GITHUB_SHA"] ?? "local",
            "fixture": "production native views in XCTest host; scripted model transitions",
            "fixture_version": model.updates.currentVersion, "fixture_build": build.build,
            "synthetic_data": true, "language": L10n.language.rawValue]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("manifest.json"))
        print("Native window recorded: \(duration) seconds, 1280x720, H.264 MP4")
    }

    @MainActor private func pause(_ seconds: Double) async throws {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

@available(macOS 15.0, *)
private final class NativeRecordingObserver: NSObject, SCRecordingOutputDelegate {
    private let lock = NSLock()
    private var started = false
    private var finished = false
    private var error: String?
    var state: (started: Bool, finished: Bool, error: String?) {
        lock.lock(); defer { lock.unlock() }
        return (started, finished, error)
    }
    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock(); defer { lock.unlock() }; started = true
    }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock(); defer { lock.unlock() }; finished = true
    }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        lock.lock(); defer { lock.unlock() }; self.error = error.localizedDescription
    }
}
