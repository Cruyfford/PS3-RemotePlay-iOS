import Foundation

/// HTTP client for webMAN MOD's web server on the PS3 (port 80 by default).
/// Commands: https://github.com/aldostools/webMAN-MOD/wiki/Web-Commands
final class WebMan {
    var host: String
    var port: Int
    var password: String

    init(host: String, port: Int = 80, password: String = "") {
        self.host = host
        self.port = port
        self.password = password
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 30
        c.httpMaximumConnectionsPerHost = 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    var base: String { port == 80 ? "http://\(host)" : "http://\(host):\(port)" }

    /// Path-style command; keeps '/' and encodes the rest.
    func url(_ path: String) -> URL? {
        let enc = path.addingPercentEncoding(withAllowedCharacters: .webManPath) ?? path
        return URL(string: base + enc)
    }

    @discardableResult
    func get(_ path: String, timeout: TimeInterval = 8) async throws -> Data {
        guard let u = url(path) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
        return data
    }

    func text(_ path: String, timeout: TimeInterval = 8) async throws -> String {
        let d = try await get(path, timeout: timeout)
        return String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
    }

    // MARK: status

    struct Status {
        var cpu: Int?
        var rsx: Int?
        var fan: Int?
        var uptime: String?
        var firmware: String?
    }

    /// Reachability + webMAN check.
    func ping() async -> Bool {
        guard let t = try? await text("/cpursx.ps3", timeout: 3) else { return false }
        return t.localizedCaseInsensitiveContains("CPU") || t.localizedCaseInsensitiveContains("webMAN")
    }

    func status() async throws -> Status {
        let t = try await text("/cpursx.ps3")
        var s = Status()
        s.cpu = Self.firstInt(after: "CPU:", in: t)
        s.rsx = Self.firstInt(after: "RSX:", in: t)
        s.fan = Self.firstInt(after: "FAN:", in: t)
        if let r = t.range(of: "Startup:") ?? t.range(of: "Play:") {
            let tail = t[r.upperBound...].prefix(24)
            s.uptime = String(tail).components(separatedBy: CharacterSet(charactersIn: "<\n")).first?.trimmingCharacters(in: .whitespaces)
        }
        if let r = t.range(of: "Firmware") {
            let tail = t[r.upperBound...].prefix(40)
            s.firmware = String(tail).components(separatedBy: CharacterSet(charactersIn: "<\n")).first?
                .trimmingCharacters(in: CharacterSet(charactersIn: " :"))
        }
        return s
    }

    static func firstInt(after key: String, in t: String) -> Int? {
        guard let r = t.range(of: key) else { return nil }
        var digits = ""
        for ch in t[r.upperBound...].prefix(16) {
            if ch.isNumber { digits.append(ch) } else if !digits.isEmpty { break }
        }
        return Int(digits)
    }

    // MARK: games

    func games() async throws -> [Game] {
        // the XMB list webMAN builds for its "My Games" column
        if let d = try? await get("/dev_hdd0/xmlhost/game_plugin/mygames.xml", timeout: 12) {
            let list = GameParser.parseXML(d)
            if !list.isEmpty { return list }
        }
        // fallback: the web game list
        let html = try await text("/index.ps3", timeout: 25)
        return GameParser.parseIndexHTML(html)
    }

    func refreshGames() async { _ = try? await get("/refresh.ps3", timeout: 60) }

    func play(_ g: Game) async throws { _ = try await get("/play.ps3" + g.path, timeout: 20) }
    func mount(_ g: Game) async throws { _ = try await get("/mount_ps3" + g.path, timeout: 20) }
    func unmount() async throws { _ = try await get("/mount_ps3/unmount") }

    // MARK: system

    func pad(_ buttons: String) async { _ = try? await get("/pad.ps3?" + buttons, timeout: 3) }
    func popup(_ msg: String) async throws { _ = try await get("/popup.ps3?" + msg) }
    func eject() async throws { _ = try await get("/eject.ps3") }
    func insert() async throws { _ = try await get("/insert.ps3") }
    func restart() async throws { _ = try await get("/restart.ps3" + pwd) }
    func shutdown() async throws { _ = try await get("/shutdown.ps3" + pwd) }
    func quitGame() async throws { _ = try await get("/xmb.ps3$exit") }
    func installURL(_ url: String) async throws { _ = try await get("/install.ps3?url=" + url, timeout: 20) }
    func installPath(_ path: String) async throws { _ = try await get("/install.ps3" + path, timeout: 20) }
    func screenshot() async throws { _ = try await get("/browser.ps3$screenshot_xmb", timeout: 15) }

    private var pwd: String { password.isEmpty ? "" : "?pwd=" + password }

    /// URL of a file on the PS3 served by webMAN (icons, covers ...).
    func fileURL(_ path: String) -> URL? { url(path) }
}

extension CharacterSet {
    static let webManPath: CharacterSet = {
        var s = CharacterSet.urlPathAllowed
        s.insert(charactersIn: "?=&$")
        s.remove(charactersIn: "#")
        return s
    }()
}

extension WebMan {
    // MARK: files over HTTP (fallback when FTP is off or stuck)

    /// Parses webMAN's file browser page: rows look like
    /// <tr><td><a class="d" href="/dev_hdd0/game">game</a><td> <a ..>&lt;dir></a> &nbsp; <td>04-Dec-2026 16:33
    func listDir(_ path: String) async throws -> [FTPClient.Entry] {
        var p = path.isEmpty ? "/" : path
        if p != "/" && p.hasSuffix("/") { p.removeLast() }
        let html = try await text(p, timeout: 15)
        guard html.contains("<tr") else { throw URLError(.cannotParseResponse) }
        var out: [FTPClient.Entry] = []
        let row = try NSRegularExpression(pattern: "<tr><td><a class=\"[^\"]*\"[^>]*>(.*?)</a>\\s*<td>(.*?)<td>", options: [.caseInsensitive])
        let ns = html as NSString
        for m in row.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let name = Self.unhtml(Self.stripTags(ns.substring(with: m.range(at: 1))))
            if name.isEmpty || name == "." || name == ".." { continue }
            let sizeCol = Self.unhtml(Self.stripTags(ns.substring(with: m.range(at: 2)))).trimmingCharacters(in: .whitespacesAndNewlines)
            let isDir = sizeCol.contains("<dir>") || p == "/"
            out.append(FTPClient.Entry(name: name, isDir: isDir, size: isDir ? 0 : Self.parseSize(sizeCol)))
        }
        return out.sorted { $0.isDir != $1.isDir ? $0.isDir : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Streams a file from webMAN's web server to the phone.
    func download(_ remote: String, to local: URL, progress: @escaping (Int64) -> Void) async throws {
        guard let u = url(remote) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        req.timeoutInterval = 60
        let (bytes, resp) = try await session.bytes(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let fh = try FileHandle(forWritingTo: local)
        defer { try? fh.close() }
        var buf = Data(); buf.reserveCapacity(256 * 1024)
        var total: Int64 = 0
        for try await b in bytes {
            buf.append(b)
            if buf.count >= 256 * 1024 { fh.write(buf); total += Int64(buf.count); buf.removeAll(keepingCapacity: true); progress(total) }
        }
        if !buf.isEmpty { fh.write(buf); total += Int64(buf.count); progress(total) }
    }

    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
    static func unhtml(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "&nbsp;", with: " ")
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.trimmingCharacters(in: .whitespaces)
    }
    /// "123 B" / "45 KB" / "678 MB" / "2 GB" -> bytes (approximate: webMAN rounds)
    static func parseSize(_ s: String) -> Int64 {
        let parts = s.split(separator: " ")
        guard let n = parts.first.flatMap({ Int64($0) }) else { return 0 }
        let u = parts.count > 1 ? parts[1].uppercased() : ""
        if u.hasPrefix("K") { return n << 10 }
        if u.hasPrefix("M") { return n << 20 }
        if u.hasPrefix("G") { return n << 30 }
        return n
    }
}
