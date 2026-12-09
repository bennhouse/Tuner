import AppKit
import CoreAudio
import SwiftUI

if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run()) }
if CommandLine.arguments.contains("--list-inputs") {
    for d in HAL.inputDevices() {
        let t = HAL.get(d.id, kAudioDevicePropertyTransportType, UInt32(0))
        let fourcc = String(bytes: [24, 16, 8, 0].map { UInt8((t >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
        print("\(d.name) | uid \(d.uid) | transport \(fourcc) external \(d.external) | streams \(d.streams) | names \(d.channelNames) | default ch \(d.defaultChannel) | rate \(HAL.sampleRate(d.id))")
    }
    exit(0)
}

struct TunerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var store = Store.shared

    var body: some Scene {
        Window("Tuner", id: "main") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Input") {
                InputMenuItems()
                Divider()
                Menu("Reference Pitch") { ReferenceMenuItems() }
            }
            CommandGroup(after: .windowArrangement) {
                Toggle("Keep on Top", isOn: $store.onTop).keyboardShortcut("t", modifiers: [.command, .option])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let env = ProcessInfo.processInfo.environment
        MainActor.assumeIsolated {
            if let demo = env["TUNER_DEMO"] { Store.shared.setDemo(demo) } else { Store.shared.start() }
        }
        // nothing runs while the window can't be seen (covered, minimised, other Space)
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { note in
            // only the tuner's own window counts (menus and popups post this too)
            guard let w = note.object as? NSWindow, w.canBecomeMain else { return }
            MainActor.assumeIsolated { Store.shared.setVisible(w.occlusionState.contains(.visible) && !w.isMiniaturized) }
        }
        DispatchQueue.main.async {
            for w in NSApp.windows where w.canBecomeMain {
                w.isMovableByWindowBackground = true
                w.appearance = NSAppearance(named: .darkAqua)
                w.backgroundColor = .matteWindow
            }
            MainActor.assumeIsolated { Store.shared.applyOnTop() }
        }
        if let path = env["TUNER_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { Snapshot.write(path); exit(0) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

enum Snapshot {
    /// The window's content at 2x, without the traffic lights.
    static func write(_ path: String) {
        guard let w = NSApp.windows.first(where: { $0.canBecomeMain }), let v = w.contentView else { return }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

TunerApp.main()
