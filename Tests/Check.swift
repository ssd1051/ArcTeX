import Foundation
struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
func check(_ condition: Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
    guard condition else { throw CheckFailure(message: "\(file):\(line)  \(message)") }
}
