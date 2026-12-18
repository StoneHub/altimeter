// Records docs/: the real window and the real `altimeter` command, on a drawn desktop with sample tasks.
// The window stays off screen, so nothing of yours gets recorded. Run it with Scripts/demo/record.sh.
import AppKit
import SwiftUI

let root = CommandLine.arguments[2], out = CommandLine.arguments[3], scene = CommandLine.arguments[4]

final class Stage: ObservableObject {
    @Published var term: [(text: String, typed: Bool)] = []
    @Published var mouse = CGPoint(x: 408, y: 470)
    @Published var pressed = false
    @Published var line = 0
    @Published var up = true // the Altimeter window
    @Published var diver: CGPoint?
    @Published var address = ""
    @Published var page = ""
    @Published var pick = 0
}

struct Pointer: View {
    let pressed: Bool
    var color = Color.black
    var body: some View {
        Path { p in
            p.addLines([(0, 0), (0, 17), (4, 13.4), (6.8, 19.6), (9.8, 18.3), (7, 12.2), (12.4, 12.2)].map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath()
        }
        .fill(color).stroke(.white, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)).frame(width: 14, height: 20)
        .shadow(color: .black.opacity(0.4), radius: 2, y: 1).scaleEffect(pressed ? 0.8 : 1, anchor: .topLeading)
        .background(alignment: .topLeading) { Circle().fill(.white.opacity(pressed ? 0.45 : 0)).frame(width: 26, height: 26).offset(x: -13, y: -13) }
    }
}

let backdrop = LinearGradient(colors: [Color(red: 0.99, green: 0.55, blue: 0.22), Color(red: 0.86, green: 0.28, blue: 0.20), Color(red: 0.36, green: 0.16, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)

struct Scene: View {
    @ObservedObject var stage: Stage
    let store: Store
    let lines = scene == "skydive" ? ["Press Skydive. Let go.", "It calls when it needs you."] : scene == "add" ? ["You type three words.", "Your agent does the rest."] : ["Everyone has a to-do list.", "Your agents have this one too."]
    var body: some View {
        ZStack(alignment: .topLeading) {
            backdrop
            VStack(alignment: .leading, spacing: 2) {
                ForEach(0..<2, id: \.self) { n in
                    Text(lines[n]).font(.system(size: 26, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(n == 0 || stage.line > 0 ? 1 : 0.35))
                }
            }.offset(x: 30, y: 34)
            if scene == "skydive" { Browser(stage: stage).offset(x: 30, y: 150) } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 9, height: 9) }
                    Text("your agent").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
                }.padding(.horizontal, 11).padding(.vertical, 8)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(stage.term.enumerated()), id: \.offset) { _, l in
                        Text("\(Text(l.typed ? "$ " : "").foregroundStyle(.orange))\(l.text)")
                            .foregroundStyle(.white.opacity(l.typed ? 1 : 0.6)).fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.system(size: 12.5, design: .monospaced)).padding(.horizontal, 13).padding(.top, 4)
            }
            .frame(width: 378, height: 286, alignment: .topLeading).background(Color(red: 0.08, green: 0.08, blue: 0.10).opacity(0.94))
            .clipShape(RoundedRectangle(cornerRadius: 11)).shadow(color: .black.opacity(0.35), radius: 18, y: 12).offset(x: 30, y: 176)
            }
            ContentView(store: store).frame(width: 340, height: 444).shadow(color: .black.opacity(0.4), radius: 20, y: 14).offset(x: 432, y: 28)
                .opacity(stage.up ? 1 : 0).scaleEffect(stage.up ? 1 : 0.94, anchor: .bottom)
            if let d = stage.diver {
                HStack(alignment: .top, spacing: 2) {
                    Pointer(pressed: false, color: Color(red: 0.30, green: 0.36, blue: 0.95))
                    Text("skydiver").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color(red: 0.30, green: 0.36, blue: 0.95)).clipShape(Capsule()).offset(y: 15)
                }.fixedSize().offset(x: d.x, y: d.y).transition(.opacity)
            }
            Pointer(pressed: stage.pressed).position(x: stage.mouse.x + 7, y: stage.mouse.y + 10)
        }.frame(width: 800, height: 500).clipped().environment(\.colorScheme, .dark).environment(\.controlActiveState, .key)
    }
}

/// A drawn page for the Skydive loop. The agent's moves are drawn too.
struct Browser: View {
    @ObservedObject var stage: Stage
    private func photo(_ n: Int, _ size: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: [[Color.brown, .gray], [.yellow, .orange], [.mint, .teal]][n - 1], startPoint: .top, endPoint: .bottom)
            Text("\u{1F950}").font(.system(size: size)).rotationEffect(.degrees([-40, 0, 170][n - 1]))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 9, height: 9) }
                Text(stage.address.isEmpty ? "Search or enter an address" : stage.address).font(.system(size: 11)).foregroundStyle(.black.opacity(stage.address.isEmpty ? 0.35 : 0.8))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 4).background(.white).clipShape(Capsule()).padding(.leading, 6)
            }.padding(.horizontal, 11).padding(.vertical, 8).background(Color(white: 0.88))
            ZStack {
                Color(red: 0.99, green: 0.98, blue: 0.95)
                if stage.page == "photos" {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Three photo options").font(.system(size: 17, weight: .bold, design: .serif)).foregroundStyle(.black.opacity(0.8))
                        HStack(spacing: 12) {
                            ForEach(1..<4) { n in
                                photo(n, [44, 70, 36][n - 1]).frame(width: 106, height: 130).clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: stage.pick == n ? 3 : 0).padding(-3))
                            }
                        }
                    }.transition(.opacity)
                } else if stage.page == "preview" {
                    VStack(spacing: 10) {
                        photo(2, 110).frame(height: 156).clipped()
                        Text("The Corner Bakery").font(.system(size: 21, weight: .bold, design: .serif)).foregroundStyle(.black.opacity(0.8))
                        Text("Open from 6. Sold out by 9.").font(.system(size: 12, design: .serif)).foregroundStyle(.black.opacity(0.55))
                        Spacer()
                    }.transition(.opacity)
                }
            }
        }
        .frame(width: 378, height: 312).clipShape(RoundedRectangle(cornerRadius: 11)).shadow(color: .black.opacity(0.35), radius: 18, y: 12)
    }
}

struct Still<V: View>: View {
    let size: CGSize, content: V
    var body: some View {
        ZStack { backdrop; content.frame(width: size.width, height: size.height).shadow(color: .black.opacity(0.4), radius: 20, y: 14) }
            .frame(width: size.width + 80, height: size.height + 80).environment(\.colorScheme, .dark).environment(\.controlActiveState, .key)
    }
}

// CGWindowListCreateImage needs no permission for a program's own window. Newer SDKs hide it, so it is looked up by name.
typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let grabWindow = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Grab.self)

let loop = ["together", "add", "skydive"].contains(scene)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
UserDefaults.standard.register(defaults: ["glass": 0.86, "details": scene == "details", "listOnRight": false])
let store = Store(), stage = Stage()
let view: AnyView
switch scene {
case "details": view = AnyView(Still(size: CGSize(width: 360, height: 760), content: ContentView(store: store)))
case "wide": view = AnyView(Still(size: CGSize(width: 800, height: 850), content: ContentView(store: store, stepsOpen: "launch")))
case "stats": view = AnyView(Still(size: CGSize(width: 360, height: 520), content: ContentView(store: store, showStats: true)))
default: view = AnyView(Scene(stage: stage, store: store))
}
let host = NSHostingView(rootView: view)
let size = host.fittingSize
/// Drawn as the window in use, so the colored parts keep their color.
final class InUse: NSWindow { override var isKeyWindow: Bool { true }; override var isMainWindow: Bool { true } }
let window = InUse(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
window.appearance = NSAppearance(named: .darkAqua)
window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
window.contentView = host
window.orderFrontRegardless()
func shot() -> CGImage { grabWindow(.null, 8, UInt32(window.windowNumber), 1 | 8)!.takeRetainedValue() } // this window only, full resolution
let W = Int(size.width) * 2, H = Int(size.height) * 2
func pixels(_ image: CGImage) -> Data {
    var data = Data(count: W * H * 4)
    data.withUnsafeMutableBytes { p in
        CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
    }
    return data
}

@MainActor func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

/// Types a command into the drawn terminal, runs it for real and shows what it printed.
@MainActor func run(_ args: [String], shown: String, stdin: String = "") async -> Task<Void, Never> {
    stage.term.append(("", true))
    for c in shown { stage.term[stage.term.count - 1].text.append(c); await pause(0.022) }
    await pause(0.25)
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = URL(fileURLWithPath: root + "/altimeter"); p.arguments = args
    p.standardInput = input; p.standardOutput = output
    try! p.run()
    input.fileHandleForWriting.write(Data(stdin.utf8)); try! input.fileHandleForWriting.close()
    return Task.detached {
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        await MainActor.run { for l in text.split(separator: "\n") { stage.term.append((String(l), false)) } }
    }
}
@MainActor func move(_ x: Double, _ y: Double) async { withAnimation(.easeInOut(duration: 0.6)) { stage.mouse = CGPoint(x: x, y: y) }; await pause(0.7) }
@MainActor func click(_ action: () -> Void) async {
    withAnimation(.easeOut(duration: 0.08)) { stage.pressed = true }; await pause(0.14); action()
    withAnimation(.easeOut(duration: 0.15)) { stage.pressed = false }; await pause(0.2)
}

@MainActor func together() async {
    await pause(0.7)
    withAnimation(.easeOut(duration: 0.5)) { stage.line = 1 }
    let invoice = try! String(contentsOfFile: root + "/build/demo-invoice.json", encoding: .utf8)
    _ = await run(["put"], shown: "altimeter put < flour-invoice.json", stdin: invoice)
    await pause(1.8)
    let call = await run(["call", "Which photo goes on the homepage?", "launch"], shown: "altimeter call \"Which photo goes on the homepage?\" launch")
    await pause(1.7)
    await move(560, 290)
    await click {}
    var text = ""
    for c in "Two. Look at that croissant." { text.append(c); store.setFeedback("launch", text); await pause(0.035) }
    await pause(0.3)
    store.submit("launch"); await pause(0.4)
    await move(722, 86)
    await click { if let b = store.banners.first(where: { $0.source == Source.agent }) { store.dismiss(b, open: false) } }
    await call.value
    await pause(0.9)
    _ = await run(["status", "launch", "done"], shown: "altimeter status launch done")
    await pause(2.6)
}

@MainActor func dive(_ x: Double, _ y: Double) async { withAnimation(.easeInOut(duration: 0.5)) { stage.diver = CGPoint(x: x, y: y) }; await pause(0.6) }
@MainActor func show(_ up: Bool) async { withAnimation(.easeInOut(duration: 0.3)) { stage.up = up }; await pause(0.35) }
@MainActor func open(_ address: String, _ page: String) async {
    stage.address = ""
    for c in address { stage.address.append(c); await pause(0.025) }
    withAnimation { stage.page = page }
}

@MainActor func skydive() async {
    await pause(0.7)
    await move(640, 46)
    _ = store.handoff() // what the button does, without touching the clipboard
    await click {}
    await show(false)
    withAnimation { stage.diver = CGPoint(x: 560, y: 380) }; await pause(0.3)
    await dive(190, 166)
    await open("example.com/photos", "photos")
    await pause(0.7)
    await show(true)
    await dive(560, 226)
    var text = ""
    for c in "@me 1: the photos are open" { text.append(c); store.setFeedback("launch", text); await pause(0.035) }
    await pause(0.3)
    store.submit("launch")
    withAnimation(.easeOut(duration: 0.5)) { stage.line = 1 }
    await pause(1.5)
    await move(228, 320)
    await click { withAnimation { stage.pick = 2 } }
    await move(722, 86)
    await click { if let b = store.banners.first { store.dismiss(b, open: false) } }
    await show(false)
    await dive(230, 350)
    await dive(190, 166)
    await open("example.com/preview", "preview")
    await dive(300, 400)
    await pause(1.6)
}

@MainActor func add() async {
    await pause(0.7)
    _ = await run(["wait"], shown: "altimeter wait")
    await pause(0.8)
    await move(540, 284)
    await click {}
    var text = ""
    for c in "order more flour" { text.append(c); store.setDraft(text); await pause(0.05) }
    await pause(0.2)
    await move(738, 284)
    await click { store.add() }
    withAnimation(.easeOut(duration: 0.5)) { stage.line = 1 }
    await move(408, 470)
    await pause(1.4)
    let id = store.items.first { $0.title == "order more flour" }!.id
    let filled: [String: Any] = ["id": id, "title": "Order flour: 40 bags, same as June", "group": "Mail", "why": "Two bags left, so you run out Sunday. The order is written. You only have to send it.",
                                 "links": [["label": "The order", "url": "https://example.com/order"]], "draft": "Hi! Same as last month, please: 40 bags."]
    _ = await run(["put", "--top"], shown: "altimeter put --top < order.json", stdin: String(decoding: try! JSONSerialization.data(withJSONObject: filled), as: UTF8.self))
    _ = await run(["ack", "1"], shown: "altimeter ack 1")
    await pause(3.2)
}

Task { @MainActor in
    await pause(loop ? 0.5 : 2) // charts and text settle
    guard loop else {
        try! NSBitmapImageRep(cgImage: shot()).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out)); exit(0)
    }
    let ff = Process(), pipe = Pipe()
    ff.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    ff.arguments = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(W)x\(H)", "-r", "30", "-i", "-", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "8", "-pix_fmt", "yuv444p", out]
    ff.standardInput = pipe; try! ff.run()
    let write = DispatchQueue(label: "frames"), began = Date()
    var sent = 0, late = 0
    let timer = Timer(timeInterval: 1 / 30, repeats: true) { _ in
        let due = Int(Date().timeIntervalSince(began) * 30) + 1
        guard due > sent else { return }
        let image = shot(), copies = due - sent // a late frame repeats, so the timing stays real
        late += copies - 1; sent = due
        write.async { let d = pixels(image); for _ in 0..<copies { pipe.fileHandleForWriting.write(d) } }
    }
    RunLoop.main.add(timer, forMode: .common)
    if scene == "add" { await add() } else if scene == "skydive" { await skydive() } else { await together() }
    timer.invalidate()
    write.sync {}; try! pipe.fileHandleForWriting.close(); ff.waitUntilExit()
    print("\(sent) frames, \(late) repeated"); exit(0)
}
app.run()
