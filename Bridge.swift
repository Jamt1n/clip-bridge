import AppKit
import CryptoKit
import Network

func tr(_ english: String, _ chinese: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
}

/// One clipboard change. Travels as a binary plist sealed with the shared key.
struct Clip: Codable {
    var id = UUID()
    var sender: String
    var time: Date
    var items: [String: Data]
}

enum Wire {
    static let maxBytes = 64 << 20

    static func seal(_ clip: Clip, _ key: SymmetricKey) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body = try ChaChaPoly.seal(encoder.encode(clip), using: key).combined
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    static func open(_ body: Data, _ key: SymmetricKey) throws -> Clip {
        let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: body), using: key)
        return try PropertyListDecoder().decode(Clip.self, from: plain)
    }
}

/// Watches one pasteboard and mirrors it to every peer holding the same key. Main-queue only.
final class Bridge {
    static let service = "_clipbridge._tcp"
    static let kinds: [NSPasteboard.PasteboardType] = [.string, .html, .rtf, .png]
    /// Secrets, throwaway content, files, and clips that already came from another device.
    static let skipped: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "com.apple.is-remote-clipboard", "public.file-url", "local.clipbridge.synced",
    ]

    let id = String(UUID().uuidString.prefix(8))
    var paused = false { didSet { lastCount = pasteboard.changeCount; if !paused { report(tr("Sync resumed", "已恢复同步")) } } }
    var onStatus: (String, Bool) -> Void = { _, _ in }
    private(set) var peers: [NWEndpoint] = []

    private let pasteboard: NSPasteboard
    private let key: SymmetricKey
    private let group: String
    private var lastCount: Int
    private var lastTime = Date.distantPast
    private var latest: UUID?
    private var seen: [UUID: Date] = [:]
    private var timer: Timer?
    private var listener: NWListener?
    private var browser: NWBrowser?

    init(pasteboard: NSPasteboard, key: SymmetricKey) {
        self.pasteboard = pasteboard
        self.key = key
        lastCount = pasteboard.changeCount
        let digest = HMAC<SHA256>.authenticationCode(for: Data("clipbridge-group".utf8), using: key)
        group = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    func start() {
        listen()
        browse()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func report(_ text: String, ok: Bool = true) { onStatus(text, ok) }

    // MARK: Discovery

    private func listen() {
        guard let listener = try? NWListener(using: .tcp) else { return retry { self.listen() } }
        self.listener = listener
        listener.service = .init(name: "\(group)-\(id)", type: Self.service)
        listener.newConnectionHandler = { [weak self] in self?.receive($0) }
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            listener.cancel()
            self?.retry { self?.listen() }
        }
        listener.start(queue: .main)
    }

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            peers = results.map(\.endpoint).filter {
                guard case .service(let name, _, _, _) = $0 else { return false }
                return name.hasPrefix(self.group + "-") && name != "\(self.group)-\(self.id)"
            }
            report(peers.isEmpty ? tr("No other Mac found", "没找到另一台 Mac") : tr("Connected", "已连接"), ok: !peers.isEmpty)
        }
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting: self?.report(tr("Waiting for the network or the Local Network permission", "等待网络或“本地网络”权限"), ok: false)
            case .failed:
                browser.cancel()
                self?.retry { self?.browse() }
            default: break
            }
        }
        browser.start(queue: .main)
    }

    private func retry(_ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: Sending

    private func poll() {
        guard !paused, pasteboard.changeCount != lastCount else { return }
        lastCount = pasteboard.changeCount
        lastTime = Date()
        latest = nil
        let types = pasteboard.types ?? []
        guard Self.skipped.isDisjoint(with: types.map(\.rawValue)) else { return }
        var items: [String: Data] = [:]
        for kind in Self.kinds where types.contains(kind) {
            items[kind.rawValue] = pasteboard.data(forType: kind)
        }
        // Screenshot tools often offer TIFF only, which is many times larger than PNG.
        let tiff = items[NSPasteboard.PasteboardType.png.rawValue] == nil && types.contains(.tiff)
            ? pasteboard.data(forType: .tiff) : nil
        guard !items.isEmpty || tiff != nil else {
            if !types.isEmpty { report(tr("Could not read the clipboard. Check the paste permission", "没有读到剪贴板内容，检查粘贴权限"), ok: false) }
            return
        }
        var clip = Clip(sender: id, time: lastTime, items: items)
        latest = clip.id
        let key = key
        DispatchQueue.global(qos: .userInitiated).async {
            if let tiff, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                clip.items[NSPasteboard.PasteboardType.png.rawValue] = png
            }
            let frame = try? Wire.seal(clip, key)
            DispatchQueue.main.async {
                guard let frame, frame.count <= Wire.maxBytes else { return self.report(tr("Over 64 MB, not synced", "内容超过 64MB，没有同步"), ok: false) }
                guard !self.peers.isEmpty else { return self.report(tr("No other Mac found, not synced", "没找到另一台 Mac，没有同步"), ok: false) }
                for peer in self.peers { self.send(frame, clip.id, to: peer, attempts: 3) }
            }
        }
    }

    private func send(_ frame: Data, _ clip: UUID, to peer: NWEndpoint, attempts: Int) {
        guard latest == clip else { return } // a newer copy replaced it
        let connection = NWConnection(to: peer, using: .tcp)
        var finished = false
        func finish(_ ok: Bool) {
            guard !finished else { return }
            finished = true
            connection.cancel()
            if ok { return report(tr("Sent", "已发送") + " \(Self.clock())") }
            if attempts > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.send(frame, clip, to: peer, attempts: attempts - 1)
                }
            } else if latest == clip { report(tr("Send failed", "发送失败") + " \(Self.clock())", ok: false) }
        }
        connection.stateUpdateHandler = { state in
            if case .failed = state { finish(false) }
        }
        connection.start(queue: .main)
        connection.send(content: frame, completion: .contentProcessed { if $0 != nil { finish(false) } })
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, _ in finish(data?.first == 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(false) }
    }

    // MARK: Receiving

    private func receive(_ connection: NWConnection) {
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { connection.cancel() }
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            guard let self, let head, head.count == 4 else { return connection.cancel() }
            let size = head.reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, size <= Wire.maxBytes else { return connection.cancel() }
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { body, _, _, _ in
                guard let body, body.count == size, let clip = try? Wire.open(body, self.key), self.accept(clip)
                else { return connection.cancel() }
                connection.send(content: Data([1]), contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in })
            }
        }
    }

    /// False means "not authentic or stale"; a duplicate or an outdated clip is acknowledged but not applied.
    private func accept(_ clip: Clip) -> Bool {
        guard clip.sender != id, abs(clip.time.timeIntervalSinceNow) < 60 else { return false }
        seen = seen.filter { $0.value.timeIntervalSinceNow > -180 }
        guard seen.updateValue(Date(), forKey: clip.id) == nil, !paused else { return true }
        poll() // notice a local copy made since the last tick, so the newer one wins
        guard clip.time > lastTime else { return true }
        let kinds = Self.kinds.filter { clip.items[$0.rawValue] != nil }
        guard !kinds.isEmpty else { return true }
        let marker = NSPasteboard.PasteboardType("local.clipbridge.synced")
        pasteboard.declareTypes(kinds + [marker], owner: nil)
        for kind in kinds { pasteboard.setData(clip.items[kind.rawValue]!, forType: kind) }
        pasteboard.setData(Data(), forType: marker)
        lastCount = pasteboard.changeCount
        lastTime = clip.time
        latest = nil
        report(tr("Received", "已接收") + " \(Self.clock())")
        return true
    }

    private static func clock() -> String { Date().formatted(date: .omitted, time: .standard) }
}
