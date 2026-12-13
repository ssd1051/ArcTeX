import Foundation

/// Full builds, single-paragraph previews and PNG wrapping share one TeX bundle.
struct TeXStorage: Sendable {
    static var current: Self { Self(home: Portable.home, temporaryDirectory: Portable.temp) }

    private let home: URL
    let temporaryDirectory: URL

    private var caches: URL { home.appendingPathComponent("Library/Caches", isDirectory: true) }
    var arcCache: URL { caches.appendingPathComponent("ArcTeX", isDirectory: true) }
    var cacheDirectory: URL { caches.appendingPathComponent("TectonicProject.Tectonic", isDirectory: true) }

    func configure(_ process: Process) {
        let inherited = process.environment ?? ProcessInfo.processInfo.environment
        // A compiler should never inherit API keys or Git credentials from the editor.
        let allowed: Set<String> = [
            "PATH", "LANG", "LC_ALL", "LC_CTYPE", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"
        ]
        process.environment = inherited.filter { allowed.contains($0.key) }.merging([
            "HOME": home.path,
            "CFFIXED_USER_HOME": home.path,
            "TMPDIR": temporaryDirectory.path + "/",
            "XDG_CACHE_HOME": caches.path,
            "TECTONIC_CACHE_DIR": cacheDirectory.path
        ]) { _, portable in portable }
    }
}
