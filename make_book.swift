// make-book: 영역 선택 → 클릭할 때마다 그 영역 캡처 → PDF로 묶기
// 빌드: swiftc -O make_book.swift -o make-book
// 실행: ./make-book          직접 클릭할 때마다 캡처, [PDF 만들기] 버튼으로 마무리
//       ./make-book 500      클릭 위치(또는 누를 키)를 지정하면 최대 500번 자동 클릭·캡처 후 PDF 만들고 종료
//                            (같은 화면이 두 번 연속 찍히면 = 마지막 페이지, 거기서 멈춤)
//       ./make-book 500 1.0  클릭 후 캡처까지 대기 초 (기본 0.5). 끝나기 전에 멈추면 늘리기
import AppKit
import ImageIO
import PDFKit

let args = Array(CommandLine.arguments.dropFirst())
let clicks = Int(args.first ?? "0") ?? -1 // 0 = 직접 클릭 모드
let delay = Double(args.count > 1 ? args[1] : "0.5") ?? -1 // 화면 전환이 느린 앱이면 늘리기
if args.count > 2 || clicks < 0 || delay < 0 {
    print("사용법: ./make-book [최대 자동 클릭 횟수, 0=직접 클릭] [클릭 후 대기 초, 기본 0.5]")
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
var region = "" // screencapture -R 값 "x,y,w,h" (주 모니터 좌상단 원점)
var clickPoint = CGPoint.zero // 자동 클릭 위치 (주 모니터 좌상단 원점). 키 모드에선 캡처 영역 가운데 = 앞으로 가져올 앱 찾는 데만 씀
var key: (code: CGKeyCode, flags: CGEventFlags, name: String)? // 있으면 클릭 대신 이 키를 누름
var count = 0
var finishing = false
let label = NSTextField(labelWithString: "캡처 0장")
var panel: NSPanel!

func file(_ i: Int) -> URL { dir.appendingPathComponent(String(format: "%04d.png", i)) }

func capture() {
    guard !finishing else { return }
    count += 1
    label.stringValue = clicks > 0 ? "캡처 \(count)장 (최대 \(clicks + 1))" : "캡처 \(count)장"
    let (url, r) = (file(count), region)
    queue.async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R\(r)", url.path]
        try? p.run()
        p.waitUntilExit()
        if !FileManager.default.fileExists(atPath: url.path) {
            print("⚠️ \(url.lastPathComponent) 캡처 실패 — 시스템 설정 > 개인정보 보호 > 화면 기록에서 터미널 허용")
            DispatchQueue.main.async { label.stringValue = "⚠️ 캡처 실패 (터미널 확인)" }
        }
    }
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

func pixels(_ url: URL) -> Data? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    return img.dataProvider?.data as Data?
}

// 다른 바이트가 0.1% 미만이면 같은 화면. 뷰어가 페이지마다 그리는 시각 워터마크 같은 자잘한 변화는 무시
// 실측: 워터마크만 바뀜 59픽셀, 실제 페이지 넘김은 최소 86,685픽셀 (154만 픽셀 중)
// ponytail: 쪽 번호만 다른 빈 페이지 두 장이 연달아 있으면 거기서 멈춤. 문제 되면 기준을 낮추기
func sameScreen(_ a: URL, _ b: URL) -> Bool {
    guard let x = pixels(a), let y = pixels(b), x.count == y.count else { return false }
    let diff = zip(x, y).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
    return diff * 1000 < x.count
}

// 자동 모드: 시작 화면 캡처 → (클릭 → 대기 → 캡처) × 최대 clicks → PDF
// 방금 찍은 게 직전 것과 같으면 클릭해도 안 넘어간 것(마지막 페이지): 그 장은 버리고 끝냄
func autoStep(_ left: Int) {
    capture()
    let n = count
    queue.async { // 캡처가 끝난 뒤 비교
        let same = n > 1 && sameScreen(file(n), file(n - 1))
        if same { try? FileManager.default.removeItem(at: file(n)) }
        DispatchQueue.main.async { // 그다음 클릭
            guard !finishing else { return }
            if same { count -= 1; print("같은 화면이 두 번 찍혀 마지막 페이지로 보고 멈춥니다."); finish(); return }
            guard left > 0 else { finish(); return }
            if let key { press(key) } else { click(clickPoint) }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { autoStep(left - 1) }
        }
    }
}

final class Actions: NSObject {
    @objc func makePDF(_ sender: NSButton) {
        guard count > 0 else { label.stringValue = "아직 캡처가 없어요"; return }
        sender.isEnabled = false
        // delay 뒤에 실행해야 방금 클릭으로 예약된 캡처가 먼저 들어감
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: finish)
    }
}
let actions = Actions()

func startCapturing() {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // nonactivating: 버튼을 눌러도 포커스가 보던 앱에 남고, 이 패널 클릭은 캡처되지 않음
    panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 84),
                    styleMask: [.titled, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.title = "make-book"
    panel.level = .floating
    let button = NSButton(title: clicks > 0 ? "중단하고 PDF 만들기" : "PDF 만들기", target: actions, action: #selector(Actions.makePDF))
    button.frame = NSRect(x: 16, y: 12, width: 168, height: 32)
    label.frame = NSRect(x: 16, y: 52, width: 168, height: 20)
    panel.contentView!.addSubview(label)
    panel.contentView!.addSubview(button)
    panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - 220, y: screen.visibleFrame.maxY - 20))
    panel.orderFrontRegardless()

    if clicks > 0 {
        let how = key.map { "\($0.name) 키" } ?? "클릭 위치 \(Int(clickPoint.x)),\(Int(clickPoint.y))"
        print("영역 \(region), \(how) → 화면이 더 안 바뀔 때까지(최대 \(clicks)번) 넘기며 캡처한 뒤 PDF로 묶고 종료합니다.")
        // 선택 오버레이가 화면에서 실제로 사라진 뒤에 찾아야 함. 바로 찾으면 make-book 자신이 잡혀서
        // 책 앱이 비활성인 채로 남고, 첫 클릭이 창 활성화에만 쓰여 1·2번 장이 같아짐
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            activateApp(at: clickPoint)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { autoStep(clicks) }
        }
    } else {
        print("영역 \(region) → 클릭할 때마다 \(dir.path)/ 에 저장. 끝나면 [PDF 만들기].")
        _ = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: capture)
        }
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
        startCapturing()
    }
    override func mouseDown(with e: NSEvent) { if !picking { start = e.locationInWindow } }
    override func mouseDragged(with e: NSEvent) {
        guard !picking else { return }
        let p = e.locationInWindow
        sel = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        // Cocoa는 좌하단 원점, screencapture·CGEvent는 좌상단 원점
        if picking {
            clickPoint = CGPoint(x: e.locationInWindow.x, y: bounds.height - e.locationInWindow.y)
        } else {
            guard sel.width > 5, sel.height > 5 else { return }
            region = "\(Int(sel.minX)),\(Int(bounds.height - sel.maxY)),\(Int(sel.width)),\(Int(sel.height))"
            clickPoint = CGPoint(x: sel.midX, y: bounds.height - sel.midY)
            if clicks > 0 { picking = true; needsDisplay = true; return }
        }
        window?.orderOut(nil)
        startCapturing()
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
overlay.level = .screenSaver
overlay.isOpaque = false
overlay.backgroundColor = .clear
overlay.contentView = SelectView()
overlay.makeFirstResponder(overlay.contentView)
overlay.orderFrontRegardless()
overlay.makeKey()
print("캡처할 영역을 드래그하세요. (취소: 이 터미널에서 Ctrl+C)")
NSApplication.shared.run()
