// Mavka — a menu bar screen recorder that captures the video's own audio
// digitally (via ScreenCaptureKit), never the microphone or the speakers.
//
// Hotkeys: ⌃⌥⌘R starts / stops recording (full display under the mouse, or the
//          selected area);  ⌃⌥⌘A selects an area of the screen to record.

import AppKit
import AVFoundation
import Carbon.HIToolbox
import ScreenCaptureKit
import ServiceManagement

// MARK: - Preferences

enum Prefs {
    private static let d = UserDefaults.standard

    /// 0 = record until stopped.
    static var durationSeconds: Int {
        get { d.integer(forKey: "durationSeconds") }
        set { d.set(newValue, forKey: "durationSeconds") }
    }
    static var showCursor: Bool {
        get { d.object(forKey: "showCursor") as? Bool ?? false }
        set { d.set(newValue, forKey: "showCursor") }
    }
    static var playSounds: Bool {
        get { d.object(forKey: "playSounds") as? Bool ?? true }
        set { d.set(newValue, forKey: "playSounds") }
    }
    /// true = record only the selected area; false = the full display.
    static var useArea: Bool {
        get { d.bool(forKey: "useArea") && area != nil }
        set { d.set(newValue, forKey: "useArea") }
    }
    static var startAfterSelecting: Bool {
        get { d.bool(forKey: "startAfterSelecting") }
        set { d.set(newValue, forKey: "startAfterSelecting") }
    }
    /// Selected area: display + rect in that display's points, top-left origin.
    static var area: SavedArea? {
        get {
            guard let a = d.dictionary(forKey: "area"),
                  let id = a["display"] as? Int,
                  let x = a["x"] as? Double, let y = a["y"] as? Double,
                  let w = a["w"] as? Double, let h = a["h"] as? Double else { return nil }
            return SavedArea(displayID: CGDirectDisplayID(id), rect: CGRect(x: x, y: y, width: w, height: h))
        }
        set {
            guard let a = newValue else { d.removeObject(forKey: "area"); return }
            d.set(["display": Int(a.displayID), "x": Double(a.rect.minX), "y": Double(a.rect.minY),
                   "w": Double(a.rect.width), "h": Double(a.rect.height)], forKey: "area")
        }
    }
    static var outputFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mavka", isDirectory: true)
    }
}

struct SavedArea {
    var displayID: CGDirectDisplayID
    var rect: CGRect   // points, top-left origin, relative to the display
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    /// Converts a display-local, top-left-origin rect to global Cocoa coordinates.
    func globalRect(fromDisplayRect r: CGRect) -> NSRect {
        NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    /// Converts a screen-local, bottom-left-origin rect to display-local, top-left origin.
    func displayRect(fromLocalRect r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: frame.height - r.maxY, width: r.width, height: r.height)
    }
    func pixelSizeString(_ r: CGRect) -> String {
        "\(Int(r.width * backingScaleFactor)) × \(Int(r.height * backingScaleFactor))"
    }
}

func formatDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

func describeDuration(_ seconds: Int) -> String {
    if seconds == 0 { return "Until I stop it" }
    if seconds < 60 { return "\(seconds) sec" }
    if seconds % 3600 == 0 { return "\(seconds / 3600) h" }
    if seconds % 60 == 0 { return "\(seconds / 60) min" }
    return formatDuration(seconds)
}

// MARK: - Recorder (ScreenCaptureKit)

enum RecorderError: LocalizedError {
    case noDisplay
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display available to record."
        }
    }
}

@MainActor
final class Recorder: NSObject {
    private var stream: SCStream?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var isStopping = false
    private let sampleQueue = DispatchQueue(label: "mavka.samples")

    private(set) var fileURL: URL?
    private(set) var lastError: Error?

    /// Called on the main actor when the system ends the capture on its own
    /// (e.g. the user clicked "Stop" in the macOS screen-sharing indicator).
    var onUnexpectedStop: ((Error?) -> Void)?

    var isRecording: Bool { stream != nil }

    /// Starts recording the given display (video + system audio, no microphone).
    /// Returns the URL of the file being written.
    /// `sourceRect` (display points, top-left origin) limits the capture to an area; nil = full display.
    func start(displayID: CGDirectDisplayID?, sourceRect: CGRect?, showCursor: Bool,
               folder: URL, baseName: String) async throws -> URL {
        lastError = nil
        isStopping = false

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw RecorderError.noDisplay
        }

        // Exclude this app's own windows (the REC overlay) from the video.
        let ownApp = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])

        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        let full = CGRect(origin: .zero, size: filter.contentRect.size)
        var region = full
        if let r = sourceRect?.integral.intersection(full), !r.isNull, r.width >= 16, r.height >= 16 {
            region = r
        }
        // H.264 needs even pixel dimensions.
        let pxW = Int(region.width * scale) & ~1
        let pxH = Int(region.height * scale) & ~1
        if region != full {
            config.sourceRect = CGRect(x: region.minX, y: region.minY,
                                       width: CGFloat(pxW) / scale, height: CGFloat(pxH) / scale)
        }
        config.width = pxW
        config.height = pxH
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 6
        config.showsCursor = showCursor
        // Audio: taken digitally from the apps' output — not the mic, not the speakers.
        config.capturesAudio = true
        config.captureMicrophone = false
        config.excludesCurrentProcessAudio = true   // our own start/stop sounds stay out
        config.sampleRate = 48_000
        config.channelCount = 2

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        // No-op outputs keep the stream's pipelines active; the file is written by SCRecordingOutput.
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)

        let recConfig = SCRecordingOutputConfiguration()
        let useMP4 = recConfig.availableOutputFileTypes.contains(.mp4)
        recConfig.outputFileType = useMP4 ? .mp4 : .mov
        recConfig.videoCodecType = .h264

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = uniqueURL(in: folder, baseName: baseName, ext: useMP4 ? "mp4" : "mov")
        recConfig.outputURL = url

        let output = SCRecordingOutput(configuration: recConfig, delegate: self)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()

        self.stream = stream
        self.fileURL = url
        return url
    }

    /// Stops the capture and waits until the file is fully written.
    func stop() async {
        guard let stream else { return }
        isStopping = true
        self.stream = nil
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            finishContinuation = c
            Task {
                do { try await stream.stopCapture() } catch { NSLog("Mavka: stopCapture error: \(error)") }
            }
            // Safety net in case the "finished" callback never arrives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.resumeFinish() }
        }
    }

    private func resumeFinish() {
        if let c = finishContinuation {
            finishContinuation = nil
            c.resume()
        }
    }

    private func uniqueURL(in folder: URL, baseName: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(baseName).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(baseName) (\(n)).\(ext)")
            n += 1
        }
        return url
    }
}

extension Recorder: SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Intentionally empty — SCRecordingOutput writes the file.
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard !self.isStopping, self.stream != nil else { return }
            self.stream = nil
            self.onUnexpectedStop?(error)
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.resumeFinish() }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            self.lastError = error
            self.resumeFinish()
        }
    }
}

// MARK: - On-screen overlay (visible over full-screen video, excluded from the recording)

@MainActor
final class HUD {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, dotColor: NSColor?, on screen: NSScreen?, for seconds: Double = 1.8) {
        hideWork?.cancel()
        panel?.orderOut(nil)

        let label = NSTextField(labelWithString: (dotColor != nil ? "●  " : "") + text)
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.textColor = .white
        if let dotColor {
            let attr = NSMutableAttributedString(string: label.stringValue,
                                                 attributes: [.font: label.font!, .foregroundColor: NSColor.white])
            attr.addAttribute(.foregroundColor, value: dotColor, range: NSRange(location: 0, length: 1))
            label.attributedStringValue = attr
        }
        label.sizeToFit()

        let pad: CGFloat = 22
        let size = NSSize(width: label.frame.width + pad * 2, height: label.frame.height + 24)
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        view.layer?.cornerRadius = 14
        label.frame.origin = NSPoint(x: pad, y: (size.height - label.frame.height) / 2)
        view.addSubview(label)

        let frame = (screen ?? NSScreen.main)?.frame ?? .zero
        let origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 60)
        let p = NSPanel(contentRect: NSRect(origin: origin, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = view
        p.alphaValue = 1
        p.orderFrontRegardless()
        panel = p

        let work = DispatchWorkItem { [weak self, weak p] in
            guard let p else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                p.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    p.orderOut(nil)
                    if self?.panel === p { self?.panel = nil }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

// MARK: - Area selection overlay

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    var rect: NSRect?
    var scale: CGFloat = 2
    var onFinish: ((NSRect?) -> Void)?

    private enum Drag { case none, creating(NSPoint), moving(NSPoint, NSRect) }
    private var drag: Drag = .none

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let r = rect { addCursorRect(r, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let r = rect, r.contains(p) { onFinish?(r.integral); return }
        if let r = rect, r.contains(p) {
            drag = .moving(p, r)
        } else {
            drag = .creating(p)
            rect = nil
        }
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .creating(let s):
            let r = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
            rect = r.intersection(bounds)
        case .moving(let s, let r0):
            var r = r0.offsetBy(dx: p.x - s.x, dy: p.y - s.y)
            r.origin.x = min(max(r.minX, 0), bounds.width - r.width)
            r.origin.y = min(max(r.minY, 0), bounds.height - r.height)
            rect = r
        case .none: break
        }
        changed()
    }

    override func mouseUp(with event: NSEvent) {
        if let r = rect, r.width < 16 || r.height < 16 { rect = nil }
        drag = .none
        changed()
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: onFinish?(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let r = rect { onFinish?(r.integral) } else { NSSound.beep() }
        default: super.keyDown(with: event)
        }
    }

    private func changed() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        bounds.fill()
        if let r = rect {
            // Nearly (not fully) transparent so clicks inside still reach this window.
            NSColor.black.withAlphaComponent(0.01).setFill()
            r.fill(using: .copy)
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            path.lineWidth = 2
            path.stroke()
            let size = "\(Int(r.width * scale)) × \(Int(r.height * scale))"
            let below = NSPoint(x: r.midX, y: r.minY - 18)
            let above = NSPoint(x: r.midX, y: r.maxY + 18)
            drawPill(size, center: r.minY > 40 ? below : above, fontSize: 13)
        }
        let hint = rect == nil
            ? "Drag to select the area to record   ·   Esc to cancel"
            : "Return or double-click to confirm   ·   Drag inside to move   ·   Drag outside to redo   ·   Esc to cancel"
        drawPill(hint, center: NSPoint(x: bounds.midX, y: bounds.maxY - 80), fontSize: 15)
    }

    private func drawPill(_ text: String, center: NSPoint, fontSize: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let ts = s.size()
        let box = NSRect(x: center.x - ts.width / 2 - 14, y: center.y - ts.height / 2 - 7,
                         width: ts.width + 28, height: ts.height + 14)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: NSPoint(x: box.minX + 14, y: box.minY + 7))
    }
}

@MainActor
final class AreaSelector {
    private var panel: NSPanel?
    var isActive: Bool { panel != nil }

    /// `initial` and the result are in screen-local coordinates (bottom-left origin).
    func begin(on screen: NSScreen, initial: NSRect?, completion: @escaping (NSRect?) -> Void) {
        guard panel == nil else { return }
        let p = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.scale = screen.backingScaleFactor
        view.rect = initial
        view.onFinish = { [weak self] r in
            self?.close()
            completion(r)
        }
        p.contentView = view
        p.setFrame(screen.frame, display: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
        panel = p
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Red frame drawn just outside the recorded area (not part of the recording).
@MainActor
final class AreaFrame {
    private var panel: NSPanel?

    func show(around globalRect: NSRect) {
        hide()
        let inset: CGFloat = 4
        let frame = globalRect.insetBy(dx: -inset, dy: -inset)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.systemRed.cgColor
        v.layer?.borderWidth = 3
        v.layer?.cornerRadius = 3
        p.contentView = v
        p.orderFrontRegardless()
        panel = p
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum State { case idle, starting, recording, stopping }

    private var statusItem: NSStatusItem!
    private let recorder = Recorder()
    private let hud = HUD()
    private var state: State = .idle
    private var startDate: Date?
    private var tickTimer: Timer?
    private var autoStopWork: DispatchWorkItem?
    private var recordingScreen: NSScreen?
    private var lastRecording: URL?
    private let selector = AreaSelector()
    private let areaFrame = AreaFrame()
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var failedHotKeys: [String] = []

    private static let hotKeyRecord: UInt32 = 1
    private static let hotKeySelect: UInt32 = 2

    private let presets = [0, 30, 60, 5 * 60, 10 * 60, 30 * 60, 60 * 60]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusItem()

        recorder.onUnexpectedStop = { [weak self] error in self?.handleUnexpectedStop(error) }
        registerHotKey()

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: Hotkeys (⌃⌥⌘R, ⌃⌥⌘A) — Carbon hotkeys need no Accessibility permission.

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let me = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { me.hotKeyPressed(id) } }
            return noErr
        }, 1, &spec, selfPtr, nil)

        let mods = UInt32(cmdKey | optionKey | controlKey)
        for (key, id, name) in [(kVK_ANSI_R, Self.hotKeyRecord, "⌃⌥⌘R"), (kVK_ANSI_A, Self.hotKeySelect, "⌃⌥⌘A")] {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x434C_5243), id: id) // 'CLRC'
            let status = RegisterEventHotKey(UInt32(key), mods, hkID, GetApplicationEventTarget(), 0, &ref)
            hotKeyRefs.append(ref)
            if status != noErr {
                failedHotKeys.append(name)
                NSLog("Mavka: could not register \(name) (status \(status)) — already used by another app?")
            }
        }
    }

    private func hotKeyPressed(_ id: UInt32) {
        switch id {
        case Self.hotKeyRecord: toggle()
        case Self.hotKeySelect: selectArea()
        default: break
        }
    }

    // MARK: Area selection

    @objc private func selectArea() {
        guard state == .idle, !selector.isActive else { return }
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main
        else { return }

        var initial: NSRect?
        if let a = Prefs.area, a.displayID == screen.displayID {
            let g = screen.globalRect(fromDisplayRect: a.rect)
            initial = g.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        }

        selector.begin(on: screen, initial: initial) { [weak self] local in
            guard let self, let local, let id = screen.displayID else { return }
            let rect = screen.displayRect(fromLocalRect: local)
            Prefs.area = SavedArea(displayID: id, rect: rect)
            Prefs.useArea = true
            if Prefs.startAfterSelecting {
                Task { await self.start() }
            } else {
                self.hud.show("Area set · \(screen.pixelSizeString(rect)) — ⌃⌥⌘R to record",
                              dotColor: .systemBlue, on: screen, for: 2.2)
            }
        }
    }

    @objc private func useFullScreen() { Prefs.useArea = false }
    @objc private func useSelectedArea() { Prefs.useArea = true }
    @objc private func toggleStartAfterSelecting() { Prefs.startAfterSelecting.toggle() }

    /// The saved area and its screen, if that display is still connected.
    private func currentArea() -> (SavedArea, NSScreen)? {
        guard let a = Prefs.area, let s = NSScreen.screens.first(where: { $0.displayID == a.displayID })
        else { return nil }
        return (a, s)
    }

    // MARK: Start / stop

    @objc func toggle() {
        guard !selector.isActive else { return }
        switch state {
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        case .starting, .stopping: break
        }
    }

    private func start() async {
        state = .starting
        updateStatusItem()

        var screen: NSScreen?
        var sourceRect: CGRect?
        var note = ""
        if Prefs.useArea, let (area, areaScreen) = currentArea() {
            screen = areaScreen
            sourceRect = area.rect
        } else {
            if Prefs.useArea { note = " · area's display not found, full screen" }
            let p = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        }
        recordingScreen = screen

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Recording \(df.string(from: Date()))"

        do {
            _ = try await recorder.start(displayID: screen?.displayID, sourceRect: sourceRect,
                                         showCursor: Prefs.showCursor,
                                         folder: Prefs.outputFolder, baseName: name)
        } catch {
            state = .idle
            updateStatusItem()
            showError(error, context: "Could not start recording")
            return
        }

        state = .recording
        startDate = Date()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusItem() }
        }
        let duration = Prefs.durationSeconds
        if duration > 0 {
            let work = DispatchWorkItem { [weak self] in Task { await self?.stop() } }
            autoStopWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(duration), execute: work)
        }
        updateStatusItem()
        if let sourceRect, let screen { areaFrame.show(around: screen.globalRect(fromDisplayRect: sourceRect)) }
        hud.show((duration > 0 ? "REC · \(describeDuration(duration))" : "REC") + note, dotColor: .systemRed, on: screen)
        if Prefs.playSounds { NSSound(named: "Tink")?.play() } // excluded from the recording
    }

    private func stop() async {
        guard state == .recording else { return }
        state = .stopping
        clearTimers()
        updateStatusItem()

        let url = recorder.fileURL
        await recorder.stop()
        finish(url: url, error: recorder.lastError)
    }

    private func handleUnexpectedStop(_ error: Error?) {
        guard state == .recording else { return }
        clearTimers()
        let url = recorder.fileURL
        state = .stopping
        updateStatusItem()
        // Give the recording output a moment to finalize the file.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.finish(url: url, error: nil) }
        }
    }

    private func finish(url: URL?, error: Error?) {
        state = .idle
        startDate = nil
        updateStatusItem()
        if let error {
            showError(error, context: "The recording failed")
            return
        }
        lastRecording = url
        hud.show("Saved", dotColor: .systemGreen, on: recordingScreen, for: 1.5)
        if Prefs.playSounds { NSSound(named: "Pop")?.play() }
    }

    private func clearTimers() {
        areaFrame.hide()
        tickTimer?.invalidate()
        tickTimer = nil
        autoStopWork?.cancel()
        autoStopWork = nil
    }

    // MARK: Status item

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        switch state {
        case .recording, .stopping:
            let img = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
            img?.isTemplate = false
            button.image = img
            let elapsed = Int(Date().timeIntervalSince(startDate ?? Date()))
            let total = Prefs.durationSeconds
            button.title = " " + formatDuration(elapsed) + (total > 0 ? " / " + formatDuration(total) : "")
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        case .idle, .starting:
            let img = NSImage(systemSymbolName: state == .starting ? "record.circle.fill" : "record.circle",
                              accessibilityDescription: "Mavka")
            img?.isTemplate = true
            button.image = img
            button.title = ""
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let recording = (state == .recording)
        let main = NSMenuItem(title: recording ? "Stop Recording" : "Start Recording",
                              action: #selector(toggle), keyEquivalent: "r")
        main.keyEquivalentModifierMask = [.control, .option, .command]
        main.target = self
        main.isEnabled = (state == .idle || state == .recording)
        menu.addItem(main)

        let select = NSMenuItem(title: "Select Area…", action: #selector(selectArea), keyEquivalent: "a")
        select.keyEquivalentModifierMask = [.control, .option, .command]
        select.target = self
        select.isEnabled = (state == .idle)
        menu.addItem(select)

        for name in failedHotKeys {
            let warn = NSMenuItem(title: "⚠︎ Hotkey \(name) unavailable (used by another app)", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        menu.addItem(.separator())

        // What to record
        let full = toggleItem("Record Full Screen", on: !Prefs.useArea, action: #selector(useFullScreen))
        full.isEnabled = !recording
        menu.addItem(full)
        var areaTitle = "Record Selected Area"
        if let (a, s) = currentArea() {
            areaTitle += " (\(s.pixelSizeString(a.rect)))"
        } else if Prefs.area != nil {
            areaTitle += " (display not connected)"
        }
        let area = toggleItem(areaTitle, on: Prefs.useArea,
                              action: Prefs.area != nil ? #selector(useSelectedArea) : nil)
        area.isEnabled = !recording && Prefs.area != nil
        menu.addItem(area)
        menu.addItem(toggleItem("Start Recording Right After Selecting", on: Prefs.startAfterSelecting,
                                action: #selector(toggleStartAfterSelecting)))
        menu.addItem(.separator())

        // Duration
        let durItem = NSMenuItem(title: "Duration: \(describeDuration(Prefs.durationSeconds))", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for secs in presets {
            let it = NSMenuItem(title: describeDuration(secs), action: #selector(setDuration(_:)), keyEquivalent: "")
            it.target = self
            it.tag = secs
            it.state = (Prefs.durationSeconds == secs) ? .on : .off
            sub.addItem(it)
        }
        sub.addItem(.separator())
        let isCustom = !presets.contains(Prefs.durationSeconds)
        let custom = NSMenuItem(title: isCustom ? "Custom (\(describeDuration(Prefs.durationSeconds)))…" : "Custom…",
                                action: #selector(setCustomDuration), keyEquivalent: "")
        custom.target = self
        custom.state = isCustom ? .on : .off
        sub.addItem(custom)
        durItem.submenu = sub
        durItem.isEnabled = !recording
        menu.addItem(durItem)

        menu.addItem(toggleItem("Show Mouse Pointer in Video", on: Prefs.showCursor, action: #selector(toggleCursor)))
        menu.addItem(toggleItem("Play Start/Stop Sounds", on: Prefs.playSounds, action: #selector(toggleSounds)))
        menu.addItem(.separator())

        let open = NSMenuItem(title: "Open Recordings Folder", action: #selector(openFolder), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        if lastRecording != nil {
            let reveal = NSMenuItem(title: "Show Last Recording", action: #selector(revealLast), keyEquivalent: "")
            reveal.target = self
            menu.addItem(reveal)
        }
        menu.addItem(.separator())
        menu.addItem(toggleItem("Launch at Login", on: SMAppService.mainApp.status == .enabled, action: #selector(toggleLogin)))
        menu.addItem(NSMenuItem(title: "Quit Mavka", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func toggleItem(_ title: String, on: Bool, action: Selector?) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        it.state = on ? .on : .off
        return it
    }

    @objc private func setDuration(_ sender: NSMenuItem) { Prefs.durationSeconds = sender.tag }
    @objc private func toggleCursor() { Prefs.showCursor.toggle() }
    @objc private func toggleSounds() { Prefs.playSounds.toggle() }

    @objc private func setCustomDuration() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Record for how many minutes?"
        alert.informativeText = "Recording stops automatically after this time. Decimals are allowed (e.g. 2.5)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let current = Prefs.durationSeconds
        field.stringValue = current > 0 ? String(format: "%g", Double(current) / 60) : "15"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.replacingOccurrences(of: ",", with: ".")
        if let minutes = Double(text), minutes > 0 {
            Prefs.durationSeconds = max(1, Int((minutes * 60).rounded()))
        }
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: Prefs.outputFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Prefs.outputFolder)
    }

    @objc private func revealLast() {
        if let url = lastRecording { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showError(error, context: "Could not change Launch at Login")
        }
    }

    // MARK: Errors

    private func showError(_ error: Error, context: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = context
        let ns = error as NSError
        let permissionProblem = !CGPreflightScreenCaptureAccess()
            || (ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue)
        if permissionProblem {
            alert.informativeText = "Mavka needs the “Screen & System Audio Recording” permission.\n\n"
                + "Open System Settings › Privacy & Security › Screen & System Audio Recording, "
                + "turn Mavka on, then quit and reopen Mavka."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } else {
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

// MARK: - Entry point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    app.run()
}
