import CryptoKit
import Foundation

/// Which Wine runs a program.
enum WineEngine: String, Codable, Sendable, CaseIterable {
    /// Cider's own Wine with DXMT (DirectX 10/11 on Metal).
    case standard
    /// The optional DirectX 12 engine: CrossOver-derived Wine with Apple's D3DMetal.
    case dx12
}

/// The optional DirectX 12 engine, downloaded on demand (see scripts/build-dx12-engine.sh).
///
/// Apple's D3DMetal only runs on Wine builds with CrossOver's changes, so DirectX 12 games use a
/// second Wine. It shares Cider's Windows (prefix): Steam, games and saves are the same for both.
enum DX12Engine {
    static let version = "1"
    static let downloadURL = URL(string: "https://github.com/alexlahoz/cider/releases/download/dx12-engine-\(version)/cider-dx12-engine-\(version).tar.xz")!
    static let sha256 = "f399c186e7bd776d03d6b702383f2fd61c3c6d67064ceb55817e1bf9651f68e9"
    static let downloadSize: Int64 = 192261568
    static let installedSize: Int64 = 973246464

    /// Its Wine targets macOS 26 and later.
    static var isSupported: Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)) }

    static func folder(_ paths: CiderPaths) -> URL { paths.data.appendingPathComponent("engines/dx12", isDirectory: true) }
    static func wineRoot(_ paths: CiderPaths) -> URL { folder(paths).appendingPathComponent("wine", isDirectory: true) }

    static func isInstalled(_ paths: CiderPaths) -> Bool {
        let f = folder(paths)
        return FileManager.default.isExecutableFile(atPath: f.appendingPathComponent("wine/bin/wine").path)
            && (try? String(contentsOf: f.appendingPathComponent("VERSION"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) == version
    }

    struct ChecksumMismatch: LocalizedError {
        var errorDescription: String? { String(localized: "The download was damaged. Try again.") }
    }

    /// Downloads, checks and unpacks the engine. `progress` goes 0…1 while downloading.
    static func install(_ paths: CiderPaths, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let url = env["CIDER_DX12_ENGINE_URL"].flatMap(URL.init(string:)) ?? downloadURL
        try fm.createDirectory(at: paths.downloads, withIntermediateDirectories: true)
        let archive = paths.downloads.appendingPathComponent("cider-dx12-engine-\(version).tar.xz")
        try? fm.removeItem(at: archive)
        if url.isFileURL {
            try fm.copyItem(at: url, to: archive)
            progress(1)
        } else {
            let resp = try await Downloader.download(url, to: archive, expectedSize: downloadSize, progress: progress)
            guard resp?.statusCode == 200 else { throw URLError(.badServerResponse) }
        }
        defer { try? fm.removeItem(at: archive) }
        try Task.checkCancellation()
        // A local test build (CIDER_DX12_ENGINE_URL=file://…) may have another checksum.
        if !url.isFileURL || env["CIDER_DX12_ENGINE_SHA256"] != nil {
            let expected = env["CIDER_DX12_ENGINE_SHA256"] ?? sha256
            guard try await Task.detached(priority: .userInitiated, operation: { try sha256Hex(of: archive) }).value == expected
            else { throw ChecksumMismatch() }
        }
        let staging = paths.data.appendingPathComponent("engines/.dx12-new", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try await run("/usr/bin/tar", ["-xJf", archive.path, "-C", staging.path])
        // Downloaded files are quarantined; the engine's own binaries must not be.
        try? await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staging.path])
        let target = folder(paths)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging.appendingPathComponent("dx12"), to: target)
        try? fm.removeItem(at: staging)
    }

    static func remove(_ paths: CiderPaths) {
        try? FileManager.default.removeItem(at: folder(paths))
    }

    static func sha256Hex(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hash = SHA256()
        while let block = try h.read(upToCount: 8 << 20), !block.isEmpty { hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ tool: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                if proc.terminationStatus == 0 { cont.resume() }
                else { cont.resume(throwing: CocoaError(.fileReadCorruptFile)) }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
