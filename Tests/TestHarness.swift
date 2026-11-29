import Foundation

@MainActor
final class TestRunner {
    static let shared = TestRunner()

    private var totalTests = 0
    private var passedTests = 0
    private var failures: [(testName: String, message: String)] = []
    private var currentTestName = ""

    func suite(_ name: String, _ body: () throws -> Void) {
        print("\n[Suite] \(name)")
        do {
            try body()
        } catch {
            recordFailure("Unexpected uncaught error in suite '\(name)': \(error)")
        }
    }

    func suiteAsync(_ name: String, _ body: () async throws -> Void) async {
        print("\n[Suite] \(name)")
        do {
            try await body()
        } catch {
            recordFailure("Unexpected uncaught error in async suite '\(name)': \(error)")
        }
    }

    func test(_ name: String, _ body: () throws -> Void) {
        totalTests += 1
        currentTestName = name
        let beforeCount = failures.count
        do {
            try body()
        } catch {
            recordFailure("Threw unexpected error: \(error)")
        }
        if failures.count == beforeCount {
            passedTests += 1
            print("  PASS  \(name)")
        } else {
            print("  FAIL  \(name)")
        }
    }

    func testAsync(_ name: String, _ body: () async throws -> Void) async {
        totalTests += 1
        currentTestName = name
        let beforeCount = failures.count
        do {
            try await body()
        } catch {
            recordFailure("Threw unexpected error: \(error)")
        }
        if failures.count == beforeCount {
            passedTests += 1
            print("  PASS  \(name)")
        } else {
            print("  FAIL  \(name)")
        }
    }

    func recordFailure(_ message: String, file: String = #file, line: Int = #line) {
        let shortFile = URL(fileURLWithPath: file).lastPathComponent
        let formatted = "\(shortFile):\(line): \(message)"
        failures.append((currentTestName, formatted))
        fputs("    ✗ \(formatted)\n", stderr)
    }

    func finishAndExit() -> Never {
        print("\n==========================================")
        print("Test summary: \(passedTests)/\(totalTests) passed, \(failures.count) failure(s)")
        print("==========================================")
        if failures.isEmpty {
            exit(0)
        } else {
            for f in failures {
                fputs("FAILURE [\(f.testName)]: \(f.message)\n", stderr)
            }
            exit(1)
        }
    }
}

@MainActor
func assertTrue(_ condition: Bool, _ message: String = "Expected true", file: String = #file, line: Int = #line) {
    if !condition {
        TestRunner.shared.recordFailure(message, file: file, line: line)
    }
}

@MainActor
func assertFalse(_ condition: Bool, _ message: String = "Expected false", file: String = #file, line: Int = #line) {
    if condition {
        TestRunner.shared.recordFailure(message, file: file, line: line)
    }
}

@MainActor
func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #file, line: Int = #line) {
    if actual != expected {
        let prefix = message.isEmpty ? "" : "\(message) — "
        TestRunner.shared.recordFailure("\(prefix)expected \(expected), got \(actual)", file: file, line: line)
    }
}

@MainActor
func assertApproxEqual(_ actual: CGFloat, _ expected: CGFloat, accuracy: CGFloat = 0.01, _ message: String = "", file: String = #file, line: Int = #line) {
    if abs(actual - expected) > accuracy {
        let prefix = message.isEmpty ? "" : "\(message) — "
        TestRunner.shared.recordFailure("\(prefix)expected \(expected) (±\(accuracy)), got \(actual)", file: file, line: line)
    }
}

@MainActor
func assertThrows<E: Error>(_ errorType: E.Type, _ message: String = "Expected error to be thrown", file: String = #file, line: Int = #line, _ block: () throws -> Void) {
    do {
        try block()
        TestRunner.shared.recordFailure(message, file: file, line: line)
    } catch is E {
        return
    } catch {
        TestRunner.shared.recordFailure("\(message) — threw wrong error type: \(error)", file: file, line: line)
    }
}
