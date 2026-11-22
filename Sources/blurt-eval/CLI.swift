import Foundation

struct EvalError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func encode<T: Encodable>(_ item: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(item)
}

@main
struct CLI {
    static let usage = """
    blurt-eval fetch [--dataset <dir>]
    blurt-eval asr --engine <id> [--subset libri-clean|libri-other|dictation] [--limit N] [--dataset <dir>]
    blurt-eval cleanup --cleaner <id> --golden <path>
    blurt-eval e2e --engine <id> --cleaner <id> [--subset dictation] [--limit N] [--dataset <dir>]
    blurt-eval summary --summarizer <id> [--fixture <id>]
    blurt-eval compare
    blurt-eval selftest
    """

    static func main() async {
        do {
            try await execute(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("blurt-eval: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func execute(_ args: [String]) async throws {
        guard let command = args.first, command != "--help", command != "help" else {
            print(usage)
            return
        }
        let allowed: Set<String>
        switch command {
        case "fetch": allowed = ["--dataset"]
        case "asr": allowed = ["--engine", "--subset", "--limit", "--dataset"]
        case "summary": allowed = ["--summarizer", "--fixture"]
        case "cleanup": allowed = ["--cleaner", "--golden"]
        case "e2e": allowed = ["--engine", "--cleaner", "--subset", "--limit", "--dataset"]
        case "compare", "selftest": allowed = []
        default: throw EvalError("Unknown command '\(command)'\n\(usage)")
        }
        var options: [String: String] = [:]
        for index in stride(from: 1, to: args.count, by: 2) {
            let flag = args[index]
            guard allowed.contains(flag), options[flag] == nil, index + 1 < args.count,
                  !args[index + 1].hasPrefix("--") else {
                throw EvalError("Invalid option '\(flag)'\n\(usage)")
            }
            options[flag] = args[index + 1]
        }
        func require(_ flag: String) throws -> String {
            guard let value = options[flag] else { throw EvalError("Required option \(flag)") }
            return value
        }

        let root = URL(fileURLWithPath: options["--dataset"] ?? "eval-data", isDirectory: true)
        let results = URL(fileURLWithPath: "eval-results", isDirectory: true)
        var report = Report(command: command)
        let body: String
        switch command {
        case "summary":
            try await evaluateSummaries(id: require("--summarizer"), fixtureID: options["--fixture"])
            return
        case "selftest":
            try selftest()
            return
        case "fetch":
            let entries = try fetch(root)
            let counts = Dictionary(grouping: entries, by: \.source).mapValues(\.count)
            report.dataset = root.path
            report.corpusCounts = counts
            body = table(["Subset", "Count"], counts.sorted { $0.key < $1.key }.map { [$0.key, String($0.value)] })
        case "asr", "e2e":
            let engine = try EngineRegistry.makeTranscriber(id: require("--engine"))
            let cleaner = command == "e2e" ? try EngineRegistry.makeCleaner(id: require("--cleaner")) : nil
            let subset = options["--subset"] ?? (command == "e2e" ? "dictation" : nil)
            if let subset, !subsets.contains(subset) { throw EvalError("Unknown subset '\(subset)'") }
            let limit = try options["--limit"].map { value in
                guard let count = Int(value), count > 0 else { throw EvalError("--limit must be a positive integer") }
                return count
            }
            let manifest = root.appendingPathComponent("manifest.json")
            let entries = try JSONDecoder().decode([Utterance].self, from: Data(contentsOf: manifest))
            let filtered = entries.filter { subset == nil || $0.source == subset }
            let items = Array(filtered.prefix(limit ?? filtered.count))
            guard !items.isEmpty else { throw EvalError("No audio entries in the selected subset") }
            report.engine = engine.descriptor.id
            report.cleaner = cleaner?.descriptor.id
            report.dataset = manifest.path
            report.samples = try await evaluateAudio(items, root: root, engine: engine, cleaner: cleaner)
            report.summarize()
            body = metricsTable(report.summaries, command: command)
        case "cleanup":
            let cleaner = try EngineRegistry.makeCleaner(id: require("--cleaner"))
            let golden = URL(fileURLWithPath: try require("--golden"))
            let items = try JSONDecoder().decode([Golden].self, from: Data(contentsOf: golden))
            guard !items.isEmpty else { throw EvalError("Golden set is empty") }
            report.cleaner = cleaner.descriptor.id
            report.dataset = golden.path
            report.samples = try await evaluateCleanup(items, cleaner: cleaner)
            report.summarize()
            body = metricsTable(report.summaries, command: command)
        case "compare":
            (report, body) = try compare(results)
        default:
            throw EvalError(usage)
        }

        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let date = Date()
        let stamp = date.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
            .replacingOccurrences(of: ":", with: "")
        let path = results.appendingPathComponent("\(stamp)-\(command)")
        let models = [report.engine, report.cleaner].compactMap { $0 }.joined(separator: " + ")
        let title = models.isEmpty ? command : "\(command) / \(models)"
        try encode(report).write(to: path.appendingPathExtension("json"), options: .atomic)
        try "# Blurt evaluation — \(title)\n\n\(body)\n\n\(references)\n"
            .write(to: path.appendingPathExtension("md"), atomically: true, encoding: .utf8)
        print(body)
        print("\nReports written to \(path.path).{json,md}")
    }
}
