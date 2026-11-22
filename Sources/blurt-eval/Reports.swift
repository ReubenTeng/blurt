import Foundation

struct Report: Codable {
    let command: String
    var engine: String? = nil
    var cleaner: String? = nil
    var dataset: String? = nil
    var samples: [Sample] = []
    var corpusCounts: [String: Int]? = nil
    var summaries: [String: Summary] = [:]
    var compared: [String: [String: Summary]]? = nil

    mutating func summarize() {
        summaries = Dictionary(grouping: samples, by: \.subset).mapValues(Summary.init)
        summaries["overall"] = Summary(samples)
    }
}

func pct(_ value: Double?) -> String {
    value.map { String(format: "%.2f%%", $0 * 100) } ?? "—"
}

func ms(_ value: Double) -> String { String(format: "%.3f", value * 1000) }

func table(_ headers: [String], _ rows: [[String]]) -> String {
    ([headers, headers.map { _ in "---" }] + rows)
        .map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
}

func metricsTable(_ summaries: [String: Summary], command: String) -> String {
    let rows = summaries.keys.sorted().compactMap { key -> [String]? in
        guard let s = summaries[key] else { return nil }
        let times = [ms(s.timing.mean), ms(s.timing.p50), ms(s.timing.p95)]
        if command == "cleanup" {
            return [key, String(s.count), pct(s.exactRate), pct(s.normalizedRate),
                    pct(s.similarity), pct(s.fillerRate), pct(s.obeyedRate)] + times
        }
        let rtf = s.rtf.map { String(format: "%.4f", $0) } ?? "—"
        return [key, String(s.count), pct(s.wer), pct(s.cer), rtf] + times
    }
    let headers = command == "cleanup"
        ? ["Mode", "Count", "Exact", "Normalized", "Similarity", "Filler leftover", "Obeyed dictation"]
        : ["Subset", "Count", "WER", "CER", "RTF"]
    return table(headers + ["Mean ms", "p50 ms", "p95 ms"], rows)
}

func compare(_ directory: URL) throws -> (Report, String) {
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    var latest: [String: [String: Summary]] = [:]
    for file in files.filter({ file in ["-asr.json", "-cleanup.json", "-e2e.json"].contains { file.lastPathComponent.hasSuffix($0) } })
        .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let result = try JSONDecoder().decode(Report.self, from: Data(contentsOf: file))
        let label = [result.engine, result.cleaner].compactMap { $0 }.joined(separator: " + ")
        let key = "\(result.command) / \(label)"
        for (subset, summary) in result.summaries {
            latest[key, default: [:]][subset] = summary
        }
    }
    guard !latest.isEmpty else { throw EvalError("No benchmark reports in \(directory.path)") }
    var rows: [[String]] = []
    for key in latest.keys.sorted() {
        let cleanup = key.hasPrefix("cleanup /")
        for (subset, summary) in latest[key, default: [:]].sorted(by: { $0.key < $1.key }) {
            rows.append([key, subset, String(summary.count), cleanup ? "—" : pct(summary.wer),
                         cleanup ? pct(summary.exactRate) : "—",
                         cleanup ? pct(summary.normalizedRate) : "—",
                         ms(summary.timing.p50), ms(summary.timing.p95)])
        }
    }
    return (Report(command: "compare", compared: latest),
            table(["Run", "Subset", "Count", "WER", "Exact", "Normalized", "p50 ms", "p95 ms"], rows))
}

let references = """
## README

External reference WER from the [NVIDIA model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3#huggingface-open-asr-leaderboard) for Parakeet TDT 0.6B v3 on full LibriSpeech test splits was 1.93% on test-clean and 3.59% on test-other. These figures use the [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard) methods. Local results use smaller subsets and a simplified normalizer.

WER and CER divide total edits by total reference words and characters. CER excludes spaces. RTF divides measured wall time by total audio time. Percentiles use the nearest rank. End-to-end WER uses the intended clean text as the reference. End-to-end latency starts at streaming finalization when available or at batch transcription otherwise. Model setup, file decoding, audio duration, and text insertion are outside the timed interval.

Cleanup similarity uses character edit distance on the original text. Filler rate counts cases that have more filler tokens than the reference. The dictation detector flags excess length or new answer-like openings. Review flagged cases in the JSON report.

Fetch uses the [OpenSLR LibriSpeech archives](https://www.openslr.org/12). The manifest takes fixed, evenly spaced positions in each split after sorting by utterance ID. The dictation set uses macOS voices at 175 words per minute. The exact audio can vary with the installed voice version. Compare shows the latest recorded result for each model and subset. Use the same dataset and sample count for model comparisons.

To measure parity with Wispr Flow, run both products on the same human recordings and score the same references.
"""
