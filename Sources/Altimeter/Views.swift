import AppKit
import Charts
import SwiftUI
import WebKit

/// A page or local file shown inside a task. Local files reload when they change.
struct LiveView: NSViewRepresentable {
    let url: URL
    final class Coordinator { var stamp: Date?; var shown: URL?; var timer: Timer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.setValue(false, forKey: "drawsBackground")
        let c = context.coordinator
        c.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak view] _ in if let view { load(view, c) } }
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

struct BannerDeck: View {
    let banners: [Banner]
    let focus: (Banner) -> Void
    let close: (Banner, Bool) -> Void
    @State private var hoveredID: String?
    @State private var hoveringDeck = false

    private let height: CGFloat = 44
    private let peek: CGFloat = 32

    var body: some View {
        GeometryReader { area in
            let count = banners.count
            let maxStack = max(0, count - 1)
            let effectivePeek = peek + (hoveringDeck && maxStack > 0 ? 4 : 0)
            let maxReserved = min(CGFloat(maxStack) * effectivePeek, area.size.width * 0.44)
            let step = maxStack > 0 ? maxReserved / CGFloat(maxStack) : 0

            ZStack(alignment: .leading) {
                ForEach(Array(banners.enumerated()).reversed(), id: \.element.id) { index, banner in
                    let isFront = index == 0
                    let leadingInset = CGFloat(maxStack - index) * step
                    let verticalInset: CGFloat = isFront ? 0 : min(CGFloat(index) * 2, 6)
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
        .overlay(Color.black.opacity(hovered ? 0 : 0.12))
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
                HStack(spacing: 7) {
                    Image(systemName: source.icon).font(.system(size: 12, weight: .semibold)).frame(width: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text((!agentWaits ? banner.source : banner.call == nil ? "Your skydiver needs you" : "Your agent needs you") + ((banner.more ?? 0) > 0 ? "  +\(banner.more!) more" : ""))
                            .font(.caption.bold()).lineLimit(1)
                        Text(banner.text).font(.caption).lineLimit(1).opacity(0.95)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(banner.task == nil ? "" : "Show this task")
            if agentWaits {
                Button { close(false) } label: {
                    Text("Continue").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 5).background(Color.white.opacity(0.25)).clipShape(Capsule())
                }.buttonStyle(.plain).help("You're finished. Your agent can go on.")
            } else {
                Button { close(false) } label: { Image(systemName: "xmark").target() }.buttonStyle(.plain).accessibilityLabel("Close the \(banner.source) banner")
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 9).padding(.vertical, 5).frame(maxHeight: .infinity).background(source.color)
        .overlay(Flash(count: count, color: .white))
        .onAppear { count += 1 }
        .onChange(of: banner) { count += 1 }
    }
}

extension Image {
    /// The whole square takes the click, not just the drawn lines. The minus sign alone is 2 points tall.
    func target() -> some View { frame(width: 24, height: 22).contentShape(Rectangle()) }
}

/// How far there is to go. The needle starts most of the way round and comes down to zero, at the top, when everything is done.
struct Dial: View {
    var height: Double // 1 with everything open, 0 when you have landed
    private var turn: Double { height * 0.85 } // a full circle would point back at zero
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.18), lineWidth: 2)
            Circle().trim(from: 0, to: turn).stroke(height == 0 ? Color.green : .orange, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
            Capsule().fill(height == 0 ? Color.green : .orange).frame(width: 2, height: 7).offset(y: -3.5).rotationEffect(.degrees(turn * 360))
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

/// A text box that keeps what is typed to itself, so a key press redraws only this box.
/// The text is saved half a second after the last key.
struct TypingBox: View {
    let prompt: String, button: String, micLabel: String
    let saved: String
    var lines = 1
    let save: (String) -> Void
    let submit: (String) -> Bool // false keeps the text in the box
    @State private var text = ""
    @State private var lastSaved = ""
    @State private var pending: Task<Void, Never>?
    @FocusState private var focused: Bool

    private func send() {
        pending?.cancel()
        if submit(text) { text = ""; lastSaved = "" }
    }
    var body: some View {
        HStack(spacing: 6) {
            TextField(prompt, text: $text, axis: lines > 1 ? .vertical : .horizontal)
                .textFieldStyle(.plain).lineLimit(1...lines).focused($focused).onSubmit(send)
                .padding(.horizontal, 8).padding(.vertical, lines > 1 ? 5 : 4)
                .background(Color.primary.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 7))
            Button {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0 is FloatingPanel }?.makeKey()
                focused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) }
            } label: { Image(systemName: "mic.fill").target() }.buttonStyle(.plain).accessibilityLabel(micLabel)
            Button(button, action: send).controlSize(.small).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { text = saved; lastSaved = saved }
        .onChange(of: saved) { _, new in if new != lastSaved { pending?.cancel(); text = new; lastSaved = new } } // changed somewhere else
        .onChange(of: text) { _, new in
            pending?.cancel()
            guard new != lastSaved else { return }
            pending = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { lastSaved = new; save(new) } }
        }
    }
}

/// Cmd+plus and Cmd+minus. The content keeps its normal layout and is drawn at this scale.
struct Zoomed: View {
    let store: Store
    @AppStorage("zoom") private var zoom = 1.0
    var body: some View {
        GeometryReader { area in
            ContentView(store: store)
                .frame(width: area.size.width / zoom, height: area.size.height / zoom)
                .scaleEffect(zoom, anchor: .topLeading)
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @AppStorage("glass") private var glass = 0.72
    @AppStorage("details") private var details = false
    @AppStorage("listOnRight") private var listOnRight = false
    @State private var hovering = false
    @State private var showGlass = false
    @State var showStats = false
    @State private var copied = ""
    @State var stepsOpen: String? // the task whose Skydive steps are showing

    var body: some View {
        VStack(spacing: 0) {
            header
            if !store.banners.isEmpty {
                BannerDeck(banners: store.banners, focus: { store.focus($0) }, close: { store.dismiss($0, open: $1) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if showStats { stats }
            if let error = store.loadError { Text(error).font(.caption).foregroundStyle(.red).padding(8) }
            GeometryReader { area in
                let size = area.size
                if size.width >= 560 { // wide: the list sits beside the task
                    HStack(spacing: 0) {
                        if !listOnRight { taskPane(wide: true).frame(width: max(220, size.width * 0.36)); Divider() }
                        now(full: true, wide: true).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        if listOnRight { Divider(); taskPane(wide: true).frame(width: max(220, size.width * 0.36)) }
                    }
                } else {
                    VStack(spacing: 0) {
                        now(full: details, wide: false)
                        taskPane(wide: false).frame(maxHeight: details ? size.height * 0.42 : .infinity)
                    }
                }
            }
        }
        .frame(minWidth: 340, maxWidth: .infinity, minHeight: 260, maxHeight: .infinity, alignment: .top)
        .shadow(color: Color(nsColor: .windowBackgroundColor).opacity(glass < 0.9 ? 1 : 0), radius: 1.5)
        // Only the background fades, so the text stays readable. Pointing at the window makes it solid.
        .background(Color(nsColor: .windowBackgroundColor).opacity(hovering ? max(glass, 0.95) : glass))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.18)))
        .contentShape(Rectangle())
        // Any blank spot drags the window. Buttons and text fields keep their own clicks.
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { _ in (NSApp.delegate as? AppDelegate)?.drag() }
            .onEnded { _ in (NSApp.delegate as? AppDelegate)?.grab = nil })
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.3), value: store.banners)
        .onChange(of: details) { _, open in (NSApp.delegate as? AppDelegate)?.resize(open) }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Dial(height: store.tasks.isEmpty ? 0 : Double(store.waitingOnYou) / Double(store.tasks.count)).frame(width: 20, height: 20)
                .help("\(store.waitingOnYou) still up there").accessibilityHidden(true)
            ProgressView(value: Double(store.closed), total: Double(max(store.tasks.count, 1))).tint(.green)
            Text("\(store.closed)/\(store.tasks.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button { store.skydive() } label: {
                Label("Skydive", systemImage: "paperplane.fill").font(.caption.bold())
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Color.primary.opacity(0.12)).clipShape(Capsule())
            }
            .buttonStyle(.plain).fixedSize().help("Copy the tasks for Skydive, or any agent that uses the screen, and hide this window")
            Button { showStats.toggle() } label: { Image(systemName: "chart.bar.fill").target() }
                .buttonStyle(.plain).foregroundStyle(showStats ? Color.orange : Color.primary).accessibilityLabel("Daily numbers")
            Button { showGlass.toggle() } label: { Image(systemName: "circle.lefthalf.filled").target() }
                .buttonStyle(.plain).accessibilityLabel("See-through level")
                .popover(isPresented: $showGlass) {
                    HStack { Text("Clear"); Slider(value: $glass, in: 0.15...1); Text("Solid") }.font(.caption).frame(width: 220).padding(10)
                }
            Button { (NSApp.delegate as? AppDelegate)?.hideWindow() } label: { Image(systemName: "minus").target() }
                .buttonStyle(.plain).accessibilityLabel("Hide the window")
        }
        .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 5)
    }

    @ViewBuilder private func now(full: Bool, wide: Bool) -> some View {
        if let item = store.current { card(item, full: full, wide: wide) }
        else { Text("Nothing to do. You've landed.").font(.callout).padding(16) }
    }

    /// New task and the list, on their own panel so they read apart from the task being worked on.
    private func taskPane(wide: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("TO-DO LIST").font(.caption2.bold()).foregroundStyle(.secondary)
                Text("\(store.waitingOnYou) open").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if wide {
                    Button { listOnRight.toggle() } label: { Image(systemName: listOnRight ? "sidebar.left" : "sidebar.right").target() }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(listOnRight ? "Move the list to the left" : "Move the list to the right")
                        .accessibilityLabel(listOnRight ? "Move the list to the left" : "Move the list to the right")
                }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
            newTask
            list
        }
        .background(Color.black.opacity(0.28))
        .overlay(alignment: .top) { if !wide { Rectangle().fill(Color.primary.opacity(0.25)).frame(height: 1) } }
    }

    private var newTask: some View {
        HStack(spacing: 6) {
            Circle().fill(store.listening ? Color.green : Color.gray.opacity(0.6)).frame(width: 7, height: 7)
                .help(store.listening ? "An agent is listening. New tasks get picked up in seconds." : "No agent is listening. New tasks are saved for the next one.")
                .accessibilityLabel(store.listening ? "An agent is listening" : "No agent is listening. New tasks are saved.")
            TypingBox(prompt: "New task", button: "Add", micLabel: "Dictate a new task", saved: store.saved.draft ?? "", lines: 5,
                      save: { store.setDraft($0) }, submit: { store.setDraft($0); return store.add() })
        }
        .font(.callout).padding(.horizontal, 10).padding(.bottom, 8)
    }

    private var stats: some View {
        let week = store.week(), today = week.last!
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ForEach([("added", "\(today.added)"), ("done", "\(today.done)"), ("carried over", "\(today.carried)"), ("from apps", "\(today.sent)"), ("typical time", today.typical)], id: \.0) { label, value in
                    VStack(spacing: 0) {
                        Text(value).font(.callout.bold().monospacedDigit())
                        Text(label).font(.system(size: 9)).foregroundStyle(.secondary).multilineTextAlignment(.center)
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
            .frame(height: 96)
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func card(_ item: Item, full: Bool, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("NOW").font(.caption2.bold()).foregroundStyle(.orange)
                if let news = store.news[item.id] { NewsTag(text: news) }
                Text(item.title).font(.headline).lineLimit(full ? nil : 2)
                Spacer(minLength: 4)
                if !wide { Button(details ? "Less" : "Details") { details.toggle() }.font(.caption).buttonStyle(.plain).foregroundStyle(.blue) }
            }
            if let p = item.progress {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.label).font(.caption).foregroundStyle(.secondary)
                    ProgressView(value: min(max(p.value, 0), 1))
                }
            }
            if let metrics = item.metrics, !metrics.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(metrics, id: \.label) { m in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(m.value).font(.title3.bold().monospacedDigit())
                            Text(m.label).font(.caption2).foregroundStyle(.secondary)
                            if let note = m.note { Text(note).font(.caption2).foregroundStyle(.orange) }
                        }
                    }
                }
            }
            if full { ScrollView { detail(item) } } else if !item.why.isEmpty { Text(item.why).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            HStack(spacing: 6) {
                if let link = item.link, let url = URL(string: link) { Button("Open page") { NSWorkspace.shared.open(url) } }
                if let draft = item.draft {
                    Button(copied == item.id ? "Copied" : "Copy draft") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(draft, forType: .string); copied = item.id
                    }
                }
                Spacer()
                Button("Skip") { store.mark(item.id, "skipped") }
                Button("Done") { store.mark(item.id, "done") }.buttonStyle(.borderedProminent)
            }.controlSize(.small)
            TypingBox(prompt: "Add a note to this task", button: "Submit", micLabel: "Dictate a note", saved: store.state(item.id).feedback,
                      save: { store.setFeedback(item.id, $0) }, submit: { store.setFeedback(item.id, $0); store.submit(item.id); return true }).font(.caption)
        }
        .padding(10).background(Color.orange.opacity(0.13))
        .overlay(alignment: .leading) { Rectangle().fill(Color.orange).frame(width: 3) }
        .overlay(Flash(count: store.flashes[item.id] ?? 0, color: store.tint(item.id)))
        .onHover { if !$0 { store.seen(item.id) } } // cleared once you have pointed at it and moved on
        .id(item.id)
    }

    private func section<Content: View>(_ title: String, tint: Color = .primary, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            content()
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(tint == .primary ? 0.07 : 0.2)).clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func detail(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if !item.why.isEmpty { Text(item.why).foregroundStyle(.secondary) }
            if item.updated != nil || item.thread != nil {
                section("Latest" + (day(item.updatedAt).map { " · " + ($0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute())) } ?? "")) {
                    if let updated = item.updated { Text(updated).textSelection(.enabled) }
                    if let thread = item.thread, let url = URL(string: thread) {
                        Link(destination: url) { Label("Open the chat", systemImage: "bubble.left.and.text.bubble.right") }.foregroundStyle(.blue)
                    }
                }
            }
            if let you = item.you, !you.isEmpty { section("Your part") { Text(you).textSelection(.enabled) } }
            if let links = item.links, !links.isEmpty {
                section("Links") {
                    ForEach(links, id: \.url) { link in
                        if let url = URL(string: link.url) { Link(destination: url) { Label(link.label, systemImage: "link") }.foregroundStyle(.blue).help(link.url) }
                    }
                }
            }
            if let notes = store.state(item.id).notes, !notes.isEmpty {
                section("Your notes on this task", tint: .blue) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text("• \(note)").textSelection(.enabled) }
                }
            }
            if let spec = item.chart { chart(spec) }
            if let live = item.live, let url = URL(string: live.url) {
                LiveView(url: url).frame(height: live.height ?? 180).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if let draft = item.draft { section("Draft") { Text(draft).textSelection(.enabled) } }
            if let steps = item.steps, !steps.isEmpty {
                let open = stepsOpen == item.id
                Button { stepsOpen = open ? nil : item.id } label: {
                    Label("Skydive steps (\(steps.count))", systemImage: open ? "chevron.down" : "chevron.right").bold().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open {
                    if let apps = item.apps { Text("Apps: \(apps)").font(.caption.bold()).foregroundStyle(.orange) }
                    ForEach(Array(steps.enumerated()), id: \.offset) { n, step in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("\(n + 1).").monospacedDigit().foregroundStyle(.secondary)
                            Text(step).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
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
            .foregroundStyle(.blue).frame(height: 110)
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                let shown = store.shown, current = store.current?.id // worked out once per redraw
                ForEach(Array(shown.enumerated()), id: \.element.id) { n, item in
                    if n == 0 || shown[n - 1].group != item.group {
                        Text(item.group.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
                            .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 1)
                    }
                    row(item, current: item.id == current).id("row-" + item.id)
                }
            }.padding(.bottom, 8)
        }
        .onChange(of: store.flashes) { if let id = store.latest { withAnimation { scroll.scrollTo("row-" + id) } } }
        }
        .frame(minHeight: 70, maxHeight: .infinity)
    }

    private func row(_ item: Item, current: Bool) -> some View {
        let open = store.isOpen(item)
        let old = open ? day(item.created).flatMap { Calendar.current.isDateInToday($0) ? nil : $0 } : nil
        return HStack(spacing: 7) {
            Button { store.mark(item.id, open ? "done" : "open") } label: {
                Image(systemName: open ? "circle" : store.state(item.id).status == "done" ? "checkmark.circle.fill" : "minus.circle")
            }.buttonStyle(.plain).accessibilityLabel(open ? "Mark done: \(item.title)" : "Reopen: \(item.title)")
            if let news = store.news[item.id] { NewsTag(text: news) }
            Button { store.picked = item.id; store.seen(item.id) } label: {
                Text(item.title).strikethrough(!open).foregroundStyle(open ? .primary : .secondary).fontWeight(current ? .bold : .regular)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if store.listening, store.withAgent.contains(item.id) {
                Label("with agent", systemImage: "sparkles").font(.caption2).foregroundStyle(.blue).fixedSize()
            }
            if let p = item.progress, open { ProgressView(value: min(max(p.value, 0), 1)).frame(width: 36) }
            if let old { Text("since \(old.formatted(.dateTime.weekday(.abbreviated)))").font(.caption2).foregroundStyle(.orange) }
        }
        .font(.caption).padding(.horizontal, 10).padding(.vertical, 4)
        .background(current ? Color.orange.opacity(0.22) : .clear)
        .overlay(Flash(count: store.flashes[item.id] ?? 0, color: store.tint(item.id)))
    }
}
