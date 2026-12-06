import Foundation

/// What the AI writers get: the transcript and the new length.
public struct WritingInput: Equatable, Sendable {
    public var transcript: String
    public var duration: Double
    public var title: String

    public init(transcript: String, duration: Double, title: String = "") {
        self.transcript = transcript
        self.duration = duration
        self.title = title
    }
}

/// The AI's words for the edit: a hook, three alternatives and a voiceover script.
public struct AIWriting: Codable, Equatable, Sendable {
    public var hook: String
    public var alternatives: [String]
    public var script: String
    public var replaceOriginalSound: Bool

    public init(hook: String, alternatives: [String], script: String, replaceOriginalSound: Bool) {
        self.hook = hook
        self.alternatives = alternatives
        self.script = script
        self.replaceOriginalSound = replaceOriginalSound
    }
}

public struct EngineOutput: Sendable {
    public var writing: AIWriting
    public var engine: String
    public init(writing: AIWriting, engine: String) {
        self.writing = writing
        self.engine = engine
    }
}

public protocol WritingEngine: Sendable {
    var name: String { get }
    func write(_ input: WritingInput) async throws -> EngineOutput
}

public enum EngineError: LocalizedError, Equatable {
    case unavailable(String)
    case badResponse
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .badResponse: return "the reply could not be read"
        case .http(let code):
            if code == 401 || code == 403 { return "the key was refused (HTTP \(code))" }
            if code == 429 { return "rate limited, try again in a minute (HTTP 429)" }
            return "server error (HTTP \(code))"
        }
    }
}

/// Saved with the project so the editor can show hook ideas, the teleprompter and the summary.
public struct AIResult: Codable, Equatable, Sendable {
    public var engine: String
    public var hookAlternatives: [String]
    public var script: String
    public var suggestReplaceSound: Bool
    public var summary: [String]

    public init(engine: String, hookAlternatives: [String], script: String, suggestReplaceSound: Bool, summary: [String]) {
        self.engine = engine
        self.hookAlternatives = hookAlternatives
        self.script = script
        self.suggestReplaceSound = suggestReplaceSound
        self.summary = summary
    }
}

// MARK: - Prompt

public struct ChatMessage: Codable, Equatable, Sendable {
    public var role: String
    public var content: String
    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public enum PromptBuilder {
    public static let maxTranscriptChars = 2500

    /// About 2.3 spoken words per second.
    public static func wordBudget(duration: Double) -> Int {
        max(8, Int((duration * 2.3).rounded()))
    }

    public static let system = """
    You are a short-video editor. You write honest, punchy hooks and short voiceover scripts \
    for the creator's own video, based only on what the transcript says. No hashtags, no emojis. \
    Reply with JSON only.
    """

    public static func trimmedTranscript(_ t: String) -> String {
        let clean = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if clean.count <= maxTranscriptChars { return clean }
        return String(clean.prefix(maxTranscriptChars)) + "..."
    }

    public static func user(_ input: WritingInput) -> String {
        let seconds = Int(input.duration.rounded())
        let words = wordBudget(duration: input.duration)
        let transcript = trimmedTranscript(input.transcript)
        let title = input.title.isEmpty ? "Untitled" : input.title
        return """
        Video title: \(title)
        New length: \(seconds) seconds
        Transcript (may be empty): \"\"\"\(transcript)\"\"\"

        Write:
        1. hook: one opening line for the first seconds, at most 8 words.
        2. alternatives: 3 different hook lines, same rules.
        3. script: a voiceover script of about \(words) words that fits \(seconds) seconds, plain spoken English.
        4. replace_original_sound: true if the transcript is empty or has little speech, otherwise false.

        Reply with only this JSON:
        {"hook": "...", "alternatives": ["...", "...", "..."], "script": "...", "replace_original_sound": false}
        """
    }

    public static func messages(_ input: WritingInput) -> [ChatMessage] {
        [ChatMessage(role: "system", content: system), ChatMessage(role: "user", content: user(input))]
    }
}

// MARK: - Parsing

public enum AIResponseParser {
    struct Raw: Decodable {
        var hook: String?
        var alternatives: [String]?
        var script: String?
        var replace_original_sound: Bool?
    }

    /// Pulls the first {...} block out of a reply (models sometimes add ``` fences or chatter).
    public static func extractJSON(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return String(text[start...end])
    }

    /// Trims quotes, hashtags and extra spaces; keeps hooks short.
    public static func cleanLine(_ s: String, maxChars: Int = 70) -> String {
        let quotes = CharacterSet(charactersIn: "\"'“”‘’`*")
        let noTags = s.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.hasPrefix("#") }
        var t = noTags.joined(separator: " ").trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = t.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if t.count > maxChars {
            var cut = ""
            for w in words {
                let next = cut.isEmpty ? w : cut + " " + w
                if next.count > maxChars { break }
                cut = next
            }
            t = cut.isEmpty ? String(t.prefix(maxChars)) : cut
        }
        return t
    }

    public static func limitWords(_ s: String, max: Int) -> String {
        let words = s.split(whereSeparator: { $0.isWhitespace })
        if words.count <= max { return words.joined(separator: " ") }
        return words.prefix(max).joined(separator: " ")
    }

    public static func parse(_ text: String, input: WritingInput) -> AIWriting? {
        guard let json = extractJSON(text), let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        let hook = cleanLine(raw.hook ?? "")
        if hook.isEmpty { return nil }
        let fallback = OfflineWriter.writing(for: input)
        var alts: [String] = []
        var seen: Set<String> = [hook.lowercased()]
        for a in (raw.alternatives ?? []) + fallback.alternatives + [fallback.hook] {
            let c = cleanLine(a)
            if c.isEmpty || seen.contains(c.lowercased()) { continue }
            seen.insert(c.lowercased())
            alts.append(c)
            if alts.count == 3 { break }
        }
        let budget = PromptBuilder.wordBudget(duration: input.duration)
        var script = limitWords(raw.script ?? "", max: Int(Double(budget) * 1.3) + 2)
        if script.isEmpty { script = fallback.script }
        let replace = raw.replace_original_sound ?? input.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return AIWriting(hook: hook, alternatives: alts, script: script, replaceOriginalSound: replace)
    }
}

// MARK: - Offline fallback

/// Template hooks from transcript keywords. Always works, no network, no model.
public struct OfflineWriter: WritingEngine {
    public let name = "Offline templates"
    public init() {}

    public func write(_ input: WritingInput) async throws -> EngineOutput {
        EngineOutput(writing: Self.writing(for: input), engine: name)
    }

    static let stopwords: Set<String> = [
        "this", "that", "with", "have", "from", "they", "them", "then", "than", "there", "their", "what", "when", "where",
        "which", "while", "would", "could", "should", "about", "just", "like", "really", "very", "into", "your", "yours",
        "were", "been", "being", "will", "some", "more", "much", "also", "only", "because", "know", "going", "gonna",
        "want", "right", "okay", "yeah", "here", "these", "those", "said", "make", "made", "does", "doing", "done",
        "come", "came", "back", "over", "even", "still", "thing", "things", "something", "actually", "literally", "maybe",
        "think", "thought", "every", "after", "before", "again", "other", "people", "guys", "today", "look", "lets",
    ]

    /// Most frequent meaningful words (4+ letters), ties broken by first appearance.
    public static func keywords(_ transcript: String, max: Int = 3) -> [String] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        let tokens = transcript.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" })
        for raw in tokens {
            let w = raw.replacingOccurrences(of: "'", with: "")
            if w.count < 4 || stopwords.contains(w) { continue }
            if counts[w] == nil { order.append(w) }
            counts[w, default: 0] += 1
        }
        let ranked = order.enumerated().sorted { a, b in
            let ca = counts[a.element] ?? 0
            let cb = counts[b.element] ?? 0
            return ca != cb ? ca > cb : a.offset < b.offset
        }
        return ranked.prefix(max).map { $0.element }
    }

    public static func writing(for input: WritingInput) -> AIWriting {
        let transcript = input.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = keywords(transcript)
        var hooks: [String]
        if let k = keys.first {
            let k2 = keys.count > 1 ? keys[1] : k
            hooks = [
                "Wait until you see the \(k)",
                "Nobody talks about the \(k2)",
                "The \(k) part changes everything",
                "Here's what happened with the \(k2)",
            ]
        } else {
            hooks = ["Wait for it...", "You need to see this", "Watch till the end", "This changed everything"]
        }
        let budget = PromptBuilder.wordBudget(duration: input.duration)
        var script: String
        if !transcript.isEmpty {
            let firstSentence = transcript.split(whereSeparator: { ".!?".contains($0) }).first.map(String.init) ?? transcript
            script = "Quick story. \(firstSentence.trimmingCharacters(in: .whitespaces)). And here's the best part, so watch till the end."
        } else {
            script = "Here's something you need to see. Watch closely, because the best part is coming. Stay till the end."
        }
        script = AIResponseParser.limitWords(script, max: budget)
        return AIWriting(hook: hooks[0], alternatives: Array(hooks[1...3]), script: script, replaceOriginalSound: transcript.isEmpty)
    }
}

// MARK: - Groq (user's own free key)

public struct GroqWriter: WritingEngine {
    public static let endpoint = URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    public static let models = ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"]

    public let name = "Groq"
    let apiKey: String
    let session: URLSession
    let models: [String]

    public init(apiKey: String, session: URLSession = .shared, models: [String] = GroqWriter.models) {
        self.apiKey = apiKey
        self.session = session
        self.models = models
    }

    public static func isPlausibleKey(_ key: String?) -> Bool {
        guard let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return k.hasPrefix("gsk_") && k.count >= 20 && !k.contains(" ")
    }

    public static func makeRequest(model: String, messages: [ChatMessage], apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": 0.8,
            "max_tokens": 500,
            "response_format": ["type": "json_object"],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// choices[0].message.content from an OpenAI-compatible reply.
    public static func content(from data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw EngineError.badResponse }
        return content
    }

    public func write(_ input: WritingInput) async throws -> EngineOutput {
        let messages = PromptBuilder.messages(input)
        var lastError: Error = EngineError.badResponse
        for model in models {
            do {
                let request = try Self.makeRequest(model: model, messages: messages, apiKey: apiKey)
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw EngineError.http(code) }
                let text = try Self.content(from: data)
                guard let writing = AIResponseParser.parse(text, input: input) else { throw EngineError.badResponse }
                return EngineOutput(writing: writing, engine: "Groq (\(model))")
            } catch EngineError.http(let code) where code == 401 || code == 403 {
                throw EngineError.http(code)   // a bad key fails the same on every model
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

// MARK: - Engine order

public struct EngineResult: Sendable {
    public var writing: AIWriting
    public var engine: String
    public var notes: [String]
}

public enum EngineChain {
    /// Apple on-device first, then the user's Groq key, then offline templates (always last, always works).
    public static func standard(apple: (any WritingEngine)?, groqKey: String?, session: URLSession = .shared) -> [any WritingEngine] {
        var list: [any WritingEngine] = []
        if let apple { list.append(apple) }
        if GroqWriter.isPlausibleKey(groqKey), let key = groqKey?.trimmingCharacters(in: .whitespacesAndNewlines) {
            list.append(GroqWriter(apiKey: key, session: session))
        }
        list.append(OfflineWriter())
        return list
    }

    /// Tries each engine in order. Never fails: falls back to the offline templates.
    public static func run(_ engines: [any WritingEngine], input: WritingInput) async -> EngineResult {
        var notes: [String] = []
        for engine in engines {
            do {
                let out = try await engine.write(input)
                return EngineResult(writing: out.writing, engine: out.engine, notes: notes)
            } catch {
                notes.append("\(engine.name) skipped: \(error.localizedDescription)")
            }
        }
        let out = EngineOutput(writing: OfflineWriter.writing(for: input), engine: OfflineWriter().name)
        return EngineResult(writing: out.writing, engine: out.engine, notes: notes)
    }
}
