import AppKit
import Darwin
import os
import Foundation
import PDFKit

struct SlideWindow: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let page: Int
    let count: Int
    let isShow: Bool
    fileprivate let fields: [String]
    var slideID: Int { Int(fields[6]) ?? 0 }
    var deckPath: String { fields[3] }

    // [view, ordinal, title, full name, slide index, slide count, slide ID, window ID]
    fileprivate init(fields: [String]) throws {
        guard fields.count == 8, ["show", "edit"].contains(fields[0]),
              let ordinal = Int(fields[1]), ordinal > 0, !fields[2].isEmpty,
              let page = Int(fields[4]), let count = Int(fields[5]), page > 0, page <= count,
              let slideID = Int(fields[6]), slideID > 0,
              fields.allSatisfy({ !$0.utf8.contains(0) }) else {
            throw SlideFailure.invalidResponse
        }
        self.fields = fields
        title = fields[2]
        isShow = fields[0] == "show"
        self.page = page
        self.count = count
        id = "\(fields[0])/\(ordinal)/\(fields[7])/\(fields[3])"
    }
}

enum SlideFailure: LocalizedError, Equatable {
    case permission, timeout, stale, invalidResponse, missingPDF, invalidPage, countMismatch, noSlide
    case automation(Int32?)

    var errorDescription: String? {
        switch self {
        case .permission:
            return L(
                "In System Settings → Privacy & Security → Automation, allow ArcTeX to control Microsoft PowerPoint.",
                "请在「系统设置 → 隐私与安全性 → 自动化」允许 ArcTeX 控制 Microsoft PowerPoint。"
            )
        case .timeout:
            return L(
                "PowerPoint timed out. Check for open dialogs and try again.",
                "PowerPoint 响应超时。请检查是否有待确认的对话框，然后重试。"
            )
        case .stale:
            return L(
                "The presentation, window, or current slide changed. Refresh and select the slide again.",
                "演示文稿、窗口或当前页已改变，请刷新后重新选择。"
            )
        case .invalidResponse:
            return L(
                "Could not read the window details from PowerPoint. Refresh and try again.",
                "无法识别 PowerPoint 返回的窗口信息，请刷新后重试。"
            )
        case .missingPDF:
            return L(
                "PowerPoint could not export the PDF. Check that the presentation allows export and PowerPoint can write temporary files.",
                "PowerPoint 未能导出 PDF。请确认文稿允许导出，并允许 PowerPoint 写入临时文件。"
            )
        case .invalidPage: return L("This page is missing, or the PDF is damaged or encrypted.", "该页不存在，或 PDF 已损坏或加密。")
        case .countMismatch:
            return L(
                "The exported PDF page count differs from the slide count. Check for hidden slides or import a PDF manually.",
                "导出的 PDF 页数与幻灯片总数不同。请检查隐藏页，或手动导入 PDF。"
            )
        case .noSlide:
            return L(
                "Could not read the current slide. Switch to Normal view or Slide Show view in PowerPoint.",
                "无法读取当前幻灯片。请在 PowerPoint 中切换至普通视图或放映视图。"
            )
        case .automation(let code):
            let hint = L(
                "Could not control PowerPoint. Check the presentation and try again.",
                "无法操作 PowerPoint。请检查演示文稿后重试。"
            )
            guard let code else { return hint }
            return hint + L(" (Error \(code))", "（错误 \(code)）")
        }
    }
}

enum Slides {
    private static let queue = DispatchQueue(label: "ArcTeX.PowerPoint", qos: .userInitiated)
    private static let bundleID = "com.microsoft.Powerpoint"

    static func list() async throws -> [SlideWindow] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return [] }
        return try await scheduled { try parse(try invoke(script, arguments: ["list"])) }
    }

    static func export(_ window: SlideWindow) async throws -> Data {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            throw SlideFailure.stale
        }
        return try await scheduled {
            let base = stagingBase
            return try performExport(window, base: base) { try invoke(script, arguments: $0) }
        }
    }

    // Office's group container may report writable but reject folder creation
    // under macOS app data protection. Use only our own secure scratch area.
    static var stagingBase: URL {
        Portable.temp.appendingPathComponent("ArcTeX-PDF", isDirectory: true)
    }

    static func extract(_ data: Data, page: Int) throws -> Data {
        guard !data.isEmpty, let pdf = PDFDocument(data: data) else { throw SlideFailure.invalidPage }
        return try singlePage(pdf, page: page)
    }

    static func singlePage(_ pdf: PDFDocument, page: Int) throws -> Data {
        guard !pdf.isLocked, page > 0, page <= pdf.pageCount,
              let bytes = pdf.page(at: page - 1)?.dataRepresentation,
              PDFDocument(data: bytes)?.pageCount == 1 else { throw SlideFailure.invalidPage }
        return bytes
    }

    static func parse(_ data: Data) throws -> [SlideWindow] {
        guard let rows = try? JSONDecoder().decode([[String]].self, from: data) else {
            throw SlideFailure.invalidResponse
        }
        return try rows.map(SlideWindow.init(fields:))
    }

    static func performExport(
        _ window: SlideWindow, base: URL, run: ([String]) throws -> Data
    ) throws -> Data {
        try withExportFile(base: base) { file in
            let status = try run(["export"] + window.fields + [file.path])
            guard String(decoding: status, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
            else { throw SlideFailure.stale }
            return try singlePage(try exportedPDF(file, count: window.count), page: window.page)
        }
    }

    static func withExportFile<Result>(base: URL, operation: (URL) throws -> Result) throws -> Result {
        let fm = FileManager.default
        try Portable.requireLocal(base)
        if !fm.fileExists(atPath: base.path) {
            try fm.createDirectory(at: base, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        let info = try fm.attributesOfItem(atPath: base.path)
        guard info[.type] as? FileAttributeType == .typeDirectory,
              (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw SlideFailure.missingPDF
        }
        // Office grants access at folder level. Reuse this private folder and
        // remove only the file belonging to this specific export.
        let output = base.appendingPathComponent("Folio-" + UUID().uuidString + ".pdf")
        defer {
            if fm.fileExists(atPath: output.path) {
                do { try fm.removeItem(at: output) }
                catch {
                    NSLog("ArcTeX could not remove the temporary PDF (error %ld).", (error as NSError).code)
                }
            }
        }
        return try operation(output)
    }

    static func exportedPDF(_ file: URL, count: Int) throws -> PDFDocument {
        let fm = FileManager.default
        // The save Apple event can finish just before the output file becomes available.
        for attempt in 0..<20 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.1) }
            guard fm.fileExists(atPath: file.path), let pdf = PDFDocument(url: file) else { continue }
            guard pdf.pageCount == count else { throw SlideFailure.countMismatch }
            return pdf
        }
        throw SlideFailure.missingPDF
    }

    static func scheduled<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try Task.checkCancellation()
        // A GCD block does not inherit the caller's Swift Task cancellation state.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let value: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        return try operation()
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return value
    }

    // NSAppleScript is main-thread-only. Run the static script on osascript's own main
    // thread, using an argument vector so document names never become source code.
    static func invoke(_ source: String, arguments: [String], timeout: Duration = .seconds(95)) throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try Portable.requireLocal(Portable.temp)
        let task = Process()
        task.currentDirectoryURL = Portable.temp
        task.environment = ExternalProcessHome.environment().merging([
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"
        ]) { _, safe in safe }
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", source, "--"] + arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        task.standardInput = FileHandle.nullDevice
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else {
            throw SlideFailure.invalidResponse
        }
        let exit = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exit.signal() }
        try task.run()
        defer {
            if task.isRunning { stopHelper(task, exit: exit) }
            try? pipe.fileHandleForReading.close()
        }
        let output = try readOutput(task, fd: fd, deadline: deadline)
        guard task.terminationStatus == 0 else {
            throw scriptError(String(decoding: output, as: UTF8.self))
        }
        return output
    }

    private static func readOutput(_ task: Process, fd: Int32, deadline: ContinuousClock.Instant) throws -> Data {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while ContinuousClock.now < deadline {
            let running = task.isRunning
            let size = Darwin.read(fd, &buffer, buffer.count)
            if size > 0 {
                bytes.append(contentsOf: buffer.prefix(size))
                continue
            }
            if size < 0, errno == EINTR { continue }
            if size < 0, errno != EAGAIN { throw SlideFailure.invalidResponse }
            if !running { return bytes }
            Thread.sleep(forTimeInterval: 0.015)
        }
        throw SlideFailure.timeout
    }

    private static func stopHelper(_ task: Process, exit: DispatchSemaphore) {
        // Only signal our osascript child. Never signal PowerPoint or the process group.
        let pid = task.processIdentifier
        guard pid > 0, task.isRunning else { return }
        Darwin.kill(pid, SIGTERM)
        if exit.wait(timeout: .now() + 0.25) == .timedOut, task.isRunning {
            Darwin.kill(pid, SIGKILL)
            _ = exit.wait(timeout: .now() + 0.25)
        }
    }

    static func scriptError(_ diagnostic: String) -> SlideFailure {
        // AppleScript can include document names and paths in the diagnostic.
        // Only retain the trailing numeric code, never the accompanying text.
        let text = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.last == ")", let start = text.lastIndex(of: "("),
              let code = Int32(text[start...].dropFirst().dropLast()) else { return .automation(nil) }
        switch code {
        case -1743, -1744: return .permission
        case -1712: return .timeout
        case -1728, -600: return .stale
        case -2701: return .noSlide
        default: return .automation(code)
        }
    }
}
