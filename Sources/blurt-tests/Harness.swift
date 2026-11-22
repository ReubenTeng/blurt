import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

struct TestCase {
    let name: String
    let run: () async throws -> Void
}

func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #fileID, line: UInt = #line) throws {
    if !condition() { throw TestFailure(description: "\(file):\(line) expectation failed. \(message())") }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: UInt = #line) throws {
    if a != b { throw TestFailure(description: "\(file):\(line) \(a) != \(b)") }
}

@main
struct Runner {
    static func main() async {
        let filter = CommandLine.arguments.dropFirst().first
        let cases = allTests().filter { filter == nil || $0.name.contains(filter!) }
        var failed = 0
        for t in cases {
            do { try await t.run(); print("✓ \(t.name)") }
            catch { failed += 1; print("✗ \(t.name): \(error)") }
        }
        print("\(cases.count - failed)/\(cases.count) passed")
        exit(failed == 0 ? 0 : 1)
    }
}
