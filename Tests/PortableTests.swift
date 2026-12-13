import Foundation

func runPortableTests() throws {
    let fm = FileManager.default
    let work = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    let sandbox = work.appendingPathComponent("Build/PortableTests/Home", isDirectory: true)
    try check(Portable.home.path == sandbox.path, "Tests must use the isolated home")
    try check(Portable.support.path == sandbox.appendingPathComponent("Library/Application Support/ArcTeX").path,
              "Use the current user's Application Support, independent of the application location")
    try check([Portable.preferences, Portable.temp, Portable.trash].allSatisfy {
        $0.pathComponents.starts(with: Portable.support.pathComponents)
    }, "Preferences, temporary files and recovery data belong to the app")
    try Portable.requireLocal(Portable.home)
    try Portable.requireLocal(Portable.temp.appendingPathComponent("not-yet-created/file.tex"))
    // Check an internal volume without writing outside the test sandbox.
    try Portable.requireLocal(URL(fileURLWithPath: "/private/tmp", isDirectory: true))
    for url in [URL(fileURLWithPath: "/"), URL(string: "file://remote.invalid/dir/unsafe.tex")!,
                URL(fileURLWithPath: "/tmp"), URL(string: "https://example.com/")!,
                Portable.temp.appendingPathComponent("../escape.tex")] {
        try expectFailure { try Portable.requireLocal(url) }
    }
    let path = Portable.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: path, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: path) }
    let bad = path.appendingPathComponent("Redirect")
    try fm.createSymbolicLink(at: bad, withDestinationURL: Portable.temp)
    try expectFailure { try Portable.requireLocal(bad) }
    try expectFailure { try Portable.requireLocal(bad.appendingPathComponent("no-write")) }
    let file = path.appendingPathComponent("preferences.plist")
    let prefs = AppPreferences(file: file)
    prefs.set(true, forKey: "feature")
    prefs.set("value", forKey: "word")
    let restored = AppPreferences(file: file)
    try check(restored.bool(forKey: "feature") && restored.string(forKey: "word") == "value",
              "Preference values persist")
    try check(!prefs.bool(forKey: "absent"), "Unknown settings fall back to defaults")
    try expectFailure { try Portable.requireLocal(file.appendingPathComponent("not-a-directory")) }
    try checkRecoveryFiles(in: path)
    try check(StudioDelay.delay(localVisible: false) <= 240, "Avoid waiting on unavailable partial previews")
}

private func checkRecoveryFiles(in path: URL) throws {
    let fm = FileManager.default
    let original = path.appendingPathComponent("notes.tex")
    let bytes = Data("Do not lose this revision.".utf8)
    try bytes.write(to: original, options: .withoutOverwriting)
    let recoveryRoot = try Portable.trashDirectory(for: path)
    try check(recoveryRoot.path == Portable.trash.path, "Use the application trash on the home volume")
    let removed = try Portable.recoverableTrash(original)
    try check(try Data(contentsOf: removed) == bytes && !fm.fileExists(atPath: original.path),
              "Move the original into a recoverable folder")
    try expectFailure { try Portable.restoreTrashed(removed, to: path.appendingPathComponent("other.tex")) }
    try bytes.write(to: original, options: .withoutOverwriting)
    try expectFailure { try Portable.restoreTrashed(removed, to: original) }
    try check(try Data(contentsOf: removed) == bytes, "A restore collision must retain the recovery copy")
    try fm.removeItem(at: original)
    try Portable.restoreTrashed(removed, to: original)
    try check(try Data(contentsOf: original) == bytes && !fm.fileExists(atPath: removed.path),
              "Restore the original file without overwriting any unrelated file")
    let external = path.appendingPathComponent("Removable", isDirectory: true)
    try fm.createDirectory(at: external, withIntermediateDirectories: false)
    let otherTrash = try Portable.volumeTrash(at: external)
    try check(otherTrash.deletingLastPathComponent().path == external.path &&
              otherTrash.lastPathComponent.hasPrefix(".ArcTeX-Trash-"), "Use a hidden recovery folder on other disks")
    try fm.removeItem(at: otherTrash)
    try fm.createSymbolicLink(at: otherTrash, withDestinationURL: path)
    try expectFailure { _ = try Portable.volumeTrash(at: external) }
}
