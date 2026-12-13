import Foundation
import AppKit

@MainActor
func runLinkedSaveTests() async throws {
    let host = #"""
    on hostCount()
        return 2
    end hostCount
    on deckAt(n)
        return n as integer
    end deckAt
    on identityOf(d)
        if d is 2 then return "/tmp/selected.pptx"
        return "/tmp/private.pptx"
    end identityOf
    on identifiersOf(d)
        return {256, 293}
    end identifiersOf
    on saveOriginal(d)
        if d is not 2 then error "unrelated presentation"
        return "saved"
    end saveOriginal
    on copyPDF(d, outputPath)
        error "should not export while saving"
    end copyPDF
    """#
    let script = LiveSlides.controller + "\n" + host
    for (path, id, result) in [("selected", "293", "saved"), ("renamed", "293", "closed"), ("selected", "343", "missing")] {
        let data = try Slides.invoke(script, arguments: ["/tmp/\(path).pptx", "save-linked", id])
        try check(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == result,
                  "只保存有活动链接的目标文稿")
    }
    try await LiveSlides.saveLinked([])
    for status in ["saved","clean"] {
        try LiveSlides.checkSave(Data((status + "\n").utf8))
    }
    for status in ["read-only", "failure", "missing", "stale", "closed", "ambiguous", "other"] {
        try expectFailure { try LiveSlides.checkSave(Data(status.utf8)) }
    }
}
