import Foundation

func runTeXStorageTests() throws {
    let current = TeXStorage.current
    let caches = Portable.home.appendingPathComponent("Library/Caches", isDirectory: true)
    try check(current.temporaryDirectory.path == Portable.temp.path, "编译临时目录与测试隔离")
    try check(current.arcCache.path == caches.appendingPathComponent("ArcTeX").path, "图片和引用缓存与测试隔离")
    try check(current.cacheDirectory.path == caches.appendingPathComponent("TectonicProject.Tectonic").path,
              "格式和宏包缓存使用独立目录")

    let child = Process()
    child.environment = ["PATH": "/toolchain", "OPENAI_API_KEY": UUID().uuidString, "HOME": "/invalid", "CFFIXED_USER_HOME": "/invalid",
                         "TMPDIR": "/invalid", "XDG_CACHE_HOME": "/invalid", "TECTONIC_CACHE_DIR": "/invalid"]
    current.configure(child)
    let environment = child.environment ?? [:]
    try check(environment["OPENAI_API_KEY"] == nil, "Keep service credentials out of the TeX environment")
    try check(environment["PATH"] == "/toolchain", "保留子进程指定的工具路径")
    try check(environment["HOME"] == Portable.home.path && environment["CFFIXED_USER_HOME"] == Portable.home.path,
              "子进程不继承系统用户目录")
    try check(environment["TECTONIC_CACHE_DIR"] == current.cacheDirectory.path &&
              environment["XDG_CACHE_HOME"] == caches.path, "覆盖继承的默认缓存目录")
    try check(environment["TMPDIR"] == Portable.temp.path + "/", "子进程临时文件使用独立目录")
    let inherited = Process()
    current.configure(inherited)
    try check(inherited.environment?["PATH"] == ProcessInfo.processInfo.environment["PATH"], "默认工具路径仍可用")
    try check(inherited.environment?["TECTONIC_CACHE_DIR"] == current.cacheDirectory.path, "默认进程也使用独立缓存")
}
