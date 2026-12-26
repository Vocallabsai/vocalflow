import XCTest
@testable import VocalFlow

final class PandaBackendTests: XCTestCase {
    func testRoutes() {
        let secure = PandaBackend(baseURL: URL(string: "https://api.example.com")!)
        XCTAssertEqual(secure.listenURL.absoluteString, "wss://api.example.com/panda/listen")
        XCTAssertEqual(secure.polishURL.absoluteString, "https://api.example.com/panda/polish")
        XCTAssertEqual(secure.modelsURL.absoluteString, "https://api.example.com/panda/models")

        let local = PandaBackend(baseURL: URL(string: "http://localhost:3000")!)
        XCTAssertEqual(local.listenURL.absoluteString, "ws://localhost:3000/panda/listen")
    }

    func testTokenComesFromTheAccount() async {
        let backend = PandaBackend(baseURL: URL(string: "https://api.example.com")!)
        let none = await backend.token()
        XCTAssertNil(none)
        backend.configure(token: { "tok-1" })
        let token = await backend.token()
        XCTAssertEqual(token, "tok-1")
        XCTAssertFalse(backend.isSignedIn)
        backend.setSignedIn(true)
        XCTAssertTrue(backend.isSignedIn)
    }
}

final class LLMServiceBackendTests: XCTestCase {
    private var backend: PandaBackend!
    private var llm: LLMService!

    override func setUp() {
        StubAuthServer.reset()
        backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { "user-token" })
        llm = LLMService(backend: backend, session: StubAuthServer.session())
        // Not a GraphQL call: the stub files it under the empty operation name.
        StubAuthServer.responses[""] = (200, #"{"choices":[{"message":{"content":"<think>hmm</think>Hello, world."}}]}"#)
    }

    func testChatGoesToPandasServerWithTheLoginToken() async throws {
        let answer = try await llm.chat(messages: [["role": "user", "content": "hi"]], temperature: 0.3)
        XCTAssertEqual(answer, "Hello, world.")

        let call = try XCTUnwrap(StubAuthServer.calls.first)
        XCTAssertEqual(call.url?.absoluteString, "https://api.test/panda/polish")
        XCTAssertEqual(call.headers["Authorization"], "Bearer user-token")
        XCTAssertEqual(call.body["temperature"] as? Double, 0.3)
        XCTAssertEqual((call.body["messages"] as? [[String: String]])?.first?["content"], "hi")
        // The server picks the model; the app sends no model and no provider key.
        XCTAssertNil(call.body["model"])
        // Meeting notes and chat keep the model's thinking.
        XCTAssertNil(call.body["reasoning"])
    }

    func testDictationPolishSendsTheSystemPrompt() async throws {
        let options = LLMProcessingOptions(codeMix: nil, fixSpelling: true, fixGrammar: false,
                                           targetLanguage: nil, customPrompt: nil)
        _ = try await llm.processText("teh text", options: options)
        let messages = try XCTUnwrap(StubAuthServer.calls.first?.body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages.last?["content"], "teh text")
        // Dictation asks for no thinking: it cost ~2.5 s of a ~3.4 s clean-up on production.
        XCTAssertEqual(StubAuthServer.calls.first?.body["reasoning"] as? Bool, false)
    }

    func testNoStepsMeansNoCall() async throws {
        let options = LLMProcessingOptions(codeMix: nil, fixSpelling: false, fixGrammar: false,
                                           targetLanguage: nil, customPrompt: nil)
        let text = try await llm.processText("as said", options: options)
        XCTAssertEqual(text, "as said")
        XCTAssertTrue(StubAuthServer.calls.isEmpty)
    }

    func testSignedOut() async {
        let signedOut = LLMService(backend: PandaBackend(baseURL: URL(string: "https://api.test")!),
                                   session: StubAuthServer.session())
        do {
            _ = try await signedOut.chat(messages: [["role": "user", "content": "hi"]])
            XCTFail("expected signedOut")
        } catch let error as APIError {
            XCTAssertEqual(error, .signedOut)
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertTrue(StubAuthServer.calls.isEmpty)
    }

    func testASessionThatEndedTellsTheUserToSignIn() {
        XCTAssertEqual(APIError.http(status: 401, body: nil).userMessage,
                       "Your AgentPanda session ended (401). Please sign in again.")
    }

    /// A used-up daily cap is a 429 with Retry-After; a moment's rate limit is a 429 without it.
    func testADailyLimitIsTellableFromARateLimit() {
        func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: status, httpVersion: nil, headerFields: headers)!
        }
        XCTAssertTrue(PandaBackend.isDailyLimit(response(429, ["Retry-After": "3600"])))
        XCTAssertFalse(PandaBackend.isDailyLimit(response(429)))
        XCTAssertFalse(PandaBackend.isDailyLimit(response(503, ["Retry-After": "60"])))
        XCTAssertFalse(PandaBackend.isDailyLimit(nil))
        XCTAssertTrue(APIError.http(status: 429, body: #"{"error":"daily limit reached"}"#).userMessage.contains("used up"))
        XCTAssertTrue(APIError.http(status: 429, body: #"{"error":"too many requests"}"#).userMessage.contains("Try again in a moment"))
    }
}
