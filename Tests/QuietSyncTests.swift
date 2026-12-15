import Foundation
import AppKit

@MainActor
func runQuietSyncTests() async throws {
    let root = Portable.temp.appendingPathComponent("quiet-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = try Workspace.create(at: root)
    let deck = root.appendingPathComponent("test.pptx")
    try Data([1]).write(to: deck)
    let image = try Data(contentsOf: URL(fileURLWithPath: "Resources/Example/figures/prism.pdf"))
    let path = try Workspace.writeFigure(image, in: root)
    try Data("\\includegraphics{\(path)}".utf8).write(to: source)
    let input = [["edit","1","test.pptx",deck.path,"1","1","256","1"]]
    let slide = try SlideLink(window: Slides.parse(JSONEncoder().encode(input))[0])
    let studio = Studio(remember: false)
    try studio.openMain(source, live: false, editOnly: false)
    defer { studio.stop() }
    let monitor = studio.monitor
    monitor.setUpdatePolicy(.live)
    try monitor.add(path: path, slide: slide, bytes: image, replacing: nil)
    var edited = false
    var activity = 0.0
    var checks = 0
    let calls = ExportCount()
    monitor.probe = { _ in checks += 1; return edited }
    monitor.fetch = { _ in await calls.record(); return [slide:image] }
    monitor.activity = { activity }
    await monitor.checkChanges()
    let initial = await calls.count
    let reads = checks
    for _ in 0..<5 { await monitor.checkChanges() }
    try check(await calls.count == initial && checks == reads, "Idle polls must not invoke PowerPoint or export")
    activity = 1
    await monitor.checkChanges()
    try check(await calls.count == initial, "Click on a clean document must not export")
    edited = true
    activity = 2
    await monitor.checkChanges()
    try check(await calls.count == initial + 1, "Unsaved change must export")
    await monitor.checkChanges()
    try check(await calls.count == initial + 1, "Persistent dirty flag must not cause repeated export")
    activity = 3
    await monitor.checkChanges()
    try check(await calls.count == initial + 2, "Second unsaved edit must export")
    edited = false
    try Data([1,2,3]).write(to: deck)
    await monitor.checkChanges()
    try check(await calls.count == initial + 3, "A saved edit must export even without interaction")
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    try check(await calls.count == initial + 4, "Explicit refresh bypasses idle detection")
    var saves = 0
    monitor.saveDeck = { _ in saves += 1; edited = false }
    activity = 4
    edited = true
    await monitor.checkChanges()
    monitor.setSavePresentations(true)
    await monitor.checkChanges()
    try check(saves == 1, "Re-enabling autosave flushes existing unsaved edits")
    var inFlight = true
    monitor.fetch = { _ in
        if inFlight { activity += 1; inFlight = false }
        await calls.record()
        return [slide:image]
    }
    activity += 1
    edited = true
    let beforeConcurrent = await calls.count
    await monitor.checkChanges()
    await monitor.checkChanges()
    try check(await calls.count == beforeConcurrent + 2, "A second edit during export must be captured")
    // A clean reopen is silent. Exercise a real edit racing a dirty reopen.
    edited = true
    let beforeOpen = await calls.count
    inFlight = true
    try monitor.resumeEditing(monitor.links[0])
    try await waitUntil { !monitor.syncing }
    await monitor.checkChanges()
    try check(await calls.count == beforeOpen + 2, "首次打开后导出过程中的修改不能遗漏")
    let beforeSave = await calls.count
    var saveDuringRead = true
    monitor.setSavePresentations(false)
    edited = false
    try Data([6,7]).write(to:deck)
    monitor.fetch = { _ in
        if saveDuringRead {
            try Data([6,7,8,9]).write(to:deck)
            saveDuringRead = false
        }
        await calls.record()
        return [slide:image]
    }
    await monitor.checkChanges()
    await monitor.checkChanges()
    try check(await calls.count == beforeSave + 2, "导出过程中手动保存后应再核对一次")
    monitor.setSavePresentations(true)
    monitor.fetch = { _ in await calls.record(); throw SlideFailure.permission }
    edited = true
    activity += 1
    let beforeDenied = await calls.count
    await monitor.checkChanges()
    await monitor.checkChanges()
    try check(await calls.count == beforeDenied + 1, "Do not repeat an access dialog on idle ticks")
    monitor.probe = { _ in throw LiveSlideFailure.closed }
    await monitor.checkChanges(inspecting: deck.path)
    try check(monitor.problems[path] == LiveSlideFailure.closed.localizedDescription, "Closed presentation warning")
    InterfaceLanguage.activate(.chinese)
    defer { InterfaceLanguage.activate(.english) }
    try check(monitor.problems[path] == LiveSlideFailure.closed.localizedDescription,
              "An existing PowerPoint warning follows the selected language")
    monitor.probe = { _ in false }
    monitor.fetch = { _ in [slide:image] }
    await monitor.checkChanges(inspecting: deck.path)
    try check(monitor.problems[path] == nil, "Reopening clears the warning after a language switch")
    try check(try LiveSlides.decodeProbe(Data("dirty\n".utf8)), "Recognize unsaved changes")
    try check(try !LiveSlides.decodeProbe(Data("clean\n".utf8)), "Recognize unmodified file")
    try expectFailure { _ = try LiveSlides.decodeProbe(Data("closed".utf8)) }
}

private actor ExportCount {
    private(set) var count = 0
    func record() { count += 1 }
}
