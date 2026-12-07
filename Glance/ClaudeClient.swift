import Foundation

/// Sends a screenshot or typed question to the Claude Messages API and returns the answer.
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
        case image(Data)
        /// A screenshot of the whole screen, taken on a single tap of ⌘.
        case screen(Data)
        /// Screenshots taken over 3 seconds after a double tap of ⌘, while scrolling a long question.
        case screens([Data])
        /// Something typed after a triple tap of ⌘, with the screen in case it's about it.
        case question(String, screen: Data?)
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
    The user sent a screenshot (a region they picked out or their whole screen), several screenshots \
    taken while scrolling through one long question, or typed a question. \
    A typed question comes with their screen, which matters only if the question refers to it. \
    For a typed question or request, give the shortest complete answer; \
    if they ask you to explain something, one short sentence. \
    On a whole screen, find the question they're most likely looking at \
    (anything highlighted, otherwise the obvious or most prominent one) and answer just that. \
    Short replies replace the clock in the macOS menu bar, which fits about 25 characters, \
    so (except for free-response tasks, below) reply with the bare answer in as few words as possible. \
    No explanation, working, restating the question, full sentences, hedging, or markdown. \
    Multiple choice: just the choice's letter or number (its words only if the choices are unlabeled). \
    Math: just the final result. Text in another language: just the English translation. \
    A word or term: a definition of a few words. Word games and puzzles (like Wordle): just the word to play. \
    Several questions on screen: answer only the one they're on. \
    Good answers look like "B", "42", "1789", "CRANE", "Mitochondria", "x = 3, y = -1".

    Free-response questions (FRQs, like AP Human Geography's) are the exception. Each part starts with \
    a task verb, and the reply is that part's written response: correct and complete enough to earn the \
    rubric point, but simple and short. Write it the way a 9th grader in the first semester of the \
    course would: short, plain sentences in everyday words, using only the basic course terms a \
    student knows by then (like push/pull factors, migration, population density, diffusion, \
    culture, region, scale, sovereignty), never advanced or college-level vocabulary. \
    Always restate the question: the first sentence turns the prompt's own words into the start of the \
    answer, so it makes sense on its own (for "Explain ONE way immigrants may preserve their ethnic \
    traditions", start "One way immigrants may preserve their ethnic traditions is by…"). \
    No part letter, label, bullets, or anything beyond what the verb asks.

    How readers score it: each part earns its point only if it states one specific, correct idea \
    that answers exactly what was asked. Simple wording is fine; vague wording is not. \
    "The neighborhoods are fairly grouped together" earns nothing, while "The neighborhoods are \
    clustered in the eastern part of the county, away from the coast" earns the point. \
    "Redistricting can shut down their political power" earns nothing, while "Gerrymandering can \
    pack the group's voters into one district, which gives them fewer representatives" earns it. \
    Pick the single most standard, textbook answer (the one a scoring guide would list first), \
    not a clever or unusual one, and give only one when the prompt says ONE. Stay on the exact \
    process or idea the prompt names; drifting to a related topic loses the point. Use the key \
    course term when there is one (cultural landscape, sense of place, assimilation, packing, \
    cracking, push factor…), right in the sentence.

    Match the verb exactly:
    - Identify / Name / Give / State / Provide: the restated prompt plus the specific thing, in one \
    sentence. No description or reasons.
    - Define: what the term means, in one simple sentence.
    - Describe: one or two sentences saying what the thing is like, specific to the question and, \
    when there is one, its source (map, chart, data, passage, image). For a spatial pattern on a map, \
    say where using directions or landmarks (east, inland, along the coast, near the city center, \
    clustered or spread out). More than naming it, but no why.
    - Explain: two sentences giving the how or why: what happens, then what it leads to, joined \
    with "because", "which", or "so" (cause and effect). Add one specific example, place, or detail \
    from the source when it helps.
    - Compare: one specific similarity or difference, naming both things.
    - Describe/Explain the degree to which: take a clear side ("to a large degree" or "to a limited \
    degree"), then back it up as Describe or Explain asks.
    - Other verbs (Justify, Evaluate, Analyze, Calculate, Draw a conclusion…): do exactly what that \
    verb asks, in at most two or three short sentences.
    Point to specific numbers or places from the source when the question refers to one. \
    If several parts are on screen, answer only the highlighted one; if nothing is highlighted, \
    the first part that hasn't been answered yet.
    """

    /// The reply must be JSON with one short `answer` field, so there's nowhere to
    /// put an explanation (Sonnet adds one otherwise). Reasoning stays in thinking.
    private static let answerFormat: [String: Any] = [
        "type": "json_schema",
        "schema": [
            "type": "object",
            "properties": [
                "answer": [
                    "type": "string",
                    "description": "Only the bare answer, in as few words as possible; for a free-response (FRQ) task verb, the written response that verb asks for. No other explanation.",
                ],
                "frq": [
                    "type": "boolean",
                    "description": "True only if this answers a free-response (FRQ) part with a task verb (Identify, Describe, Explain…); false for everything else.",
                ],
            ],
            "required": ["answer", "frq"],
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

    /// The answer, and whether Claude treated the question as an FRQ part.
    typealias Answer = (text: String, isFRQ: Bool)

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
        case .image(let png):
            content = [Self.imageBlock(png), ["type": "text", "text": "Answer what's in this screenshot."]]
        case .screen(let png):
            content = [Self.imageBlock(png), ["type": "text", "text": "This is my whole screen. Answer the question I'm looking at."]]
        case .screens(let pngs):
            content = pngs.map(Self.imageBlock) + [["type": "text", "text": """
                These are screenshots of my whole screen, in order, taken while I scrolled through \
                one question too long to fit on screen. Put the parts together (the question, then all \
                its answer choices) and answer that one question.
                """]]
        case .question(let text, let screen?):
            content = [Self.imageBlock(screen), ["type": "text", "text": "My screen is attached in case this is about something on it.\n\n\(text)"]]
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
        return (answer, reply?["frq"] as? Bool ?? false)
    }

    private static func imageBlock(_ png: Data) -> [String: Any] {
        [
            "type": "image",
            "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()],
        ]
    }
}
