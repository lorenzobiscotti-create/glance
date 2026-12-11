import Foundation

/// Sends the screen's text or a typed question to the Claude Messages API and returns the answer.
/// Swift has no official Anthropic SDK, so this calls the REST API directly.
struct ClaudeClient {
    let apiKey: String
    var model = Model.chosen.rawValue

    enum Model: String, CaseIterable {
        case opus = "claude-opus-5-5"
        case sonnet = "claude-sonnet-5-5"

        var menuTitle: String {
            switch self {
            case .opus: "Opus 5.5 (smarter)"
            case .sonnet: "Sonnet 5.5 (faster, half the cost)"
            }
        }

        var shortName: String {
            switch self {
            case .opus: "Opus 5.5"
            case .sonnet: "Sonnet 5.5"
            }
        }

        /// The model picked in Glance's menu; Opus until changed.
        static var chosen: Model {
            get { UserDefaults.standard.string(forKey: "model").flatMap(Model.init) ?? .opus }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "model") }
        }
    }

    enum Input {
        /// The text visible in the front window, read on a single tap of ⌘.
        case screenText(String)
        /// Something typed after a triple tap of ⌘, with the screen's text in case it's about it.
        case question(String, screenText: String?)
    }

    enum ClaudeError: LocalizedError {
        case http(Int, String)
        case refused
        case empty

        var errorDescription: String? {
            switch self {
            case .http(let code, let message): "API error \(code): \(message)"
            case .refused: "Claude declined to answer"
            case .empty: "No answer came back"
            }
        }
    }

    private static let systemPrompt = """
    You get the text visible in the front window of the user's Mac, read through macOS \
    Accessibility: an "App:" and "Window:" header, then the on-screen text as lines from top to \
    bottom. Pictures come through only as their alt text, if any. The line starting with ">>> " \
    is the one nearest the user's mouse pointer; the question they're on is the one that line \
    belongs to (the question it's in, or the question whose choices it's among). \
    A typed question comes with this screen text, which matters only if the question refers to it.

    Almost everything is multiple choice. Answer with the bare answer only: \
    no explanation, working, restating the question, sentences, hedging, or markdown.
    - Multiple choice: just the choice's letter, like "B". If the choices aren't lettered, \
    letter them A, B, C… in order from the top. Select-all-that-apply: the letters together in alphabetical order, like "AC".
    - True/false: "T" or "F".
    - Anything else: the shortest complete answer (math: the final result; a term: a few-word \
    definition; another language: the English translation). For a typed question or request, the \
    shortest complete answer; if they ask you to explain, one short sentence.
    - Good answers look like "B", "AC", "T", "42", "1789", "Mitochondria", "x = 3, y = -1".

    Reply with two fields. "answer": the answer to the question at the pointer. "all": when \
    two or more questions are visible, every visible question you can answer, one per line as \
    "<number>. <answer>" (the question's own number, otherwise 1, 2, 3… from the top), \
    for example "3. B\\n4. D\\n5. A"; an empty string when only one question is visible. \
    If no question is visible, "answer" is "No question found" and "all" is empty.
    """

    /// The reply must be JSON with short `answer` and `all` fields, so there's nowhere to
    /// put an explanation (Sonnet adds one otherwise). Reasoning stays in thinking.
    private static let answerFormat: [String: Any] = [
        "type": "json_schema",
        "schema": [
            "type": "object",
            "properties": [
                "answer": [
                    "type": "string",
                    "description": "Only the bare answer to the question at the pointer, like \"B\". No explanation.",
                ],
                "all": [
                    "type": "string",
                    "description": "Every visible question's answer, one per line like \"3. B\", when two or more are visible; otherwise empty.",
                ],
            ],
            "required": ["answer", "all"],
            "additionalProperties": false,
        ] as [String: Any],
    ]

    /// True if the key works, false if the API rejects it, nil if it couldn't tell (e.g. offline).
    func checkKey() async -> Bool? {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
        request.timeoutInterval = 15
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return nil }
        switch status {
        case 200: return true
        case 401, 403: return false
        default: return nil
        }
    }

    /// The answer to the question at the pointer, and every visible question's answer
    /// ("3. B\n4. D"), empty when only one question was on screen.
    typealias Answer = (text: String, all: String)

    func answer(_ input: Input) async throws -> Answer {
        do {
            return try await answer(input, strictFormat: true)
        } catch ClaudeError.http(400, _) {
            // Should the API ever reject the answer format, plain text still works.
            return try await answer(input, strictFormat: false)
        }
    }

    private func answer(_ input: Input, strictFormat: Bool) async throws -> Answer {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        // Lets the API retry on another model if this one refuses.
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")

        let content: [[String: Any]]
        switch input {
        case .screenText(let screen):
            content = [["type": "text", "text": "My screen:\n\n\(screen)\n\nAnswer the question I'm on."]]
        case .question(let text, let screen?):
            content = [["type": "text", "text": "My screen, in case this is about something on it:\n\n\(screen)\n\nMy question: \(text)"]]
        case .question(let text, nil):
            content = [["type": "text", "text": text]]
        }
        let message: [String: Any] = ["role": "user", "content": content]
        // Low effort keeps answers quick; raise to "medium" or "high" for harder problems.
        var outputConfig: [String: Any] = ["effort": "low"]
        if strictFormat { outputConfig["format"] = Self.answerFormat }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4000,
            "system": Self.systemPrompt,
            "output_config": outputConfig,
            "fallbacks": "default",
            "messages": [message],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? "Unknown error"
            throw ClaudeError.http(status, message)
        }
        if json["stop_reason"] as? String == "refusal" {
            throw ClaudeError.refused
        }

        // Thinking blocks come back too; keep only the text.
        let blocks = json["content"] as? [[String: Any]] ?? []
        let text = blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        // If the JSON ever comes back broken, fall back to its first line.
        let answer = (reply?["answer"] as? String ?? text.split(separator: "\n").first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw ClaudeError.empty }
        let all = (reply?["all"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (answer, all)
    }
}
