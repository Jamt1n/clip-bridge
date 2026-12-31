import AppKit
import CryptoKit

/// Real Bonjour + TCP between bridges in one process, on private pasteboards.
@main
enum Tests {
    static func spin(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    static func check(_ name: String, _ ok: Bool) {
        print(ok ? "ok   " : "FAIL ", name)
        if !ok { exit(1) }
    }
    static func copy(_ board: NSPasteboard, _ text: String, extra: String? = nil) {
        board.clearContents()
        board.setString(text, forType: .string)
        if let extra { board.setData(Data(), forType: .init(extra)) }
    }

    static func main() {
        let key = SymmetricKey(size: .bits256)
        let boards = (0..<3).map { _ in NSPasteboard.withUniqueName() }
        let a = Bridge(pasteboard: boards[0], key: key)
        let b = Bridge(pasteboard: boards[1], key: key)
        let stranger = Bridge(pasteboard: boards[2], key: SymmetricKey(size: .bits256))
        for bridge in [a, b, stranger] { bridge.start() }
        spin(10) { a.peers.count == 1 && b.peers.count == 1 }
        check("same key finds each other", a.peers.count == 1 && b.peers.count == 1)
        check("different key is not a peer", stranger.peers.isEmpty)

        var start = Date()
        copy(boards[0], "你好 👋")
        spin(5) { boards[1].string(forType: .string) == "你好 👋" }
        check("text a to b", boards[1].string(forType: .string) == "你好 👋")
        print("      text ms:", Int(-start.timeIntervalSinceNow * 1000))
        let settled = boards[0].changeCount
        spin(1)
        check("no echo", boards[0].changeCount == settled)

        copy(boards[1], "back")
        spin(5) { boards[0].string(forType: .string) == "back" }
        check("text b to a", boards[0].string(forType: .string) == "back")

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2880, pixelsHigh: 1800, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        arc4random_buf(rep.bitmapData!, rep.bytesPerRow * 1800 / 2)
        start = Date()
        boards[0].clearContents()
        boards[0].setData(rep.tiffRepresentation!, forType: .tiff)
        spin(15) { boards[1].data(forType: .png) != nil }
        let png = boards[1].data(forType: .png)
        check("tiff image arrives as png", png.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 2880)
        print("      image ms:", Int(-start.timeIntervalSinceNow * 1000), "bytes:", png!.count)

        for type in ["org.nspasteboard.ConcealedType", "public.file-url", "com.apple.is-remote-clipboard"] {
            copy(boards[0], "secret", extra: type)
            spin(1)
            check("skips \(type)", boards[1].string(forType: .string) != "secret")
        }
        a.paused = true
        copy(boards[0], "paused")
        spin(1)
        check("paused sends nothing", boards[1].string(forType: .string) != "paused")
        a.paused = false
        spin(1)
        check("resume does not send the old copy", boards[1].string(forType: .string) != "paused")
        check("stranger received nothing", (boards[2].types ?? []).isEmpty)

        var frame = try! Wire.seal(Clip(sender: "x", time: Date(), items: [:]), key).dropFirst(4)
        frame[frame.endIndex - 1] ^= 1
        check("tampered data is rejected", (try? Wire.open(Data(frame), key)) == nil)
        boards.forEach { $0.releaseGlobally() }
    }
}
