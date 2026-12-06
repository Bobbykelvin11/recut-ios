import XCTest
@testable import ReCutCore

/// Answers every request locally. No test ever touches the network.
final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest, Data) -> (Int, Data))?
    static var requests: [(URLRequest, Data)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.readBody(request)
        Self.requests.append((request, body))
        let (code, data) = Self.handler?(request, body) ?? (599, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func readBody(_ r: URLRequest) -> Data {
        if let b = r.httpBody { return b }
        guard let stream = r.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

struct StubEngine: WritingEngine {
    let name: String
    let fails: Bool
    func write(_ input: WritingInput) async throws -> EngineOutput {
        if fails { throw EngineError.unavailable("\(name) is off") }
        return EngineOutput(writing: AIWriting(hook: "From \(name)", alternatives: ["a", "b", "c"], script: "s", replaceOriginalSound: false), engine: name)
    }
}

final class AIWritingTests: XCTestCase {
    let input = WritingInput(transcript: "I tried the new pizza oven today and the pizza came out perfect. The oven gets so hot.",
                             duration: 10, title: "Pizza night")

    override func setUp() {
        MockURLProtocol.handler = nil
        MockURLProtocol.requests = []
    }

    static func groqReply(_ content: String) -> Data {
        let obj: [String: Any] = ["choices": [["message": ["role": "assistant", "content": content]]]]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    static let goodJSON = #"{"hook":"This pizza oven is unreal","alternatives":["Perfect pizza in 90 seconds","Wait for the crust","I did not expect this"],"script":"I tried the new oven and it was perfect.","replace_original_sound":false}"#

    // MARK: Prompt

    func testPromptContainsTranscriptLengthAndJSONShape() {
        let m = PromptBuilder.messages(input)
        XCTAssertEqual(m.map { $0.role }, ["system", "user"])
        XCTAssertTrue(m[0].content.contains("JSON"))
        XCTAssertTrue(m[1].content.contains("pizza oven"))
        XCTAssertTrue(m[1].content.contains("New length: 10 seconds"))
        XCTAssertTrue(m[1].content.contains("about 23 words"))
        XCTAssertTrue(m[1].content.contains("\"alternatives\""))
        XCTAssertTrue(m[1].content.contains("Pizza night"))
        XCTAssertEqual(PromptBuilder.wordBudget(duration: 1), 8)
    }

    func testPromptTruncatesLongTranscripts() {
        let long = String(repeating: "word ", count: 2000)
        let t = PromptBuilder.trimmedTranscript(long)
        XCTAssertEqual(t.count, PromptBuilder.maxTranscriptChars + 3)
        XCTAssertTrue(t.hasSuffix("..."))
        XCTAssertEqual(PromptBuilder.trimmedTranscript("  a \n\n b  "), "a b")
    }

    // MARK: Parsing

    func testParseCleanJSON() throws {
        let w = try XCTUnwrap(AIResponseParser.parse(Self.goodJSON, input: input))
        XCTAssertEqual(w.hook, "This pizza oven is unreal")
        XCTAssertEqual(w.alternatives, ["Perfect pizza in 90 seconds", "Wait for the crust", "I did not expect this"])
        XCTAssertFalse(w.replaceOriginalSound)
        XCTAssertEqual(w.script, "I tried the new oven and it was perfect.")
    }

    func testParseFencedChattyReplyAndCleanup() throws {
        let reply = """
        Sure! Here you go:
        ```json
        {"hook": "\\"Best pizza ever\\" #food #viral", "alternatives": ["Best pizza ever", "Hot oven, hotter pizza"], "script": "", "replace_original_sound": true}
        ```
        """
        let w = try XCTUnwrap(AIResponseParser.parse(reply, input: input))
        XCTAssertEqual(w.hook, "Best pizza ever")
        XCTAssertEqual(w.alternatives.count, 3)                       // duplicate dropped, topped up offline
        XCTAssertEqual(w.alternatives.first, "Hot oven, hotter pizza")
        XCTAssertFalse(w.alternatives.contains("Best pizza ever"))
        XCTAssertFalse(w.script.isEmpty)                              // empty script replaced by the offline one
        XCTAssertTrue(w.replaceOriginalSound)
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(AIResponseParser.parse("no json here", input: input))
        XCTAssertNil(AIResponseParser.parse("{\"hook\": \"\"}", input: input))
        XCTAssertNil(AIResponseParser.parse("{not json}", input: input))
    }

    func testCleanLineLimitsLength() {
        let long = String(repeating: "amazing ", count: 20)
        let c = AIResponseParser.cleanLine(long)
        XCTAssertLessThanOrEqual(c.count, 70)
        XCTAssertFalse(c.hasSuffix(" "))
        XCTAssertEqual(AIResponseParser.limitWords("one two three four", max: 2), "one two")
    }

    func testScriptIsTrimmedToLength() throws {
        let words = Array(repeating: "talk", count: 200).joined(separator: " ")
        let json = #"{"hook":"Hi there","alternatives":[],"script":"\#(words)"}"#
        let w = try XCTUnwrap(AIResponseParser.parse(json, input: input))
        XCTAssertLessThanOrEqual(w.script.split(separator: " ").count, Int(23 * 1.3) + 2)
    }

    // MARK: Offline

    func testOfflineKeywordsAndTemplates() {
        XCTAssertEqual(OfflineWriter.keywords(input.transcript).first, "pizza")
        XCTAssertEqual(OfflineWriter.keywords(input.transcript).dropFirst().first, "oven")
        let w = OfflineWriter.writing(for: input)
        XCTAssertEqual(w.hook, "Wait until you see the pizza")
        XCTAssertEqual(w.alternatives.count, 3)
        XCTAssertLessThanOrEqual(w.script.split(separator: " ").count, 23)
        XCTAssertFalse(w.replaceOriginalSound)
        let empty = OfflineWriter.writing(for: WritingInput(transcript: "", duration: 8))
        XCTAssertEqual(empty.hook, "Wait for it...")
        XCTAssertTrue(empty.replaceOriginalSound)
    }

    // MARK: Groq (mocked)

    func testGroqRequestShapeAndSuccess() async throws {
        MockURLProtocol.handler = { _, _ in (200, Self.groqReply(Self.goodJSON)) }
        let writer = GroqWriter(apiKey: "gsk_test_000000000000000000", session: MockURLProtocol.session())
        let out = try await writer.write(input)
        XCTAssertEqual(out.engine, "Groq (llama-3.3-70b-versatile)")
        XCTAssertEqual(out.writing.hook, "This pizza oven is unreal")
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        let (req, body) = MockURLProtocol.requests[0]
        XCTAssertEqual(req.url, GroqWriter.endpoint)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test_000000000000000000")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "llama-3.3-70b-versatile")
        XCTAssertEqual((json["messages"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual((json["response_format"] as? [String: String])?["type"], "json_object")
    }

    func testGroqFallsBackToSmallModel() async throws {
        MockURLProtocol.handler = { _, body in
            let model = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["model"] as? String
            if model == "llama-3.3-70b-versatile" { return (503, Data("{}".utf8)) }
            return (200, Self.groqReply(Self.goodJSON))
        }
        let out = try await GroqWriter(apiKey: "gsk_test_000000000000000000", session: MockURLProtocol.session()).write(input)
        XCTAssertEqual(out.engine, "Groq (llama-3.1-8b-instant)")
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testGroqBadKeyStopsImmediately() async {
        MockURLProtocol.handler = { _, _ in (401, Data("{\"error\":\"invalid\"}".utf8)) }
        do {
            _ = try await GroqWriter(apiKey: "gsk_bad_00000000000000000000", session: MockURLProtocol.session()).write(input)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? EngineError, .http(401))
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testGroqUnreadableReplyFallsThrough() async {
        MockURLProtocol.handler = { _, _ in (200, Self.groqReply("I cannot help with that.")) }
        do {
            _ = try await GroqWriter(apiKey: "gsk_test_000000000000000000", session: MockURLProtocol.session()).write(input)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? EngineError, .badResponse)
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    // MARK: Engine order

    func testStandardEngineOrder() {
        XCTAssertEqual(EngineChain.standard(apple: nil, groqKey: nil).map { $0.name }, ["Offline templates"])
        XCTAssertEqual(EngineChain.standard(apple: nil, groqKey: "not-a-key").map { $0.name }, ["Offline templates"])
        XCTAssertEqual(EngineChain.standard(apple: nil, groqKey: " gsk_abcdefghijklmnopqrstu ").map { $0.name }, ["Groq", "Offline templates"])
        let apple = StubEngine(name: "Apple", fails: false)
        XCTAssertEqual(EngineChain.standard(apple: apple, groqKey: "gsk_abcdefghijklmnopqrstu").map { $0.name }, ["Apple", "Groq", "Offline templates"])
        XCTAssertFalse(GroqWriter.isPlausibleKey("gsk_short"))
        XCTAssertFalse(GroqWriter.isPlausibleKey(nil))
    }

    func testChainUsesFirstWorkingEngine() async {
        let r1 = await EngineChain.run([StubEngine(name: "Apple", fails: false), StubEngine(name: "Groq", fails: false)], input: input)
        XCTAssertEqual(r1.engine, "Apple")
        XCTAssertTrue(r1.notes.isEmpty)

        let r2 = await EngineChain.run([StubEngine(name: "Apple", fails: true), StubEngine(name: "Groq", fails: false)], input: input)
        XCTAssertEqual(r2.engine, "Groq")
        XCTAssertEqual(r2.notes.count, 1)
        XCTAssertTrue(r2.notes[0].hasPrefix("Apple skipped"))

        let r3 = await EngineChain.run([StubEngine(name: "Apple", fails: true), StubEngine(name: "Groq", fails: true)], input: input)
        XCTAssertEqual(r3.engine, "Offline templates")
        XCTAssertEqual(r3.writing.hook, "Wait until you see the pizza")
        XCTAssertEqual(r3.notes.count, 2)
    }

    func testChainWithMockedGroqFailureFallsToOffline() async {
        MockURLProtocol.handler = { _, _ in (500, Data()) }
        let engines = EngineChain.standard(apple: StubEngine(name: "Apple", fails: true), groqKey: "gsk_abcdefghijklmnopqrstu",
                                           session: MockURLProtocol.session())
        let r = await EngineChain.run(engines, input: input)
        XCTAssertEqual(r.engine, "Offline templates")
        XCTAssertEqual(r.notes.count, 2)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)   // both Groq models tried, both mocked
        XCTAssertTrue(MockURLProtocol.requests.allSatisfy { $0.0.url?.host == "api.groq.com" })
    }
}
