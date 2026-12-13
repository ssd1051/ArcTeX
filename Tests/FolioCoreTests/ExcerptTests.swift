import Foundation

func runExcerptTests() throws {
    let before = "First.\n\nSecond.\nThird.\n\nFourth."
    let new = before.replacingOccurrences(of:"Second.", with:"Changed 😄.")
    let block = Excerpt.change(from:before,to:new)
    try check(block?.first == 3 && block?.last == 4 && block?.line == 3, "UTF-16 段落行号")
    try check(block?.content == "Changed 😄.\nThird.", "只提取修改段落")
    try check(Excerpt.change(from:new,to:new) == nil,"不重复编译相同文字")
    try check(Excerpt.change(from:"",to:"% note") == nil,"不编译注释")
    try check(Excerpt.change(from:"",to:"\\input{danger}") == nil,"不读取外部文件")
    let eq = "\\begin{document}\nBefore\n\\begin{equation}\n x^2\n\\end{equation}\nAfter\n\\end{document}"
    let math = Excerpt.change(from:eq,to:eq.replacingOccurrences(of:"x^2",with:"x^3"))
    try check(math?.first == 3 && math?.last == 5,"只提取公式环境")
    let src = "\\documentclass{article}\n\\begin{document}\n\\section{Main}\nThis is a line.\n\\end{document}"
    try check(Excerpt.change(from:src,to:src.replacingOccurrences(of:"line.",with:"paragraph."))?.first == 4,"跳过导言区")
    try check(Excerpt.change(from:"A\n\nB\n\nC",to:"A\n\nC") == nil,"删掉整段时不临时渲染未改动的下一段")
    try check(Excerpt.change(from:"A\n\nB",to:"A\n\n\nB") == nil,"空行不渲染")
    try check(Excerpt.change(from:"A\n\nB",to:"A1\n\nB1") == nil,"跨段修改交给整篇")
    try check(Excerpt.change(from:"one",to:"") == nil,"删除所有内容")
    try check(Excerpt.change(from:"",to:"测试中文。")?.content == "测试中文。","中文")
}
