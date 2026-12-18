// make-book: 영역 선택 → 영역 확인(화면 조정·다시 지정) → 넘길 때마다 그 영역 캡처 → PDF로 묶기
// 빌드: swiftc -O make_book.swift -o make-book
// 실행: ./make-book          직접 클릭할 때마다 캡처, [PDF 만들기] 버튼으로 마무리
//       ./make-book 500      다음 페이지 버튼(또는 키)을 지정하면 최대 500번 자동으로 넘기며 캡처 후 PDF 만들고 종료
//                            최대 속도: 넘긴 화면이 다 그려지는 즉시 찍고 바로 다음으로. 3초 동안 안 바뀌면 마지막 페이지
//       ./make-book 500 1.0  최대 속도 대신 넘긴 뒤 1.0초 기다렸다 한 번 찍기. 같은 화면이 두 번 연속이면 멈춤
//                            (덜 그려진 채 찍히는 앱이면 이걸로)
import AppKit
import PDFKit
import ScreenCaptureKit

let args = Array(CommandLine.arguments.dropFirst())
let clicks = Int(args.first ?? "0") ?? -1 // 0 = 직접 클릭 모드
let delay = args.count > 1 ? Double(args[1]) ?? -1 : nil // nil = 자동 모드는 최대 속도, 직접 클릭 모드는 0.5초
if args.count > 2 || clicks < 0 || (delay ?? 0) < 0 {
    print("사용법: ./make-book [최대 자동 넘김 횟수, 0=직접 클릭] [넘긴 뒤 대기 초, 생략하면 최대 속도]")
    exit(1)
}
if clicks > 0 && !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) {
    print("자동 클릭·키 입력에는 손쉬운 사용 권한이 필요합니다: 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 터미널을 허용한 뒤 다시 실행하세요.")
    exit(1)
}

let stamp = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let dir = cwd.appendingPathComponent("book-\(stamp)")
let pdfURL = cwd.appendingPathComponent("book-\(stamp).pdf")
let screen = NSScreen.screens[0] // ponytail: 주 모니터만 지원. 보조 모니터가 필요하면 화면마다 오버레이를 띄우면 됨
let queue = DispatchQueue(label: "capture") // 직렬: 순서대로 찍고, PDF는 마지막 캡처가 끝난 뒤 만듦
var region = CGRect.zero // 캡처 영역 (주 모니터 좌상단 원점, 포인트)
var clickPoint = CGPoint.zero // 자동 클릭 위치 (주 모니터 좌상단 원점). 키 모드에선 캡처 영역 가운데 = 앞으로 가져올 앱 찾는 데만 씀
var key: (code: CGKeyCode, flags: CGEventFlags, name: String)? // 있으면 클릭 대신 이 키를 누름
var count = 0
var finishing = false

func file(_ i: Int) -> URL { dir.appendingPathComponent(String(format: "%04d.png", i)) }

// 화면 기록 권한 필요. 완료를 기다리므로 메인 스레드가 아닌 queue에서만 부를 것
func shot() -> CGImage? {
    let done = DispatchSemaphore(value: 0)
    var img: CGImage?
    SCScreenshotManager.captureImage(in: region) { i, _ in img = i; done.signal() }
    done.wait()
    if img == nil {
        print("⚠️ 캡처 실패 — 시스템 설정 > 개인정보 보호 및 보안 > 화면 기록에서 터미널 허용")
        DispatchQueue.main.async { label.stringValue = "⚠️ 캡처 실패 (터미널 확인)" }
    }
    return img
}

func save(_ img: CGImage, _ i: Int) {
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file(i))
}

func bytes(_ img: CGImage?) -> Data? { img?.dataProvider?.data as Data? }

// 다른 바이트가 0.1% 미만이면 같은 화면. 뷰어가 페이지마다 그리는 시각 워터마크 같은 자잘한 변화는 무시
// 실측: 워터마크만 바뀜 59픽셀, 실제 페이지 넘김은 최소 86,685픽셀 (154만 픽셀 중)
// ponytail: 쪽 번호만 다른 빈 페이지 두 장이 연달아 있으면 거기서 멈춤. 문제 되면 기준을 낮추기
func same(_ x: Data?, _ y: Data?) -> Bool {
    guard let x, let y, x.count == y.count else { return false }
    let diff = zip(x, y).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
    return diff * 1000 < x.count
}

// 직접 클릭 모드: 클릭할 때마다 한 장
func capture() {
    guard !finishing else { return }
    count += 1
    label.stringValue = "캡처 \(count)장"
    let n = count
    queue.async { if let img = shot() { save(img, n) } }
}

func finish() {
    guard !finishing else { return }
    finishing = true
    let total = count
    label.stringValue = "PDF 만드는 중…"
    queue.async { // 대기 중인 캡처가 모두 끝난 뒤 실행됨
        let doc = PDFDocument()
        for i in 0..<total {
            if let img = NSImage(contentsOf: file(i + 1)), let page = PDFPage(image: img) {
                doc.insert(page, at: doc.pageCount)
            }
        }
        doc.write(to: pdfURL)
        print("PDF 저장: \(pdfURL.path) (\(doc.pageCount)쪽)")
        DispatchQueue.main.async { NSWorkspace.shared.open(pdfURL); exit(0) }
    }
}

func click(_ p: CGPoint) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(50_000)
    }
}

func press(_ k: (code: CGKeyCode, flags: CGEventFlags, name: String)) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: k.code, keyDown: down)
        e?.flags = k.flags // ⌘·⇧ 같은 조합키, 화살표의 fn 플래그까지 그대로
        e?.post(tap: .cghidEventTap)
        usleep(50_000)
    }
}

// 비활성 창은 첫 클릭을 창 활성화에만 쓰는 앱이 많아서, 클릭 위치의 앱을 미리 앞으로 가져옴
func activateApp(at p: CGPoint) {
    var el: AXUIElement?, pid: pid_t = 0
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success,
          let el, AXUIElementGetPid(el, &pid) == .success else { return }
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
}

// 넘긴 뒤 찍을 화면. nil = 화면이 안 바뀜(마지막 페이지)
func nextPage(after prev: Data?) -> CGImage? {
    if let delay {
        Thread.sleep(forTimeInterval: delay)
        let img = shot()
        return same(bytes(img), prev) ? nil : img
    }
    // 최대 속도: 0.1초 간격으로 보다가 직전 장과 달라졌고 0.1초 동안 그대로면(다 그려짐) 바로 그걸 씀
    // ponytail: 0.1초 넘게 멈췄다가 마저 그리는 앱(이미지가 늦게 뜨는 등)은 덜 그려진 채 찍힘 → 대기 초 인자로
    var last: CGImage?
    let end = Date() + 3
    while Date() < end {
        guard let img = shot() else { return nil }
        let now = bytes(img)
        if !same(now, prev) && same(now, bytes(last)) { return img }
        last = img
        Thread.sleep(forTimeInterval: 0.1)
    }
    return same(bytes(last), prev) ? nil : last // 3초 내내 움직였으면(영역 안 애니메이션 등) 마지막 모습으로
}

// 자동 모드: 시작 화면 → (넘기기 → 찍기) × 최대 clicks → PDF. queue에서 돎
func autoRun() {
    var prev: Data?
    for i in 0...clicks {
        if i > 0 { if let key { press(key) } else { click(clickPoint) } }
        guard let img = nextPage(after: prev) else { print("화면이 더 안 바뀌어 마지막 페이지로 보고 멈춥니다."); break }
        let n = i + 1
        let stopped = DispatchQueue.main.sync { () -> Bool in
            guard !finishing else { return true } // [중단하고 PDF 만들기]
            count = n
            label.stringValue = "캡처 \(n)장 (최대 \(clicks + 1))"
            return false
        }
        if stopped { break }
        save(img, n)
        prev = bytes(img)
    }
    DispatchQueue.main.async(execute: finish)
}

final class Actions: NSObject {
    @objc func redo(_ sender: NSButton) { showOverlay(picking: false) }
    @objc func confirm(_ sender: NSButton) {
        if clicks > 0 { showOverlay(picking: true) } else { startManual() }
    }
    @objc func makePDF(_ sender: NSButton) {
        guard count > 0 else { label.stringValue = "아직 캡처가 없어요"; return }
        sender.isEnabled = false
        // 대기 뒤에 실행해야 방금 클릭으로 예약된 캡처가 먼저 들어감
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? 0.5), execute: finish)
    }
}
let actions = Actions()

// 조작 패널. nonactivating: 버튼을 눌러도 포커스가 보던 앱에 남고, 이 패널 클릭은 캡처되지 않음
// 키 창도 못 되게 막음: 막지 않으면 [확인]을 누를 때 키보드 포커스를 가져가서 자동으로 누르는 키가 책 앱 대신 여기로 옴
final class NoKeyPanel: NSPanel { override var canBecomeKey: Bool { false } }
let panel = NoKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 96),
                    styleMask: [.titled, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
let label = NSTextField(wrappingLabelWithString: "")
let redoButton = NSButton(title: "영역 다시 지정", target: actions, action: #selector(Actions.redo))
let mainButton = NSButton(title: clicks > 0 ? "확인" : "시작", target: actions, action: #selector(Actions.confirm))
panel.title = "make-book"
panel.level = .floating
label.frame = NSRect(x: 16, y: 50, width: 248, height: 36)
redoButton.frame = NSRect(x: 16, y: 12, width: 120, height: 32)
mainButton.frame = NSRect(x: 144, y: 12, width: 120, height: 32)
for v in [label, redoButton, mainButton] { panel.contentView!.addSubview(v) }
panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - 300, y: screen.visibleFrame.maxY - 20))

// 캡처 영역 바로 바깥의 빨간 테두리. 클릭이 통과하고, 영역 밖이라 캡처에 안 찍힘
final class BorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        p.lineWidth = 3
        NSColor.systemRed.setStroke(); p.stroke()
    }
}
let border = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
border.level = .floating
border.isOpaque = false
border.backgroundColor = .clear
border.hasShadow = false
border.ignoresMouseEvents = true
border.contentView = BorderView()

func rectText() -> String { "\(Int(region.minX)),\(Int(region.minY)) \(Int(region.width))×\(Int(region.height))" }

// 영역 확인: 화면을 조정해 보고, 안 맞으면 다시 지정
func showConfirm(_ sel: NSRect) {
    border.setFrame(sel.insetBy(dx: -3, dy: -3), display: true)
    border.orderFrontRegardless()
    label.stringValue = "빨간 테두리 안을 캡처합니다.\n화면을 조정해도 괜찮아요."
    panel.orderFrontRegardless()
    print("영역 \(rectText()). 테두리가 맞으면 [\(mainButton.title)], 안 맞으면 [영역 다시 지정].")
}

func showRunning() {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    redoButton.removeFromSuperview()
    mainButton.title = clicks > 0 ? "중단하고 PDF 만들기" : "PDF 만들기"
    mainButton.action = #selector(Actions.makePDF)
    mainButton.frame = NSRect(x: 16, y: 12, width: 248, height: 32)
    label.stringValue = "캡처 0장"
    border.orderFrontRegardless()
}

func startManual() {
    showRunning()
    print("클릭할 때마다 \(dir.path)/ 에 저장. 끝나면 [PDF 만들기].")
    _ = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? 0.5), execute: capture)
    }
}

func startAuto() {
    showRunning()
    let how = key.map { "\($0.name) 키" } ?? "클릭(\(Int(clickPoint.x)),\(Int(clickPoint.y)))"
    let speed = delay.map { "넘긴 뒤 \($0)초 기다렸다" } ?? "최대 속도로"
    print("\(how)로 넘기며 \(speed) 캡처합니다. 화면이 더 안 바뀌면(최대 \(clicks)번) PDF로 묶고 종료합니다.")
    // 선택 오버레이가 화면에서 실제로 사라진 뒤에 찾아야 함. 바로 찾으면 make-book 자신이 잡혀서
    // 책 앱이 비활성인 채로 남고, 첫 클릭이 창 활성화에만 쓰여 1·2번 장이 같아짐
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        activateApp(at: clickPoint)
        queue.async(execute: autoRun)
    }
}

final class SelectView: NSView {
    var start = NSPoint.zero, sel = NSRect.zero, picking = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        guard picking else { return }
        let names: [UInt16: String] = [123: "←", 124: "→", 125: "↓", 126: "↑", 49: "스페이스", 36: "리턴", 116: "PageUp", 121: "PageDown"]
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        key = (e.keyCode, CGEventFlags(rawValue: UInt64(flags.rawValue)), names[e.keyCode] ?? e.charactersIgnoringModifiers ?? "\(e.keyCode)")
        window?.orderOut(nil)
        startAuto()
    }
    override func mouseDown(with e: NSEvent) { if !picking { start = e.locationInWindow } }
    override func mouseDragged(with e: NSEvent) {
        guard !picking else { return }
        let p = e.locationInWindow
        sel = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        // Cocoa는 좌하단 원점, 캡처·CGEvent는 좌상단 원점
        if picking {
            clickPoint = CGPoint(x: e.locationInWindow.x, y: bounds.height - e.locationInWindow.y)
            window?.orderOut(nil)
            startAuto()
            return
        }
        guard sel.width > 5, sel.height > 5 else { return }
        sel = NSIntegralRect(sel) // 테두리가 영역에 딱 붙도록 정수 좌표로
        region = CGRect(x: sel.minX, y: bounds.height - sel.maxY, width: sel.width, height: sel.height)
        clickPoint = CGPoint(x: sel.midX, y: bounds.height - sel.midY)
        window?.orderOut(nil)
        showConfirm(sel)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill(); bounds.fill()
        NSColor.clear.setFill(); sel.fill(using: .copy)
        NSColor.systemRed.setStroke(); NSBezierPath(rect: sel).stroke()
        let msg = picking ? "다음 페이지 버튼을 클릭하거나, 넘길 때 누를 키(예: →)를 누르세요" : "캡처할 영역을 드래그하세요"
        (msg as NSString).draw(at: NSPoint(x: 40, y: bounds.height - 90),
                               withAttributes: [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white])
    }
}

NSApplication.shared.setActivationPolicy(.accessory)
final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } } // 테두리 없는 창도 키 입력을 받게
let overlay = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
let selectView = SelectView()
overlay.level = .screenSaver
overlay.isOpaque = false
overlay.backgroundColor = .clear
overlay.ignoresMouseEvents = false // 명시해야 영역 구멍(완전 투명)의 클릭도 받음. 안 하면 아래 앱으로 새어 나감
overlay.contentView = selectView
overlay.makeFirstResponder(selectView)

func showOverlay(picking: Bool) {
    border.orderOut(nil) // 오버레이가 자기 테두리를 그림
    selectView.picking = picking
    selectView.needsDisplay = true
    overlay.orderFrontRegardless()
    overlay.makeKey()
}

showOverlay(picking: false)
print("캡처할 영역을 드래그하세요. (취소: 이 터미널에서 Ctrl+C)")
NSApplication.shared.run()
