@testable import AXGemini
import AXEngine
import XCTest

/// 真实错误体 / 状态码 / 关闭原因 → CloudError；价格计算。
final class ErrorTests: XCTestCase {
    private func map(_ status: Int, _ body: String, retryAfter: String? = nil) -> CloudError {
        GeminiErrors.map(status: status, body: Data(body.utf8), retryAfter: retryAfter)
    }

    func testRealErrorBodies() {
        XCTAssertEqual(map(402, Fixtures.paymentRequired), .paymentRequired)
        XCTAssertEqual(map(400, Fixtures.invalidKey), .invalidKey)
        XCTAssertEqual(map(404, Fixtures.modelNotFound), .modelUnavailable)
        XCTAssertEqual(map(400, Fixtures.region), .regionUnavailable)
        XCTAssertEqual(map(429, Fixtures.rateLimited), .rateLimited(retryAfter: 40))
        XCTAssertEqual(map(429, "{}", retryAfter: "7"), .rateLimited(retryAfter: 7))
    }

    func testStatusFallbacks() {
        XCTAssertEqual(map(503, ""), .server(status: 503))
        XCTAssertEqual(map(401, ""), .invalidKey)
        XCTAssertEqual(map(403, #"{"error":{"code":403,"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}"#), .serviceDisabled)
        XCTAssertEqual(map(400, #"{"error":{"code":"invalid_request","message":"bad"}}"#), .rejected(status: 400, code: "invalid_request"))
    }

    func testRetryableAndAccountProblems() {
        XCTAssertTrue(CloudError.rateLimited(retryAfter: nil).isRetryable)
        XCTAssertTrue(CloudError.server(status: 500).isRetryable)
        XCTAssertFalse(CloudError.invalidKey.isRetryable)
        XCTAssertTrue(CloudError.paymentRequired.isAccountProblem)
        XCTAssertFalse(CloudError.network.isAccountProblem)
    }

    /// 2026-12-13 实测：额度耗尽时 Live WebSocket 以 1011 关闭，原因文字同 HTTP。
    func testWebSocketCloseReason() {
        XCTAssertEqual(GeminiErrors.map(closeCode: 1011, reason: "Your prepayment credits are depleted. Please go to AI Studio"),
                       .paymentRequired)
        XCTAssertEqual(GeminiErrors.map(closeCode: 1008, reason: "Session closed due to client inactivity"),
                       .disconnected(code: 1008))
    }

    func testURLErrors() {
        XCTAssertEqual(GeminiErrors.map(URLError(.timedOut)) as? CloudError, .timeout)
        XCTAssertEqual(GeminiErrors.map(URLError(.notConnectedToInternet)) as? CloudError, .network)
        XCTAssertTrue(GeminiErrors.map(URLError(.cancelled)) is CancellationError)
    }

    // ─── 价格 ──────────────────────────────────────────────────────

    func testPricing() {
        let batch = GeminiCatalog.pricing.batch
        XCTAssertEqual(batch.cost(input: 1_000_000, output: 0), 1.25, accuracy: 1e-9)
        XCTAssertEqual(batch.cost(input: 0, output: 1_000_000), 7.50, accuracy: 1e-9)
        // 官方口径：Transcribe 1 ≈ $0.19/小时，Live 1 ≈ $0.38/小时
        XCTAssertEqual(batch.perHour, 0.19, accuracy: 0.005)
        XCTAssertEqual(GeminiCatalog.pricing.live!.perHour, 0.38, accuracy: 0.005)
        let t = TokenRate.estimatedTokens(seconds: 60)
        XCTAssertEqual(t.input, 1500)
        XCTAssertEqual(t.output, 175)
    }

    func testUsageEventMake() {
        let ctx = UsageContext(source: .file, recordID: UUID())
        let ok = UsageEvent.make(model: "m", kind: .batch, context: ctx, seconds: 60, rate: GeminiCatalog.pricing.batch,
                                 tokens: nil, error: nil, billed: true, latency: 1)
        XCTAssertTrue(ok.estimated)
        XCTAssertEqual(ok.inputTokens, 1500)
        XCTAssertEqual(ok.costUSD, (1500 * 1.25 + 175 * 7.5) / 1e6, accuracy: 1e-12)
        XCTAssertEqual(ok.recordID, ctx.recordID)
        let failed = UsageEvent.make(model: "m", kind: .batch, context: ctx, seconds: 60, rate: GeminiCatalog.pricing.batch,
                                     tokens: nil, error: .invalidKey, billed: false, latency: 1)
        XCTAssertEqual(failed.costUSD, 0)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.errorCode, "API_KEY_INVALID")
        XCTAssertFalse(failed.billed)
    }
}
