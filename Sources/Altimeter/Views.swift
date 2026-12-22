import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Live WebView & Flash

/// A page or local file shown inside a task. Local files reload when they change.
struct LiveView: NSViewRepresentable {
    let url: URL
    final class Coordinator { var stamp: Date?; var shown: URL?; var timer: Timer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        let c = context.coordinator
        if url.isFileURL {
            c.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak view] _ in if let view { load(view, c) } }
        }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { load(view, context.coordinator) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.timer?.invalidate() }
    private func load(_ view: WKWebView, _ c: Coordinator) {
        let stamp = url.isFileURL ? (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date : nil
        guard c.shown != url || c.stamp != stamp else { return }
        c.shown = url; c.stamp = stamp
        if url.isFileURL { view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { view.load(URLRequest(url: url)) }
    }
}

/// Pulses three times when a task is added or changed, or a banner lands.
struct Flash: View {
    let count: Int
    var color = Color.blue
    var body: some View {
        Rectangle().fill(color).allowsHitTesting(false)
            .phaseAnimator([0, 0.55, 0.12, 0.55, 0.12, 0.55, 0], trigger: count) { $0.opacity($1) } animation: { _ in .easeInOut(duration: 0.45) }
    }
}

// MARK: - Pasteable NSTextView for Quick Capture (Cmd+V images/files/text + System Dictation)

final class CaptureNSTextView: NSTextView {
    var onInterceptPaste: (() -> Bool)?
    var onSubmitShortcut: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?

    override func paste(_ sender: Any?) {
        if onInterceptPaste?() == true { return }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 36 { // Cmd+Return
            onSubmitShortcut?()
            return
        }
        super.keyDown(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onDropFiles?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}

struct PasteableTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var autoFocus: Bool
    var dictationTrigger: Int
    var onInterceptPaste: () -> Bool
    var onSubmitShortcut: () -> Void
    var onDropFiles: ([URL]) -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PasteableTextView
        var lastDictationTrigger = 0
        var didInitialFocus = false
        weak var textView: CaptureNSTextView?

        init(_ parent: PasteableTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if parent.text != tv.string { parent.text = tv.string }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = CaptureNSTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 12.5)
        tv.textColor = .white
        tv.insertionPointColor = .white
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.string = text
        tv.onInterceptPaste = onInterceptPaste
        tv.onSubmitShortcut = onSubmitShortcut
        tv.onDropFiles = onDropFiles

        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        tv.onInterceptPaste = onInterceptPaste
        tv.onSubmitShortcut = onSubmitShortcut
        tv.onDropFiles = onDropFiles
        if tv.string != text {
            tv.string = text
        }
        if autoFocus && !context.coordinator.didInitialFocus {
            context.coordinator.didInitialFocus = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                tv.window?.makeFirstResponder(tv)
            }
        }
        if dictationTrigger != context.coordinator.lastDictationTrigger {
            context.coordinator.lastDictationTrigger = dictationTrigger
            NSApp.activate(ignoringOtherApps: true)
            tv.window?.makeKey()
            tv.window?.makeFirstResponder(tv)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
            }
        }
    }
}

// MARK: - Inline Banner Deck (Left-Fanned Card Deck inside Full-Span Cap)

struct BannerDeck: View {
    let banners: [Banner]
    let focus: (Banner) -> Void
    let close: (Banner, Bool) -> Void
    @State private var hoveredID: String?
    @State private var hoveringDeck = false

    private let height: CGFloat = 38
    private let peek: CGFloat = 32

    var body: some View {
        GeometryReader { area in
            let count = banners.count
            let maxStack = max(0, count - 1)
            let effectivePeek = peek + (hoveringDeck && maxStack > 0 ? 4 : 0)
            let maxReserved = min(CGFloat(maxStack) * effectivePeek, area.size.width * 0.42)
            let step = maxStack > 0 ? maxReserved / CGFloat(maxStack) : 0

            ZStack(alignment: .leading) {
                ForEach(Array(banners.enumerated()).reversed(), id: \.element.id) { index, banner in
                    let isFront = index == 0
                    let leadingInset = CGFloat(maxStack - index) * step
                    let verticalInset: CGFloat = isFront ? 0 : min(CGFloat(index) * 2, 4)
                    let shape = UnevenRoundedRectangle(
                        topLeadingRadius: maxStack > 0 && index < maxStack ? 6 : 0,
                        bottomLeadingRadius: maxStack > 0 && index < maxStack ? 6 : 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 0
                    )

                    Group {
                        if isFront {
                            BannerRow(banner: banner) { close(banner, $0) }
                        } else {
                            BannerPeekCard(banner: banner, tabWidth: step, hovered: hoveredID == banner.id) {
                                focus(banner)
                            }
                            .onHover { over in hoveredID = over ? banner.id : (hoveredID == banner.id ? nil : hoveredID) }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .leading) {
                        if maxStack > 0 && index < maxStack {
                            Rectangle().fill(Color.white.opacity(0.32)).frame(width: 1)
                        }
                    }
                    .clipShape(shape)
                    .shadow(color: maxStack > 0 && index < maxStack ? Color.black.opacity(0.45) : .clear, radius: 5, x: -3, y: 0)
                    .padding(.leading, leadingInset)
                    .padding(.vertical, verticalInset)
                    .zIndex(Double(count - index))
                }
            }
            .background(Color.black.opacity(0.28))
            .clipped()
            .onHover { hoveringDeck = $0 }
            .animation(.easeOut(duration: 0.2), value: banners)
            .animation(.easeOut(duration: 0.16), value: hoveringDeck)
        }
        .frame(height: height)
    }
}

struct BannerPeekCard: View {
    let banner: Banner
    let tabWidth: CGFloat
    let hovered: Bool
    let pick: () -> Void
    private var source: Source { .named(banner.source) }
    private var label: String {
        let more = (banner.more ?? 0) > 0 ? " (+\(banner.more!))" : ""
        return "\(banner.source)\(more): \(banner.text)"
    }
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 0) {
                Image(systemName: source.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(hovered ? 1 : 0.92))
                    .frame(width: max(tabWidth, 16))
                    .frame(maxHeight: .infinity)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(source.color)
        .overlay(Color.black.opacity(hovered ? 0 : 0.14))
        .help(label)
        .accessibilityLabel("Show \(label)")
    }
}

struct BannerRow: View {
    let banner: Banner
    let close: (_ open: Bool) -> Void
    @State private var count = 0
    private var source: Source { .named(banner.source) }
    private var agentWaits: Bool { banner.source == Source.agent }
    var body: some View {
        HStack(spacing: 7) {
            Button { close(true) } label: {
                HStack(spacing: 6) {
                    Image(systemName: source.icon).font(.system(size: 11.5, weight: .semibold)).frame(width: 15)
                    Text((!agentWaits ? banner.source : banner.call == nil ? "Skydiver" : "Agent") + ((banner.more ?? 0) > 0 ? " +\(banner.more!)" : ""))
                        .font(.system(size: 11, weight: .bold)).lineLimit(1)
                    Text("·").opacity(0.55)
                    Text(banner.text).font(.system(size: 11)).lineLimit(1).opacity(0.95)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(banner.thread != nil ? "Open T3 thread" : banner.task == nil ? "" : "Open this task")
            if agentWaits {
                Button { close(false) } label: {
                    Text("Continue").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 4).background(Color.white.opacity(0.25)).clipShape(Capsule())
                }.buttonStyle(.plain).help("You're finished. Your agent can go on.")
            } else {
                Button { close(false) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).target() }
                    .buttonStyle(.plain).accessibilityLabel("Close the \(banner.source) banner")
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 9).frame(maxHeight: .infinity).background(source.color)
        .overlay(Flash(count: count, color: .white))
        .onAppear { count += 1 }
        .onChange(of: banner) { count += 1 }
    }
}

// MARK: - Small Shared Controls

extension View {
    func target() -> some View { frame(width: 22, height: 22).contentShape(Rectangle()) }
}

struct Dial: View {
    var height: Double
    private var turn: Double { height * 0.85 }
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 2)
            Circle().trim(from: 0, to: turn).stroke(height == 0 ? Color.green : .orange, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
            Capsule().fill(height == 0 ? Color.green : .orange).frame(width: 2, height: 6.5).offset(y: -3.25).rotationEffect(.degrees(turn * 360))
        }
        .padding(1).animation(.spring(duration: 0.7), value: height)
    }
}

struct NewsTag: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 1.5).background(Color.blue).clipShape(Capsule())
    }
}

struct LoadBadge: View {
    let load: CognitiveLoad
    var body: some View {
        HStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(1...3, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(level <= load.bars ? load.color : Color.white.opacity(0.2))
                        .frame(width: 2.5, height: level == 1 ? 4 : level == 2 ? 6.5 : 9)
                }
            }
            .frame(height: 9, alignment: .bottom)
            Text(load.label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(load.color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.white.opacity(0.08))
        .clipShape(Capsule())
    }
}

// MARK: - Zoom Wrapper

struct Zoomed: View {
    let store: Store
    let updater: AppUpdater
    @AppStorage("zoom") private var zoom = 1.0
    var body: some View {
        GeometryReader { area in
            ContentView(store: store, updater: updater)
                .frame(width: area.size.width / zoom, height: area.size.height / zoom, alignment: .topTrailing)
                .scaleEffect(zoom, anchor: .topLeading)
        }
    }
}

// MARK: - Main Floating Spatial Stage (Zero Background Behind Cards)

struct ContentView: View {
    @ObservedObject var store: Store
    @ObservedObject var updater: AppUpdater
    @AppStorage("details") private var details = false
    @State private var showStats = false
    @State private var showSettings = false
    @State private var showAddDeck = false
    @State private var newDeckName = ""
    @State private var newDeckMode = "claude-wait"
    @State private var newDeckAccent = "terracotta"
    @State private var hoveredID: String?
    @State private var pendingHoverID: String?
    @State private var hoverIntentWork: DispatchWorkItem?
    @State private var copied = ""
    @State private var stepsOpen: String?
    @State private var dictationTrigger = 0
    @FocusState private var noteFocused: Bool

    init(store: Store, updater: AppUpdater, showStats: Bool = false, stepsOpen: String? = nil) {
        self.store = store
        self.updater = updater
        _showStats = State(initialValue: showStats)
        _stepsOpen = State(initialValue: stepsOpen)
    }

    private let capBG = Color(red: 0.09, green: 0.10, blue: 0.125).opacity(0.95)
    private let cardBG = Color(red: 0.094, green: 0.106, blue: 0.129) // Solid #181b21 — zero text bleed-through

    var body: some View {
        return VStack(alignment: .trailing, spacing: 5) {
            if store.quickCaptureOpen {
                quickCaptureCard
                    .frame(width: DeckLayout.stageWidth)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                fullSpanCap
                    .frame(width: DeckLayout.stageWidth)

                if showStats {
                    statsCard
                        .frame(width: DeckLayout.stageWidth)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let error = store.loadError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(8)
                        .frame(width: DeckLayout.stageWidth, alignment: .leading)
                        .background(cardBG)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if !store.collapsed && !store.deckItems.isEmpty {
                    spatialCardDeck
                        .frame(width: DeckLayout.peelRunway + DeckLayout.stageWidth, height: details ? 404 : 222)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(.top, DeckLayout.topPad)
        .padding(.trailing, DeckLayout.rightPad)
        .padding(.bottom, DeckLayout.bottomPad)
        .frame(width: DeckLayout.canvasWidth, alignment: .topTrailing)
        .background(Color.clear)
        .environment(\.colorScheme, .dark)
        .onChange(of: details) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
        .onChange(of: showStats) { _, on in
            if let d = NSApp.delegate as? AppDelegate { d.showStats = on; d.syncFrame() }
        }
        .onChange(of: store.collapsed) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
        .onChange(of: store.quickCaptureOpen) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
        .onChange(of: store.banners.count) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
        .onChange(of: store.showDeckBar) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
        .onChange(of: store.activeDeckID) { _, _ in (NSApp.delegate as? AppDelegate)?.syncFrame() }
    }

    // MARK: - Locked Full-Span Cap (Same 468pt Width Expanded & Collapsed)

    private var fullSpanCap: some View {
        let isStandalone = store.collapsed || store.deckItems.isEmpty
        let pillPad: CGFloat = store.singleDeckMode ? 6.5 : 8
        let catchPad: CGFloat = store.singleDeckMode ? 6 : 7
        let hudSpacing: CGFloat = store.singleDeckMode ? 4 : 6
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 13,
            bottomLeadingRadius: isStandalone ? 13 : 6,
            bottomTrailingRadius: isStandalone ? 13 : 6,
            topTrailingRadius: 13
        )
        return VStack(spacing: 0) {
            HStack(spacing: hudSpacing) {
                Dial(height: store.tasks.isEmpty ? 0 : Double(store.waitingOnYou) / Double(store.tasks.count))
                    .frame(width: 17, height: 17)
                    .help("\(store.waitingOnYou) open")
                if store.singleDeckMode, let deck = store.activeDeck {
                    Text(deck.name)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(deck.accentColor.opacity(0.85))
                        .clipShape(Capsule())
                        .lineLimit(1)
                        .frame(maxWidth: 64)
                }
                Text("\(store.closed)/\(store.tasks.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize()
                let connActive = store.connection.mode == "t3-code" ? store.isT3Configured : store.listening
                let connColor: Color = store.connection.mode == "t3-code"
                    ? (store.isT3Configured ? Color(red: 0.24, green: 0.84, blue: 0.72) : Color.gray.opacity(0.55))
                    : (store.listening ? Color.green : Color.gray.opacity(0.55))
                Circle()
                    .fill(connColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: connActive ? connColor.opacity(0.75) : .clear, radius: 3)
                    .help(
                        store.connection.mode == "t3-code"
                            ? (store.isT3Configured ? "Connected to T3 Code" : "T3 Code CLI unavailable")
                            : (store.listening ? "Agent listening via altimeter wait" : "No agent listening right now")
                    )

                Button { store.toggleEasyFirst() } label: {
                    Text("Easy first")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(store.easyFirst ? Color(red: 0.43, green: 0.91, blue: 0.72) : Color.white.opacity(0.9))
                        .padding(.horizontal, pillPad)
                        .frame(height: 22)
                        .background(store.easyFirst ? Color.green.opacity(0.24) : Color.white.opacity(0.11))
                        .overlay(Capsule().strokeBorder(store.easyFirst ? Color.green.opacity(0.45) : .clear, lineWidth: 1))
                        .clipShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)

                Button { store.requestCatchUp() } label: {
                    HStack(spacing: 4) {
                        if store.catchUpRunning {
                            ProgressView().controlSize(.mini).scaleEffect(0.65)
                        } else {
                            Image(systemName: store.catchUpFeedback == "Failed" ? "exclamationmark.triangle.fill" : store.catchUpFeedback != nil ? "checkmark" : "arrow.triangle.2.circlepath")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        Text(store.catchUpRunning ? "Running" : (store.catchUpFeedback ?? "Catch up"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(
                        store.catchUpRunning ? Color(red: 0.58, green: 0.77, blue: 0.99)
                        : store.catchUpFeedback == "Failed" ? Color(red: 0.98, green: 0.44, blue: 0.52)
                        : store.catchUpFeedback != nil ? Color(red: 0.43, green: 0.91, blue: 0.72)
                        : Color.white.opacity(0.9)
                    )
                    .padding(.horizontal, catchPad)
                    .frame(height: 22)
                    .background(
                        store.catchUpRunning ? Color.blue.opacity(0.22)
                        : store.catchUpFeedback == "Failed" ? Color.red.opacity(0.22)
                        : store.catchUpFeedback != nil ? Color.green.opacity(0.22)
                        : Color.white.opacity(0.11)
                    )
                    .clipShape(Capsule())
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help(store.catchUpRunning ? "Stop catch-up" : (store.settings.catchUp.harness == "t3-thread" ? "Start live T3 Code catch-up thread" : "Run catch-up (\(store.settings.catchUp.harness))"))

                Button { store.skydive() } label: {
                    Text("Skydive")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, pillPad)
                        .frame(height: 22)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Copy Skydive tasks and hide window")

                Spacer(minLength: 4)

                Button { withAnimation(.easeOut(duration: 0.18)) { showStats.toggle() } } label: {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(showStats ? Color.orange : Color.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.09))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Daily stats")

                Button { showSettings.toggle() } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(showSettings ? Color.orange : Color.white.opacity(0.8))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.09))
                            .clipShape(Circle())
                        if updater.hasUpdateAvailable {
                            Circle()
                                .fill(Color(red: 0.29, green: 0.87, blue: 0.50))
                                .frame(width: 6, height: 6)
                                .offset(x: 1, y: -1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(updater.hasUpdateAvailable ? "Update available — Settings" : "Settings & updates")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    settingsPopover
                }
                .onChange(of: updater.revealRequested) { _, requested in
                    guard requested else { return }
                    updater.revealRequested = false
                    showSettings = true
                }
                .background(
                    Color.clear
                        .popover(isPresented: Binding(
                            get: { !store.showDeckBar && showAddDeck },
                            set: { if !$0 { showAddDeck = false } }
                        ), arrowEdge: .bottom) {
                            addDeckPopover
                        }
                )

                Button { store.openQuickCapture() } label: {
                    Text("+ New")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.70, blue: 0.25))
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.orange.opacity(0.24))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("New task (⌘N)")

                Button { store.toggleCollapsed() } label: {
                    Image(systemName: store.collapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.collapsed ? "Expand deck" : "Collapse deck")
            }
            .padding(.horizontal, 9)
            .frame(height: 36)
            .contentShape(Rectangle())
            // Drag anywhere on the HUD bar to reposition the floating instrument
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in (NSApp.delegate as? AppDelegate)?.drag() }
                    .onEnded { _ in (NSApp.delegate as? AppDelegate)?.grab = nil }
            )

            if store.showDeckBar {
                Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)
                deckSwitcherBar
            }

            if !store.banners.isEmpty {
                Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)
                BannerDeck(
                    banners: store.banners,
                    focus: { store.focus($0) },
                    close: { store.dismiss($0, open: $1) }
                )
            }
        }
        .background(capBG)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 14, x: 0, y: 8)
    }

    // MARK: - Multi-Deck Switcher Strip (Auto-Hidden When 1 Deck Exists)

    private var deckSwitcherBar: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(store.decks) { deck in
                        let selected = store.activeDeckID == deck.id
                        let count = store.deckCounts[deck.id] ?? 0
                        Button { store.selectDeck(deck.id) } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(deck.accentColor)
                                    .frame(width: 6, height: 6)
                                Text(deck.name)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(selected ? .white : .white.opacity(0.75))
                                    .lineLimit(1)
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(selected ? .white.opacity(0.92) : .white.opacity(0.55))
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(selected ? 0.16 : 0.08))
                                    .clipShape(Capsule())
                            }
                            .padding(.horizontal, 7.5)
                            .frame(height: 21)
                            .background(selected ? deck.accentColor.opacity(0.28) : Color.white.opacity(0.07))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(selected ? deck.accentColor.opacity(0.65) : Color.white.opacity(0.09), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Open in separate window") {
                                store.openDeckInSeparateWindow(deck.id)
                            }
                            if deck.id != "default" {
                                Divider()
                                Button("Remove deck", role: .destructive) {
                                    store.removeDeck(deck.id)
                                }
                            }
                        }
                    }

                    let allSelected = store.activeDeckID == "all"
                    Button { store.selectDeck("all") } label: {
                        HStack(spacing: 4) {
                            Text("All")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(allSelected ? .white : .white.opacity(0.72))
                            Text("\(store.totalOpenAcrossDecks)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(allSelected ? .white.opacity(0.9) : .white.opacity(0.52))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(allSelected ? 0.16 : 0.08))
                                .clipShape(Capsule())
                        }
                        .padding(.horizontal, 7.5)
                        .frame(height: 21)
                        .background(allSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(allSelected ? Color.white.opacity(0.32) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                newDeckName = ""
                newDeckMode = store.connection.mode == "claude-wait" ? "t3-code" : "claude-wait"
                newDeckAccent = newDeckMode == "claude-wait" ? "terracotta" : "teal"
                showAddDeck = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.78))
                    .frame(width: 21, height: 21)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Add deck")
            .popover(isPresented: $showAddDeck, arrowEdge: .bottom) {
                addDeckPopover
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
    }

    var addDeckPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Deck").font(.system(size: 12, weight: .semibold))

            TextField("Deck name", text: $newDeckName)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            HStack {
                Text("Connection").font(.system(size: 11.5))
                Spacer()
                Picker("Connection", selection: $newDeckMode) {
                    Text("T3 Code").tag("t3-code")
                    Text("Claude (wait)").tag("claude-wait")
                    Text("Custom").tag("custom")
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 130)
                .onChange(of: newDeckMode) { _, mode in
                    if mode == "claude-wait" { newDeckAccent = "terracotta" }
                    else if mode == "t3-code" { newDeckAccent = "teal" }
                }
            }

            HStack(spacing: 7) {
                Text("Color").font(.system(size: 11.5))
                Spacer()
                ForEach(DeckAccent.all, id: \.id) { swatch in
                    Button { newDeckAccent = swatch.id } label: {
                        Circle()
                            .fill(swatch.color)
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white, lineWidth: newDeckAccent == swatch.id ? 2 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { showAddDeck = false }.controlSize(.small)
                Button("Create") {
                    store.addDeck(name: newDeckName, mode: newDeckMode, accent: newDeckAccent)
                    showAddDeck = false
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(newDeckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 248)
    }

    // MARK: - Spatial-Permanence Card Deck

    private func rubberBand(_ x: CGFloat) -> CGFloat {
        let s: CGFloat = x < 0 ? -1 : 1
        let a = abs(x)
        return s * (a * 0.52) / (1 + a / 250)
    }

    private func slotX(depth: Int, total: Int) -> CGFloat {
        DeckHoverGeometry.standard.slotX(depth: depth, total: total)
    }

    private func cancelHoverIntent() {
        hoverIntentWork?.cancel()
        hoverIntentWork = nil
        pendingHoverID = nil
    }

    private func clearHover() {
        cancelHoverIntent()
        if hoveredID != nil { hoveredID = nil }
    }

    private func handleDeckHover(phase: HoverPhase, deckHeight: CGFloat, orderedIDs: [String]) {
        guard store.shufflePhase == nil, !store.isDraggingCard, store.pullOffset == 0 else {
            clearHover()
            return
        }
        switch phase {
        case .ended:
            clearHover()
        case .active(let point):
            switch DeckHoverGeometry.standard.resolveHover(
                point: point,
                deckHeight: deckHeight,
                orderedIDs: orderedIDs,
                currentHoveredID: hoveredID
            ) {
            case .clear:
                clearHover()
            case .lock(let id):
                cancelHoverIntent()
                if hoveredID != id { hoveredID = id }
            case .arm(let id):
                if hoveredID == id {
                    cancelHoverIntent()
                    return
                }
                if pendingHoverID == id { return }
                cancelHoverIntent()
                pendingHoverID = id
                let work = DispatchWorkItem {
                    pendingHoverID = nil
                    if store.shufflePhase == nil, !store.isDraggingCard, store.pullOffset == 0 {
                        hoveredID = id
                    }
                }
                hoverIntentWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
            }
        }
    }

    private var spatialCardDeck: some View {
        let items = store.deckItems
        let orderedIDs = items.map(\.id)
        let total = items.count
        let deckHeight: CGFloat = details ? 404 : 222
        let backX = slotX(depth: max(0, total - 1), total: total)
        let pull = store.pullOffset
        let elasticX = rubberBand(pull)
        let pct = min(1.0, abs(pull) / store.commitThreshold)

        // Render only the visible top 5 cards + tail card (for reverse shuffle) + any actively shuffling card.
        // Prevents occluded depth >= 5 cards from stacking shadows or competing for hit tests at depth 4.
        let visibleItems = items.enumerated().compactMap { idx, item -> Item? in
            if idx <= 4 { return item }
            if idx == total - 1 { return item }
            if store.shufflePhase?.cardID == item.id { return item }
            return nil
        }

        let hoveredDepth: Int? = {
            guard store.shufflePhase == nil, pull == 0, let hid = hoveredID,
                  let idx = items.firstIndex(where: { $0.id == hid }),
                  idx >= 1, idx <= DeckHoverGeometry.standard.maxBack(total: total) else { return nil }
            return idx
        }()

        return ZStack(alignment: .topLeading) {
            ForEach(visibleItems) { item in
                let realDepth = items.firstIndex(where: { $0.id == item.id }) ?? 0
                let effectiveDepth = store.shufflePhase?.previewDepths[item.id] ?? realDepth
                let maxBack = DeckHoverGeometry.standard.maxBack(total: total)
                let clampedDepth = min(effectiveDepth, maxBack)
                let isFront = realDepth == 0
                let isOccludedTail = !isFront && effectiveDepth > maxBack && store.shufflePhase?.cardID != item.id
                let isPeeling = store.shufflePhase?.cardID == item.id
                let isHovered = !isFront && !isOccludedTail && hoveredDepth == realDepth
                // Part-the-deck: shift the hovered card AND every card behind it left together so all spines stay visible!
                let isPartedLeft = !isFront && !isOccludedTail && hoveredDepth.map { realDepth >= $0 } ?? false

                let baseX = slotX(depth: effectiveDepth, total: total)
                let baseScaleY: CGFloat = 1.0 - CGFloat(clampedDepth) * 0.044
                let baseBrightness: Double = effectiveDepth == 0 ? 0 : -min(0.18, Double(clampedDepth) * 0.045)

                // Compute live spatial transform
                let tx: CGFloat = {
                    if isPeeling { return backX - 130 }
                    if isFront && pull != 0 && store.shufflePhase == nil { return baseX + elasticX }
                    if realDepth == 1 && pull < 0 && store.shufflePhase == nil {
                        return baseX + (slotX(depth: 0, total: total) - baseX) * pct * 0.6
                    }
                    if realDepth == total - 1 && pull > 0 && store.shufflePhase == nil {
                        return baseX - pct * 26
                    }
                    if isPartedLeft { return baseX - DeckHoverGeometry.standard.peekDistance }
                    return baseX
                }()

                let ty: CGFloat = isPeeling ? -8 : 0
                let scaleY: CGFloat = {
                    if isPeeling { return 0.94 }
                    if realDepth == 1 && pull < 0 && store.shufflePhase == nil {
                        return baseScaleY + (1.0 - baseScaleY) * pct * 0.6
                    }
                    if isHovered { return min(1.0, baseScaleY + 0.025) }
                    return baseScaleY
                }()
                let rotation: Double = {
                    if isPeeling { return -2.6 }
                    if isFront && pull != 0 && store.shufflePhase == nil { return Double(elasticX) * 0.032 }
                    return 0
                }()
                let z = DeckHoverGeometry.standard.zIndex(
                    effectiveDepth: effectiveDepth,
                    isPeeling: isPeeling,
                    peelingAbove: store.shufflePhase?.aboveDeck ?? true
                )
                let brightness: Double = {
                    if isPeeling { return -0.02 }
                    if isHovered { return 0.03 }
                    if realDepth == 1 && pull < 0 && store.shufflePhase == nil {
                        return baseBrightness * Double(1 - pct * 0.65)
                    }
                    return baseBrightness
                }()

                persistentTaskCard(
                    item: item,
                    depth: realDepth,
                    total: total,
                    isFront: isFront,
                    pull: isFront ? pull : 0,
                    pct: isFront ? pct : 0
                )
                .frame(width: DeckLayout.cardWidth, height: deckHeight)
                .overlay {
                    if !isFront && !isOccludedTail {
                        // Full-card hit shield on back cards so clicking anywhere on the spine or peeking title promotes it.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard store.shufflePhase == nil else { return }
                                clearHover()
                                store.promoteToFront(item.id)
                            }
                    }
                }
                .allowsHitTesting(!isOccludedTail)
                .opacity(isOccludedTail && pull <= 0 ? 0 : 1)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            guard isFront, store.shufflePhase == nil, total > 1 else { return }
                            guard abs(value.translation.width) > abs(value.translation.height) * 1.15 else { return }
                            clearHover()
                            store.isDraggingCard = true
                            store.pullOffset = max(-280, min(280, value.translation.width))
                        }
                        .onEnded { _ in
                            guard store.isDraggingCard else { return }
                            store.finishElasticScroll()
                        }
                )
                .scaleEffect(x: 1, y: scaleY, anchor: .trailing)
                .rotationEffect(.degrees(rotation))
                .offset(x: tx, y: ty)
                .brightness(brightness)
                .animation(
                    (isFront && store.isDraggingCard && !isPeeling) ? nil : .spring(duration: 0.24, bounce: 0.10),
                    value: tx
                )
                .animation(.spring(duration: 0.22, bounce: 0.10), value: scaleY)
                .zIndex(z)
            }
        }
        .frame(width: DeckLayout.peelRunway + DeckLayout.stageWidth, height: deckHeight, alignment: .topLeading)
        .onContinuousHover(coordinateSpace: .local) { phase in
            handleDeckHover(phase: phase, deckHeight: deckHeight, orderedIDs: orderedIDs)
        }
        .onChange(of: store.deckOrder) { _, _ in clearHover() }
    }

    // MARK: - Persistent Physical Card (Colored Left Spine NEVER Disappears on Focus!)

    private func persistentTaskCard(
        item: Item,
        depth: Int,
        total: Int,
        isFront: Bool,
        pull: CGFloat,
        pct: CGFloat
    ) -> some View {
        let spineColor = GroupStyle.color(for: item.group)
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFront ? 6 : 13,
            bottomLeadingRadius: 13,
            bottomTrailingRadius: 13,
            topTrailingRadius: isFront ? 6 : 13
        )
        let groupCount = store.countInGroup(item.group)

        return HStack(spacing: 0) {
            // Permanent colored left spine (identical on back and front cards for object permanence)
            VStack(spacing: 6) {
                Text("\(groupCount)")
                    .font(.system(size: 9, weight: .heavy).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 15, height: 15)
                    .background(Color.black.opacity(0.28))
                    .clipShape(Circle())

                Text(item.group)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
                    .fixedSize()
                    .rotationEffect(.degrees(-90))
                    .frame(width: 16, height: 118)

                Spacer(minLength: 0)

                if let load = item.cognitiveLoad {
                    Circle()
                        .fill(load.color)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1))
                        .help("\(load.label) cognitive load")
                }
            }
            .padding(.vertical, 10)
            .frame(width: DeckLayout.spineStep)
            .frame(maxHeight: .infinity)
            .background(spineColor)
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1)
            }

            // Solid dark card body
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    // Header strip
                    HStack(spacing: 6) {
                        if let deck = store.deckBadge(for: item.id) {
                            HStack(spacing: 4) {
                                Circle().fill(deck.accentColor).frame(width: 5.5, height: 5.5)
                                Text(deck.name)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(deck.accentColor.opacity(0.20))
                            .clipShape(Capsule())
                        }
                        if let load = item.cognitiveLoad {
                            LoadBadge(load: load)
                        }
                        if let atts = item.attachments, !atts.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "paperclip")
                                Text("\(atts.count)")
                            }
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.58, green: 0.77, blue: 0.99))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.18))
                            .clipShape(Capsule())
                        }
                        if let news = store.news[item.id] { NewsTag(text: news) }
                        if item.waiting {
                            Text("WAITING")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }
                        Text("\(depth + 1)/\(total)")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.45))

                        Spacer(minLength: 4)

                        if isFront {
                            Button(details ? "Less" : "Details") {
                                withAnimation(.spring(duration: 0.24, bounce: 0.08)) { details.toggle() }
                            }
                            .font(.system(size: 11, weight: .medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(red: 0.38, green: 0.65, blue: 0.98))
                        }
                    }

                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(details && isFront ? 3 : 2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let p = item.progress {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.label).font(.caption2).foregroundStyle(.white.opacity(0.6))
                            ProgressView(value: min(max(p.value, 0), 1)).tint(.blue)
                        }
                    }

                    if let metrics = item.metrics, !metrics.isEmpty {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(metrics, id: \.label) { m in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(m.value).font(.callout.bold().monospacedDigit()).foregroundStyle(.white)
                                    Text(m.label).font(.caption2).foregroundStyle(.white.opacity(0.55))
                                    if let note = m.note { Text(note).font(.caption2).foregroundStyle(.orange) }
                                }
                            }
                        }
                    }

                    if details && isFront {
                        ScrollView { detail(item) }
                            .frame(maxHeight: .infinity)
                    } else if !item.why.isEmpty {
                        Text(item.why)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(3)
                    }

                    Spacer(minLength: 0)

                    // Actions row
                    HStack(spacing: 6) {
                        if let link = item.link, ExternalLinks.resolvedOpenURL(for: link) != nil {
                            let label = item.links?.first?.label ?? (ExternalLinks.isT3Thread(link) ? "Open chat" : "Open")
                            let isThread = ExternalLinks.isT3Thread(link)
                            Button { ExternalLinks.open(link) } label: {
                                HStack(spacing: 4) {
                                    if isThread {
                                        Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 10))
                                    }
                                    Text(label)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isThread ? Color(red: 0.58, green: 0.77, blue: 0.99) : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(isThread ? Color.blue.opacity(0.16) : Color.white.opacity(0.10))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isThread ? Color.blue.opacity(0.32) : Color.white.opacity(0.14)))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .help(isThread ? "Open T3 thread" : link)
                        }
                        if let thread = item.thread, thread != item.link, ExternalLinks.resolvedOpenURL(for: thread) != nil {
                            Button { ExternalLinks.open(thread) } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 10))
                                    if item.link == nil { Text("Open chat").font(.system(size: 11, weight: .medium)) }
                                }
                                .foregroundStyle(Color(red: 0.58, green: 0.77, blue: 0.99))
                                .padding(.horizontal, item.link == nil ? 9 : 7)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.16))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.blue.opacity(0.32)))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .help("Open T3 thread")
                        }
                        if let draft = item.draft {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(draft, forType: .string)
                                copied = item.id
                            } label: {
                                Text(copied == item.id ? "Copied" : "Copy draft")
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.10))
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 4)

                        Button { store.mark(item.id, "skipped") } label: {
                            Text("Skip")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.09))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14)))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)

                        Button { store.mark(item.id, "done") } label: {
                            Text("Done")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color(red: 0.04, green: 0.52, blue: 1.0))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                // Elastic stretch commit indicator bar at bottom of front card
                GeometryReader { bar in
                    ZStack(alignment: pull < 0 ? .trailing : .leading) {
                        Rectangle().fill(Color.white.opacity(0.05))
                        if pull != 0 {
                            Capsule()
                                .fill(pct >= 1 ? Color(red: 0.29, green: 0.87, blue: 0.50) : Color.orange)
                                .frame(width: bar.size.width * pct)
                        }
                    }
                }
                .frame(height: 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(cardBG)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.19), lineWidth: 1))
        .overlay(Flash(count: store.flashes[item.id] ?? 0, color: store.tint(item.id)).clipShape(shape))
        .shadow(color: .black.opacity(0.45), radius: 12, x: -5, y: 8)
        .onHover { over in if isFront && !over { store.seen(item.id) } }
    }

    // MARK: - Expanded Card Detail Section

    private func section<Content: View>(_ title: String, tint: Color = .white, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.5))
            content()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(tint == .white ? 0.06 : 0.18))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func detail(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.why.isEmpty {
                Text(item.why).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.75)).textSelection(.enabled)
            }
            if let you = item.you, !you.isEmpty {
                section("Your part") { Text(you).font(.system(size: 11)).textSelection(.enabled) }
            }
            if item.updated != nil || item.thread != nil {
                section("Latest" + (day(item.updatedAt).map { " · " + ($0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute())) } ?? "")) {
                    if let updated = item.updated { Text(updated).font(.system(size: 11)).textSelection(.enabled) }
                    if let thread = item.thread, ExternalLinks.resolvedOpenURL(for: thread) != nil {
                        Button { ExternalLinks.open(thread) } label: {
                            Label("Open chat", systemImage: "bubble.left.and.text.bubble.right")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(red: 0.38, green: 0.65, blue: 0.98))
                        }
                        .buttonStyle(.plain)
                        .help(ExternalLinks.resolvedOpenURL(for: thread)?.absoluteString ?? thread)
                    }
                }
            }
            if let atts = item.attachments, !atts.isEmpty {
                section("Attachments") {
                    ForEach(atts) { att in
                        HStack(spacing: 6) {
                            Image(systemName: att.kind == "image" ? "photo" : "doc.text")
                                .font(.system(size: 11))
                                .foregroundStyle(.blue)
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: att.path)) } label: {
                                Text(att.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(red: 0.58, green: 0.77, blue: 0.99))
                            Spacer()
                            Text("\(att.sizeLabel) · \(att.retention ?? "24h")")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                }
            }
            let extraLinks = (item.links ?? []).filter { $0.url != item.thread }
            if !extraLinks.isEmpty {
                section("Links") {
                    ForEach(extraLinks, id: \.url) { link in
                        if ExternalLinks.resolvedOpenURL(for: link.url) != nil {
                            Button { ExternalLinks.open(link.url) } label: {
                                Label(link.label, systemImage: ExternalLinks.isT3Thread(link.url) ? "bubble.left.and.text.bubble.right" : "link")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(red: 0.38, green: 0.65, blue: 0.98))
                            }
                            .buttonStyle(.plain)
                            .help(link.url)
                        }
                    }
                }
            }
            if let captureDelivery = store.captureDelivery(item.id) {
                noteDeliveryRow(
                    delivery: captureDelivery,
                    onRetry: { store.retryCaptureSend(item.id, startThread: false) },
                    onStartThread: { store.retryCaptureSend(item.id, startThread: true) }
                )
            }
            if let notes = store.state(item.id).notes, !notes.isEmpty {
                section("Your notes", tint: .blue) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(notes.enumerated()), id: \.offset) { idx, note in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("• \(note)").font(.system(size: 11)).textSelection(.enabled)
                                if let delivery = store.noteDelivery(item.id, index: idx) {
                                    noteDeliveryRow(
                                        delivery: delivery,
                                        onRetry: { store.retryNoteSend(item.id, index: idx, startThread: false) },
                                        onStartThread: { store.retryNoteSend(item.id, index: idx, startThread: true) }
                                    )
                                }
                            }
                        }
                    }
                }
            }
            if let spec = item.chart { chart(spec) }
            if let live = item.live, let url = URL(string: live.url) {
                LiveView(url: url).frame(height: live.height ?? 160).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if let draft = item.draft {
                section("Draft") { Text(draft).font(.system(size: 11)).textSelection(.enabled) }
            }
            if let steps = item.steps, !steps.isEmpty {
                let open = stepsOpen == item.id
                Button { stepsOpen = open ? nil : item.id } label: {
                    Label("Skydive steps (\(steps.count))", systemImage: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    if let apps = item.apps { Text("Apps: \(apps)").font(.caption2.bold()).foregroundStyle(.orange) }
                    ForEach(Array(steps.enumerated()), id: \.offset) { n, step in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("\(n + 1).").font(.caption2).monospacedDigit().foregroundStyle(.white.opacity(0.5))
                            Text(step).font(.system(size: 11)).textSelection(.enabled)
                        }
                    }
                }
            }

            // Inline quick note bar
            let target = store.noteComposerTarget(for: item)
            HStack(spacing: 5) {
                HStack(spacing: 4) {
                    TextField("Add a note…", text: Binding(get: { store.state(item.id).feedback }, set: { store.setFeedback(item.id, $0) }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($noteFocused)
                        .onSubmit { store.submit(item.id) }
                    Text(target.label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(
                            target.isT3 ? Color(red: 0.37, green: 0.92, blue: 0.83)
                            : target.isWait ? (store.listening ? Color(red: 0.43, green: 0.91, blue: 0.72) : Color(red: 0.98, green: 0.75, blue: 0.14))
                            : Color.white.opacity(0.55)
                        )
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            target.isT3 ? Color(red: 0.12, green: 0.42, blue: 0.48).opacity(0.42)
                            : target.isWait ? (store.listening ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                            : Color.white.opacity(0.08)
                        )
                        .clipShape(Capsule())
                        .fixedSize()
                }
                .padding(.leading, 7)
                .padding(.trailing, 4)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.windows.first { $0 is FloatingPanel }?.makeKey()
                    noteFocused = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                    }
                } label: {
                    Image(systemName: "mic.fill").font(.system(size: 11)).target()
                }
                .buttonStyle(.plain)
                Button("Send") { store.submit(item.id) }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .disabled(store.state(item.id).feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func noteDeliveryRow(
        delivery: NoteDelivery,
        onRetry: @escaping () -> Void,
        onStartThread: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            switch delivery.status {
            case "sending":
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini).scaleEffect(0.55)
                    Text("Sending…").font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(Color(red: 0.58, green: 0.77, blue: 0.99))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.16))
                .clipShape(Capsule())
            case "sent":
                let badgeText: String = {
                    switch delivery.target {
                    case "t3-catch-up": return "Sent · Catch-up"
                    case "t3-new-thread": return "Sent · New T3"
                    default: return "Sent · T3 thread"
                    }
                }()
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 9.5))
                    Text(badgeText).font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.green.opacity(0.16))
                .clipShape(Capsule())

                Spacer(minLength: 4)

                if let thread = delivery.thread, ExternalLinks.resolvedOpenURL(for: thread) != nil {
                    Button("Open") { ExternalLinks.open(thread) }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(red: 0.38, green: 0.65, blue: 0.98))
                        .buttonStyle(.plain)
                }
            case "queued":
                HStack(spacing: 4) {
                    Circle()
                        .fill(store.listening ? Color(red: 0.29, green: 0.87, blue: 0.50) : Color(red: 0.98, green: 0.75, blue: 0.14))
                        .frame(width: 5.5, height: 5.5)
                    Text("Queued · altimeter wait").font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(store.listening ? Color(red: 0.43, green: 0.91, blue: 0.72) : Color(red: 0.98, green: 0.75, blue: 0.14))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background((store.listening ? Color.green : Color.orange).opacity(0.16))
                .clipShape(Capsule())
            case "no-thread":
                HStack(spacing: 4) {
                    Circle().fill(Color.white.opacity(0.45)).frame(width: 5.5, height: 5.5)
                    Text("Saved · no thread").font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.10))
                .clipShape(Capsule())

                Spacer(minLength: 4)

                Button("Start T3", action: onStartThread)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.18)))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .buttonStyle(.plain)
            default:
                let errSuffix = delivery.error.map { $0.isEmpty ? "" : " · \($0.prefix(24))" } ?? ""
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                    Text("Failed\(errSuffix)").font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.red.opacity(0.18))
                .clipShape(Capsule())
                .help(delivery.error ?? "Dispatch failed")

                Spacer(minLength: 4)

                Button("Retry", action: onRetry)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.red.opacity(0.32)))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .buttonStyle(.plain)
            }
        }
        .padding(.leading, 8)
    }

    private func chart(_ spec: ChartSpec) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(spec.title).font(.caption.bold())
            Chart(spec.points, id: \.x) { p in
                if spec.kind == "line" {
                    LineMark(x: .value("", p.x), y: .value("", p.y)); PointMark(x: .value("", p.x), y: .value("", p.y))
                } else {
                    BarMark(x: .value("", p.x), y: .value("", p.y)).annotation(position: .top) { Text(p.y.formatted()).font(.caption2) }
                }
            }
            .foregroundStyle(.blue).frame(height: 100)
        }
    }

    // MARK: - Quick Capture Card (Dock Click When Empty or + New)

    private var quickCaptureCard: some View {
        let draftBinding = Binding<String>(
            get: { store.saved.draft ?? "" },
            set: { store.setDraft($0) }
        )
        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Dial(height: 0).frame(width: 17, height: 17)
                Text(store.waitingOnYou == 0 ? "Quick Capture" : "New Task")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                if store.showDeckBar, let targetDeck = store.captureDeck {
                    Button { store.cycleCaptureDeck() } label: {
                        HStack(spacing: 4) {
                            Circle().fill(targetDeck.accentColor).frame(width: 5.5, height: 5.5)
                            Text(targetDeck.name)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(targetDeck.accentColor.opacity(0.24))
                        .overlay(Capsule().strokeBorder(targetDeck.accentColor.opacity(0.5)))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Target deck (click to switch)")
                }
                Spacer()
                Button { store.cycleDraftTTL() } label: {
                    Text(store.draftTTL.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.09))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16)))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Click to change auto-cleanup window for pasted content")

                Button { store.closeQuickCapture() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in (NSApp.delegate as? AppDelegate)?.drag() }
                    .onEnded { _ in (NSApp.delegate as? AppDelegate)?.grab = nil }
            )

            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                if !store.draftAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(store.draftAttachments) { att in
                                attachmentChip(att)
                            }
                        }
                    }
                    .frame(height: 38)
                }

                ZStack(alignment: .topLeading) {
                    if (store.saved.draft ?? "").isEmpty {
                        Text("Type a task, press ⌘V to paste a screenshot/log, or click Voice…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.36))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    PasteableTextView(
                        text: draftBinding,
                        placeholder: "",
                        autoFocus: true,
                        dictationTrigger: dictationTrigger,
                        onInterceptPaste: { store.stagePasteboard(stageLongText: true) },
                        onSubmitShortcut: { store.add() },
                        onDropFiles: { store.stageFileURLs($0) }
                    )
                    .frame(height: 82)
                }
                .background(Color.white.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.13)))
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)

            HStack(spacing: 7) {
                Button { dictationTrigger += 1 } label: {
                    Label("Voice", systemImage: "mic.fill")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14)))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("Start system dictation")

                Button { _ = store.stagePasteboard(stageLongText: true) } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14)))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("Attach clipboard screenshot, file, or text (⌘V)")

                Spacer()

                Button { store.add() } label: {
                    Text("Add task")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color(red: 0.04, green: 0.52, blue: 1.0))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled((store.saved.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.draftAttachments.isEmpty)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.16))
        }
        .background(capBG)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.20), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 18, x: 0, y: 10)
    }

    private func attachmentChip(_ att: Attachment) -> some View {
        HStack(spacing: 6) {
            if att.kind == "image", let img = NSImage(contentsOfFile: att.path) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: att.kind == "image" ? "photo" : "doc.text.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.blue.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(att.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(att.sizeLabel) · \(att.isManaged ? store.draftTTL.shortLabel : "ref")")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: 130, alignment: .leading)
            Button { store.removeDraftAttachment(att) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.14)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Settings Popover (~/.altimeter/settings.json)

    var settingsPopover: some View {
        let ordered = store.settings.catchUp.fallbackOrder.filter { store.settings.harnesses[$0] != nil }
        let rest = store.settings.harnesses.keys.filter { !ordered.contains($0) }.sorted()
        let names = ordered + rest
        let conn = store.connection
        let statusLabel: String = {
            switch conn.mode {
            case "t3-code": return store.isT3Configured ? "T3 Code · Live" : "T3 Code · Offline"
            case "claude-wait": return store.listening ? "Wait · Live" : "Wait · Idle"
            default: return "Custom"
            }
        }()
        let statusColor: Color = {
            switch conn.mode {
            case "t3-code": return store.isT3Configured ? Color(red: 0.29, green: 0.87, blue: 0.50) : Color.gray
            case "claude-wait": return store.listening ? Color(red: 0.29, green: 0.87, blue: 0.50) : Color(red: 0.98, green: 0.75, blue: 0.14)
            default: return Color(red: 0.58, green: 0.77, blue: 0.99)
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(store.decks.count > 1 && !store.singleDeckMode ? "Connection · \(store.activeDeck?.name ?? "Default")" : "Connection")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusLabel).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(statusColor)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(statusColor.opacity(0.16))
                .clipShape(Capsule())
            }

            Picker("Connection", selection: Binding(
                get: { store.connection.mode },
                set: { store.setConnectionMode($0) }
            )) {
                Text("T3 Code").tag("t3-code")
                Text("Claude (wait)").tag("claude-wait")
                Text("Custom").tag("custom")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if conn.mode != "claude-wait" {
                HStack {
                    Text("Send notes").font(.system(size: 11.5))
                    Spacer()
                    Picker("Send notes", selection: Binding(
                        get: { store.connection.noteSend },
                        set: { next in store.updateConnection { $0.noteSend = next } }
                    )) {
                        Text("Task → Catch-up").tag("task-or-catchup")
                        Text("Task thread only").tag("task-only")
                        Text("Queue only").tag("queue-only")
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }

                if conn.noteSend != "queue-only" {
                    HStack {
                        Text("No thread").font(.system(size: 11.5))
                        Spacer()
                        Picker("No thread", selection: Binding(
                            get: { store.connection.noThread },
                            set: { next in store.updateConnection { $0.noThread = next } }
                        )) {
                            Text("Start T3 thread").tag("start-thread")
                            Text("Save only").tag("save-only")
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 158)
                    }
                }
            }

            Divider()

            HStack {
                Text("Catch-up").font(.system(size: 12, weight: .semibold))
                Spacer()
                Picker("Primary", selection: Binding(
                    get: { store.settings.catchUp.harness },
                    set: { next in
                        var s = store.settings
                        s.catchUp.harness = next
                        s.catchUp.fallbackOrder = [next] + s.catchUp.fallbackOrder.filter { $0 != next }
                        store.saveSettings(s)
                    }
                )) {
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 118)
            }

            ForEach(names, id: \.self) { name in
                if let cfg = store.settings.harnesses[name] {
                    let modelChoices = Array(NSOrderedSet(array: (cfg.models ?? []) + [cfg.model])) as? [String] ?? [cfg.model]
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(
                            get: { store.settings.harnesses[name]?.enabled ?? false },
                            set: { on in
                                var s = store.settings
                                s.harnesses[name]?.enabled = on
                                store.saveSettings(s)
                            }
                        )) {
                            Text(name).font(.system(size: 11.5, weight: .medium))
                        }
                        .toggleStyle(.checkbox)
                        .frame(width: 134, alignment: .leading)

                        Picker("Model", selection: Binding(
                            get: { store.settings.harnesses[name]?.model ?? "" },
                            set: { m in
                                var s = store.settings
                                s.harnesses[name]?.model = m
                                store.saveSettings(s)
                            }
                        )) {
                            ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .disabled(!cfg.enabled)
                    }
                }
            }

            Divider()

            updatesSettingsSection

            Divider()

            HStack(spacing: 8) {
                Button("Open") { store.openSettingsFile() }.controlSize(.small).help("Open settings.json")
                Button("Log") { store.openCatchUpLog() }.controlSize(.small).help("View catch-up.log")
                if !store.singleDeckMode {
                    Button("+ Deck") {
                        showSettings = false
                        newDeckName = ""
                        newDeckMode = store.connection.mode == "claude-wait" ? "t3-code" : "claude-wait"
                        newDeckAccent = newDeckMode == "claude-wait" ? "terracotta" : "teal"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            showAddDeck = true
                        }
                    }
                    .controlSize(.small)
                    .help("Add another harness deck")
                }
                if let thread = store.lastCatchUpThread {
                    Button("Open chat") { ExternalLinks.open(thread) }.controlSize(.small)
                }
                Spacer()
                Button("Run now") {
                    showSettings = false
                    store.requestCatchUp()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(width: 358)
    }

    private var updatesSettingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Updates").font(.system(size: 12, weight: .semibold))
                Text("v\(AltimeterVersion.current)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Auto", isOn: $updater.autoCheck)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }

            HStack(spacing: 8) {
                switch updater.state {
                case .idle:
                    Text("GitHub Releases")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check") { updater.check() }.controlSize(.small)

                case .checking:
                    ProgressView().controlSize(.mini)
                    Text("Checking…").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()

                case .upToDate(let v):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50))
                    Text("Up to date (v\(v))").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check") { updater.check() }.controlSize(.small)

                case .available(let release):
                    VStack(alignment: .leading, spacing: 1) {
                        Text("v\(release.version.description) available")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50))
                        if !release.firstNoteLine.isEmpty {
                            Text(release.firstNoteLine)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button("Notes") { NSWorkspace.shared.open(release.pageURL) }.controlSize(.small)
                    Button("Update") { updater.install() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)

                case .downloading(let progress):
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: .infinity)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)

                case .installing:
                    ProgressView().controlSize(.mini)
                    Text("Installing…").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()

                case .failed(let message):
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52))
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") { updater.check() }.controlSize(.small)
                }
            }
        }
    }

    // MARK: - Compact Stats Drawer

    private var statsCard: some View {
        let week = store.week(), today = week.last!
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ForEach([("added", "\(today.added)"), ("done", "\(today.done)"), ("carried", "\(today.carried)"), ("from apps", "\(today.sent)"), ("typical", today.typical)], id: \.0) { label, value in
                    VStack(spacing: 0) {
                        Text(value).font(.callout.bold().monospacedDigit()).foregroundStyle(.white)
                        Text(label).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                    }.frame(maxWidth: .infinity)
                }
            }
            Chart(week) { d in
                BarMark(x: .value("Day", d.id, unit: .day), y: .value("Tasks", d.added)).foregroundStyle(by: .value("", "Added")).position(by: .value("", "Added"))
                BarMark(x: .value("Day", d.id, unit: .day), y: .value("Tasks", d.done)).foregroundStyle(by: .value("", "Done")).position(by: .value("", "Done"))
            }
            .chartForegroundStyleScale(["Added": Color.gray, "Done": Color.green])
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true) } }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
            .frame(height: 88)
        }
        .padding(10)
        .background(cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.18)))
        .shadow(color: .black.opacity(0.42), radius: 12, x: 0, y: 8)
    }
}
