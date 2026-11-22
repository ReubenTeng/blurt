import BlurtCore
import CryptoKit
import Foundation
import llama

public actor LlamaCleaner: TextCleaner {
    public nonisolated let descriptor: ModelDescriptor
    private let localModel: URL?
    private let policy: CleanupPolicy
    private var preparation: Task<Void, Error>?
    private var engine: LlamaEngine?
    public private(set) var lastTokensPerSecond: Double = 0

    public init(id: String = CleanerCatalog.defaultID, policy: CleanupPolicy = .init()) {
        descriptor = CleanerCatalog.models.first { $0.id == id && CleanerCatalog.artifact(id: id) != nil }
            ?? CleanerCatalog.models[0]
        localModel = nil
        self.policy = policy
    }

    public init(localModel: URL, policy: CleanupPolicy = .init()) {
        descriptor = ModelDescriptor(id: localModel.path, kind: .llm, displayName: localModel.lastPathComponent, sizeBytes: 0)
        self.localModel = localModel
        self.policy = policy
    }

    public var isReady: Bool { engine != nil }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if engine != nil { progress(1); return }
        if preparation == nil {
            let id = descriptor.id
            let size = descriptor.sizeBytes
            let local = localModel
            preparation = Task {
                defer { preparation = nil }
                let file: URL
                if let local {
                    file = local
                } else {
                    guard let source = CleanerCatalog.artifact(id: id) else { throw BlurtError.modelNotReady(id) }
                    file = try await ModelDownload.fetch(source.url, id: id, size: size,
                                                         checksum: source.sha256, progress: progress)
                }
                let loaded = try LlamaEngine(file: file, id: id)
                try loaded.warm()
                engine = loaded
            }
        }
        try await preparation?.value
        progress(1)
    }

    public func clean(_ request: CleanupRequest) async throws -> CleanupResult {
        let rules = RuleBasedCleaner()
        let fallback = rules.fallback(request)
        let prepared = rules.prePass(request)
        lastTokensPerSecond = 0
        guard rules.snippet(in: request) == nil || request.mode == .command,
              !policy.shouldSkip(request, prepared: prepared), let engine else {
            return CleanupResult(text: fallback)
        }
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let value = try engine.generate(user: CleanupPrompt.user(request, transcript: prepared),
                                            transcript: prepared + (request.mode == .command ? (request.context.selectedText ?? "") : ""))
            lastTokensPerSecond = value.rate
            return CleanupResult(text: policy.guarded(value.text, prepared: prepared, request: request, fallback: fallback),
                                 inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
        } catch {
            try Task.checkCancellation()
            return CleanupResult(text: fallback, inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
        }
    }
}

enum ModelDownload {
    static func fetch(_ source: URL, id: String, size: Int64, checksum: String,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let folder = BlurtPaths.model(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("model.gguf")
        if FileManager.default.fileExists(atPath: target.path) { return target }

        let lock = open(folder.appendingPathComponent(".download.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw BlurtError.modelDownloadFailed(id) }
        defer { close(lock) }
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK else { throw BlurtError.modelDownloadFailed(id) }
            try await Task.sleep(for: .milliseconds(250))
        }
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let partial = folder.appendingPathComponent("model.gguf.partial")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["--fail", "--location", "--silent", "--show-error", "--retry", "2",
                             "--continue-at", "-", "--output", partial.path, source.absoluteString]
        let currentSize = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if Int64(currentSize) < size {
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            while process.isRunning {
                let count = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                progress(min(0.99, Double(count) / Double(size)))
                try await Task.sleep(for: .milliseconds(250))
            }
            guard process.terminationStatus == 0 else {
                throw BlurtError.modelDownloadFailed("\(id): curl status \(process.terminationStatus)")
            }
        }
        let file = try FileHandle(forReadingFrom: partial)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        let actual = hash.finalize().map { String(format: "%02x", Int($0)) }.joined()
        guard actual == checksum else {
            try FileManager.default.removeItem(at: partial)
            throw BlurtError.modelDownloadFailed("\(id): GGUF checksum mismatch.")
        }
        try FileManager.default.moveItem(at: partial, to: target)
        return target
    }
}

// Each engine and its C state belong to one actor.
final class LlamaEngine {
    private static let backend: Void = {
        if ProcessInfo.processInfo.environment["BLURT_LLAMA_LOG"] != "1" {
            llama_log_set({ _, _, _ in }, nil)
            ggml_log_set({ _, _, _ in }, nil)
        }
        llama_backend_init()
    }()
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let sampler: UnsafeMutablePointer<llama_sampler>
    private let id: String
    private var previous: [llama_token] = []

    init(file: URL, id: String, meeting: Bool = false) throws {
        _ = Self.backend
        var parameters = llama_model_default_params()
        parameters.n_gpu_layers = Int32.max
        guard let model = llama_model_load_from_file(file.path, parameters) else { throw BlurtError.modelNotReady(id) }
        var settings = llama_context_default_params()
        settings.n_ctx = meeting ? 32768 : 4096
        if meeting {
            settings.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
            settings.type_k = GGML_TYPE_Q8_0
            settings.type_v = GGML_TYPE_Q8_0
        }
        settings.n_batch = 512
        settings.no_perf = false
        guard let context = llama_init_from_model(model, settings) else {
            llama_model_free(model)
            throw BlurtError.modelNotReady(id)
        }
        self.model = model
        self.context = context
        self.vocab = llama_model_get_vocab(model)
        self.sampler = llama_sampler_init_greedy()
        self.id = id
    }

    func warm() throws {
        // Prefill the fixed Qwen prefix during preparation.
        if id == CleanerCatalog.defaultID || id == CleanerCatalog.smallerID {
            let prefix = try tokens("<|im_start|>system\n" + CleanupPrompt.system + "<|im_end|>\n", special: true)
            try prefill(prefix[...])
            previous = prefix
        }
    }

    deinit {
        llama_sampler_free(sampler)
        llama_free(context)
        llama_model_free(model)
    }

    private func tokens(_ text: String, special: Bool) throws -> [llama_token] {
        guard text.utf8.count < Int(Int32.max) - 8 else { throw BlurtError.other("Cleanup input is too large.") }
        var result = [llama_token](repeating: 0, count: text.utf8.count + 8)
        let count = llama_tokenize(vocab, text, Int32(text.utf8.count), &result, Int32(result.count), special, special)
        guard count >= 0 else { throw BlurtError.other("Could not tokenize cleanup input.") }
        return Array(result.prefix(Int(count)))
    }

    private func prompt(_ user: String) -> String {
        if id == CleanerCatalog.defaultID || id == CleanerCatalog.smallerID {
            let thinking = id == CleanerCatalog.smallerID ? "<think>\n\n</think>\n\n" : ""
            return "<|im_start|>system\n" + CleanupPrompt.system + "<|im_end|>\n<|im_start|>user\n"
                + user + "<|im_end|>\n<|im_start|>assistant\n" + thinking
        }
        let template = llama_model_chat_template(model, nil)
        return CleanupPrompt.system.withCString { system in
            user.withCString { content in
                "system".withCString { systemRole in
                    "user".withCString { userRole in
                        let chat = [
                            llama_chat_message(role: systemRole, content: system),
                            llama_chat_message(role: userRole, content: content)
                        ]
                        var buffer = [CChar](repeating: 0, count: 16384)
                        var length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
                        if length >= buffer.count {
                            buffer = [CChar](repeating: 0, count: Int(length) + 1)
                            length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
                        }
                        guard length > 0, length < buffer.count else {
                            return CleanupPrompt.system + "\n\n" + user + "\n\nOutput:\n"
                        }
                        let text = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        return text.hasSuffix("<|im_start|>assistant\n") && text.contains("<think>")
                            ? text + "<think>\n\n</think>\n\n" : text
                    }
                }
            }
        }
    }

    private func decode(_ input: [llama_token]) throws {
        var batch = input
        let status = batch.withUnsafeMutableBufferPointer {
            llama_decode(context, llama_batch_get_one($0.baseAddress, Int32($0.count)))
        }
        guard status == 0 else { throw BlurtError.other("llama.cpp decode status \(status)") }
    }

    private func prefill(_ input: ArraySlice<llama_token>) throws {
        let batchSize = Int(llama_n_batch(context))
        for offset in stride(from: input.startIndex, to: input.endIndex, by: batchSize) {
            try Task.checkCancellation()
            try decode(Array(input[offset..<min(input.endIndex, offset + batchSize)]))
        }
    }

    func generate(user: String, transcript: String) throws -> (text: String, rate: Double) {
        let input = try tokens(prompt(user), special: true)
        let budget = try tokens(transcript, special: false).count * 3 / 2 + 32
        return try generate(input: input, budget: budget)
    }

    enum Limit: Error { case output }

    func meetingTokens(_ text: String) throws -> Int {
        try tokens(text, special: true).count
    }

    var contextSize: Int { Int(llama_n_ctx(context)) }

    func generateMeeting(_ prompt: String, budget: Int, grammar: String) throws -> (text: String, rate: Double) {
        guard let format = llama_sampler_init_grammar(vocab, grammar, "root") else {
            throw BlurtError.other("Could not initialize meeting output grammar.")
        }
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        defer { llama_sampler_free(chain) }
        llama_sampler_chain_add(chain, format)
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        return try generate(input: tokens(prompt, special: true), budget: budget, formatSampler: chain)
    }

    private func generate(input: [llama_token], budget: Int, formatSampler: UnsafeMutablePointer<llama_sampler>? = nil) throws -> (text: String, rate: Double) {
        guard !input.isEmpty, input.count + budget <= llama_n_ctx(context) else {
            throw BlurtError.other("Cleanup input exceeds the model context.")
        }
        do {
            var prefix = zip(input.dropLast(), previous).prefix { $0.0 == $0.1 }.count
            let memory = llama_get_memory(context)
            if !llama_memory_seq_rm(memory, 0, llama_pos(prefix), -1) {
                llama_memory_clear(memory, true)
                prefix = 0
            }
            previous = input
            try prefill(input[prefix...])
            let start = ProcessInfo.processInfo.systemUptime
            var output: [UInt8] = []
            for index in 0..<budget {
                try Task.checkCancellation()
                let token = llama_sampler_sample(formatSampler ?? sampler, context, -1)
                if llama_vocab_is_eog(vocab, token) {
                    return (String(decoding: output, as: UTF8.self),
                            Double(index) / max(0.000001, ProcessInfo.processInfo.systemUptime - start))
                }
                var piece = [CChar](repeating: 0, count: 256)
                var count = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, true)
                if count < 0 {
                    piece = [CChar](repeating: 0, count: Int(-count))
                    count = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, true)
                }
                guard count >= 0 else { throw BlurtError.other("Could not decode a cleanup token.") }
                output.append(contentsOf: piece.prefix(Int(count)).map { UInt8(bitPattern: $0) })
                try decode([token])
                previous.append(token)
            }
            throw Limit.output
        } catch {
            llama_memory_clear(llama_get_memory(context), true)
            previous = []
            throw error
        }
    }
}
