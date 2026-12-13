import Foundation
import CoreGraphics

private let layoutFile = URL(fileURLWithPath: "/tmp/inline-layout.tex")

func runInlineLayoutTests() throws {
    let file = layoutFile
    func box(_ line: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ height: CGFloat = 8,
             page: Int = 0) -> SyncSpot {
        SyncSpot(file: file, line: line, page: page, rect: CGRect(x: x, y: y, width: w, height: height))
    }
    let prose = Excerpt(content: "Changed.", first: 7, last: 8, line: 7)
    func layout(_ spots: [SyncSpot], _ block: Excerpt = prose, acm: Bool = false) -> InlineLayout? {
        InlineLayout.locate(index: SyncIndex(spots: spots), file: file, block: block, pageWidths: [600, 600], acm: acm)
    }

    let left = [box(6, 42, 89, 243), box(7, 52, 100, 212), box(7, 264, 100, 21),
                box(7, 42, 111, 88), box(8, 130, 111, 155), box(8, 42, 122, 94), box(9, 42, 133, 212)]
    let right = [box(12, 315, 100, 243), box(13, 315, 111, 243), box(14, 315, 122, 180)]
    guard let result = layout(left + right, acm: true) else { throw CheckFailure(message: "双栏左侧未定位") }
    try check(result.page == 0 && result.indent, "从首行与续行推断缩进")
    try check(abs(result.rect.minX - 42) < 1 && abs(result.rect.width - 243) < 1, "恢复整栏宽，合并碎片")
    try check(result.rect.minY >= 97 && result.rect.maxY <= 133, "不遮挡上下段落")
    try check(result.inkRect.minY == 100 && result.inkRect.maxY == 130, "完整覆盖三行旧文字")
    try check(abs(result.lineHeight - 11) < 0.1 && abs(result.fontSize - 9) < 0.25, "正文大小与行距")
    let other = Excerpt(content: "Right.", first: 14, last: 14, line: 14)
    let otherRect = layout(left + right, other, acm: true)?.rect ?? .zero
    try check(abs(otherRect.minX - 315) < 1 && abs(otherRect.width - 243) < 1, "右栏短行参考同栏行宽")
    try check(layout([]) == nil && layout(right) == nil, "缺少匹配点时不猜测")
    try check(layout(left + [box(7, 315, 112, 150)]) == nil, "分跨两栏不覆盖")
    try check(layout(left + [box(8, 42, 180, 180, page: 1)]) == nil, "跨页段落不覆盖")
    try check(layout(left + [box(5, 60, 104, 100)]) == nil, "重叠的其他行不能被遮挡")
    try check(layout(left + [box(8, 42, 285, 130)]) == nil, "不覆盖中间的大空档或插图")
    try check(layout([box(7, 45, 60, 0)]) == nil, "拒绝退化坐标")
    try check(layout([box(7, 45, 60, 120, page: 4)]) == nil, "拒绝无效页码")

    let single = [box(5, 129, 99, 342), box(7, 129, 111, 342), box(8, 129, 123, 218), box(10,129,135, 330)]
    let singleRect = layout(single)
    try check(singleRect?.indent == false && singleRect?.rect.width == 342, "单栏与不缩进")
    let display = Excerpt(content: "\\[x+y\\]", first: 7, last: 9, line: 8)
    let formula = [box(6, 42, 90, 243), box(8, 141, 112, 45, 13), box(10, 42, 140, 243)] + right
    let mathRect = layout(formula, display, acm: true)?.rect ?? .zero
    try check(mathRect.minX >= 41 && mathRect.maxX <= 286 && mathRect.width > 240, "公式按原栏居中")
    try check(mathRect.minY >= 98 && mathRect.maxY <= 140, "公式不越过相邻行")
    let onlyLeft = [box(6,72,127.74,228.64,9.08), box(6,72,139.59,228.64,9.19),
                    box(8,162.11,161.4,48.42,8.86), box(8,287.91,160.84,12.73,9.96),
                    box(8,162.11,160.84,138.53,9.96)]
    let oneColumnVisible = InlineLayout.locate(index: SyncIndex(spots: onlyLeft), file:file,
                                              block:display, pageWidths:[612], acm:false)
    try check(abs((oneColumnVisible?.rect.minX ?? 0) - 72) < 0.1, "只有左栏时仍须让公式居中")
    let marks = [box(8, 26, 170, 5.5, 3.71), box(8, 580, 190, 5.5, 3.71),
                 box(8, 52, 53.80, 508.39, 10.96), box(8, 52, 709.74, 508.39, 7.97)]
    try check(layout(left + right + marks, acm: true) == result, "忽略审稿模式行号、页眉和页脚")
    let gap = [box(6, 42, 99, 243), box(7, 42, 110, 243), box(8, 42, 121, 70), box(10, 42, 130, 222)]
    try check((layout(gap)?.rect.maxY ?? 999) <= 130, "下方紧邻时截断安全边距")
    let short = [box(6, 132, 90, 91), box(7, 132, 102, 103), box(10, 132, 114, 84)]
    try check(layout(short)?.rect.width == 336, "短段落保持对称单栏宽度")
    try check(layout(left, Excerpt(content: "", first: 7, last: 8, line: 7)) == nil, "空段落不覆盖")
    try check(layout(left, Excerpt(content: "A", first: 8, last: 7, line: 8)) == nil, "拒绝无效行号")
    try check(layout(left, Excerpt(content: #"\noindent Test"#, first: 7, last: 8, line: 7))?.indent == false,
              "尊重显式取消段首缩进")
    let unrelated = SyncSpot(file: URL(fileURLWithPath: "/tmp/another.tex"), line: 7, page: 0,
                             rect: CGRect(x: 132, y: 97, width: 180, height: 6))
    try check(layout(short + [unrelated]) == nil, "其他文件的重叠正文也受保护")
}

#if INLINE_LAYOUT_CHECK
@main struct LayoutRunner {
    static func main() throws {
        try runInlineLayoutTests()
        print("Inline layout passed")
    }
}
#endif
