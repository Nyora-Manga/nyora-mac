import XCTest
import SwiftUI
import AppKit
import Combine
@testable import NyoraApp

/// Hosts the real RootView in an invisible window and drives the
/// history → reader → auto-translate → resize → back transitions, pumping the
/// run loop so AppKit's display cycle runs. If any step re-dirties layout on
/// every pass, AppKit raises "The window has been marked as needing another
/// … pass, but it has already had more … passes than there are views in the
/// window" — the crash seen in the field.
/// Counts AppKit update-constraints / layout passes on the hosting view per
/// run-loop turn (≈ one display cycle). AppKit raises once a window needs more
/// than ~min(3, dirtyViews+1)+5 update-constraints passes in a single cycle.
enum PassCounters {
    nonisolated(unsafe) static var constraintPasses = 0
    nonisolated(unsafe) static var layoutPasses = 0
}

@MainActor
final class CountingHostingView<Content: View>: NSHostingView<Content> {
    override func updateConstraints() {
        PassCounters.constraintPasses += 1
        super.updateConstraints()
    }
    override func layout() {
        PassCounters.layoutPasses += 1
        super.layout()
    }
}

@MainActor
final class PassMeter {
    static let shared = PassMeter()
    private(set) var maxConstraints = 0
    private(set) var maxLayout = 0
    private(set) var worstPhase = ""
    var phase = "" {
        didSet { phaseMaxConstraints = 0; phaseMaxLayout = 0; phaseMaxOutside = 0 }
    }
    private(set) var phaseMaxConstraints = 0
    private(set) var phaseMaxLayout = 0
    private var observer: CFRunLoopObserver?

    private var resetObserver: CFRunLoopObserver?
    var lastRead = 0
    var phaseMaxOutside = 0

    /// Two beforeWaiting observers bracket AppKit's display-cycle flush (CA commit
    /// runs at order 2_000_000): reset just before it, read just after — so the
    /// count is "passes inside ONE flush", which is what AppKit's limit measures.
    func start() {
        guard observer == nil else { return }
        // Bracket one full run-loop iteration (wake → sleep). On macOS 26 the display
        // cycle is driven from the UpdateCycle mach-port source inside the iteration,
        // so this is "passes per display cycle" for our purposes.
        resetObserver = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex(Int32.min)) { _, _ in
            MainActor.assumeIsolated {
                // Anything counted since the last read happened OUTSIDE the bracket
                // (i.e. after our read observer) — report it so we know the bracket
                // actually surrounds the flush.
                let m = PassMeter.shared
                let c = PassCounters.constraintPasses - m.lastRead
                if c > m.phaseMaxOutside { m.phaseMaxOutside = c }
                if c >= 3 {
                    FileHandle.standardError.write("[passes-outside] phase=\(m.phase) constraints=\(c)\n".data(using: .utf8)!)
                }
                PassCounters.constraintPasses = 0
                PassCounters.layoutPasses = 0
                m.lastRead = 0
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), resetObserver, .commonModes)
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex(Int32.max)) { _, _ in
            MainActor.assumeIsolated {
                let c = PassCounters.constraintPasses
                let l = PassCounters.layoutPasses
                let m = PassMeter.shared
                m.lastRead = c
                if c > m.phaseMaxConstraints { m.phaseMaxConstraints = c }
                if l > m.phaseMaxLayout { m.phaseMaxLayout = l }
                if c > m.maxConstraints { m.maxConstraints = c; m.worstPhase = m.phase }
                if l > m.maxLayout { m.maxLayout = l }
                if c >= 4 || l >= 6 {
                    FileHandle.standardError.write("[passes] phase=\(m.phase) constraints=\(c) layout=\(l)\n".data(using: .utf8)!)
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    func report(_ label: String) {
        FileHandle.standardError.write("[passes] \(label): phaseMax constraints=\(phaseMaxConstraints) layout=\(phaseMaxLayout) outside=\(phaseMaxOutside) | overallMax constraints=\(maxConstraints) (\(worstPhase)) layout=\(maxLayout)\n".data(using: .utf8)!)
    }
}

@MainActor
final class LayoutLoopHarnessTests: XCTestCase {
    private var bag = Set<AnyCancellable>()

    private func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func makeState() -> AppState {
        let state = AppState()
        state.readerState.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak state] in state?.objectWillChange.send() }
            .store(in: &bag)
        state.readerPrefs.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak state] in state?.objectWillChange.send() }
            .store(in: &bag)
        state.chapterTranslator.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak state] in state?.objectWillChange.send() }
            .store(in: &bag)
        state.readerPrefs.isOnboardingComplete = true
        return state
    }

    private func chapter(pages: Int) -> ChapterSummary {
        ChapterSummary(
            id: "/comic/harness/chapter-1",
            title: "Chapter 1",
            pages: (0..<pages).map { PageSummary(url: "http://127.0.0.1:9/harness/p\($0).jpg") }
        )
    }

    /// Synthesises a mouse-move inside the window so `.onContinuousHover` /
    /// tracking areas fire like a real pointer.
    private func hover(_ win: NSWindow, at p: NSPoint) {
        guard let ev = NSEvent.mouseEvent(
            with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return }
        win.sendEvent(ev)
    }

    /// Prints the AppKit control classes currently mounted in the window so we know
    /// the chrome (NSSlider, NSPopUpButton, NSVisualEffectView…) is really there.
    private func dumpPlatformViews(_ win: NSWindow, label: String) {
        var counts: [String: Int] = [:]
        var total = 0
        func walk(_ v: NSView) {
            total += 1
            let name = String(describing: type(of: v))
            if !name.hasPrefix("_") && !name.contains("Hosting") && !name.contains("SwiftUI") {
                counts[name, default: 0] += 1
            }
            v.subviews.forEach(walk)
        }
        if let cv = win.contentView?.superview ?? win.contentView { walk(cv) }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        FileHandle.standardError.write("[harness] \(label): views=\(total) toolbar=\(win.toolbar != nil) \(summary)\n".data(using: .utf8)!)
    }

    /// Slow (~40 s per scenario) and needs a window server — opt in with
    /// `NYORA_LAYOUT_HARNESS=1 swift test --filter LayoutLoopHarnessTests`.
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NYORA_LAYOUT_HARNESS"] != nil,
                          "set NYORA_LAYOUT_HARNESS=1 to run the layout-loop harness")
    }

    /// AppKit raises at ~7–8 update-constraints passes per display cycle when only
    /// the hosting view is dirty. Keep the reader transitions well under that.
    private let maxPassesPerCycle = 4

    private func runScenario(glass: Bool, mode: ReaderMode) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let state = makeState()
        state.readerPrefs.glassMode = glass
        state.readerMode = mode

        PassMeter.shared.start()
        let host = CountingHostingView(rootView: AnyView(RootView().environmentObject(state)))
        host.sceneBridgingOptions = [.toolbars, .title]
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        win.toolbarStyle = .unified
        win.alphaValue = 0            // invisible to the user
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.orderFrontRegardless()
        PassMeter.shared.phase = "boot"
        pump(2.0)
        PassMeter.shared.report("boot")
        // Real-size pages without network: pre-baked painted images.
        for i in 0..<12 where i % 2 == 0 {
            state.chapterTranslator.paintedImages[i] = NSImage(size: NSSize(width: 1080, height: 15181))
        }
        PassMeter.shared.phase = "enter-reader"

        // Enter the immersive reader (sidebar collapses, window toolbar hides).
        state.activeChapter = chapter(pages: 12)
        state.readerPageIndex = 0
        state.pendingNavigation = .reader
        pump(3.0)

        dumpPlatformViews(win, label: "reader mounted")
        PassMeter.shared.report("enter-reader")
        PassMeter.shared.phase = "paging"

        // Page through, like the user scrolling / clicking.
        for i in 1..<6 { state.readerPageIndex = i; pump(0.3) }

        PassMeter.shared.report("paging")
        PassMeter.shared.phase = "hover"
        // Hover in and out of the window so the floating chrome shows / hides.
        for _ in 0..<3 {
            hover(win, at: NSPoint(x: 640, y: 400)); pump(0.3)
            hover(win, at: NSPoint(x: 660, y: 120)); pump(0.3)
            pump(3.0)                     // idle timer hides the chrome
            state.readerPageIndex += 1    // wakes it again
            pump(0.6)
        }
        dumpPlatformViews(win, label: "after hover")
        PassMeter.shared.report("hover")
        PassMeter.shared.phase = "translate"

        // Auto-translate on/off (the action logged right before each crash), and
        // painted pages landing with a different aspect than the placeholder.
        state.translateModeOn = true;  pump(0.5)
        for i in 0..<12 {
            // Alternate aspect so every publish reflows the LazyVStack.
            let img = NSImage(size: NSSize(width: 1080, height: i % 2 == 0 ? 1500 : 15181))
            state.chapterTranslator.paintedImages[i] = img
            pump(0.25)
        }
        state.translateModeOn = false; state.chapterTranslator.stop(); pump(1.0)

        PassMeter.shared.report("translate")
        PassMeter.shared.phase = "autoscroll"
        // Continuous auto-scroll (▶ in the floating bar).
        state.autoScrollOn = true;  pump(4.0)
        state.autoScrollOn = false; pump(0.5)

        PassMeter.shared.report("autoscroll")
        PassMeter.shared.phase = "colorize+resize"
        // Colorize toggle.
        state.colorizeModeOn = true;  pump(0.5)
        state.colorizeModeOn = false; pump(0.5)

        // Live resizes.
        for w in [1100, 900, 1300, 820, 1280] {
            win.setContentSize(NSSize(width: w, height: Int(Double(w) * 0.62)))
            pump(0.4)
        }

        PassMeter.shared.report("colorize+resize")
        PassMeter.shared.phase = "leave-return"
        // Leave the reader, come back, and swap reading mode.
        state.pendingNavigation = .history; pump(2.0)
        state.pendingNavigation = .reader;  pump(2.0)
        state.readerMode = (mode == .webtoon) ? .standard : .webtoon; pump(2.0)

        PassMeter.shared.report("leave-return")
        win.close()
        pump(0.5)
        PassMeter.shared.report("FINAL")
        XCTAssertLessThanOrEqual(
            PassMeter.shared.maxConstraints, maxPassesPerCycle,
            "\(PassMeter.shared.maxConstraints) update-constraints passes in one display cycle during \(PassMeter.shared.worstPhase) — AppKit aborts at ~7–8"
        )
    }

    func testFlatWebtoonReaderTransitions() {
        runScenario(glass: false, mode: .webtoon)
    }

    func testGlassWebtoonReaderTransitions() {
        runScenario(glass: true, mode: .webtoon)
    }

    func testFlatPagedReaderTransitions() {
        runScenario(glass: false, mode: .standard)
    }
}
