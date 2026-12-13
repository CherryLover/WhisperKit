@testable import AXMacUI
import XCTest

final class UploaderTests: XCTestCase {
    private let job = Uploader.Job(source: .recording, text: "你好", language: "zh", duration: 2,
                                   samples: [Float](repeating: 0.25, count: 32_000))

    func testTextPayloadMatchesLegacyWireFormat() throws {
        let now = Date(timeIntervalSince1970: 0)
        let request = Uploader.textRequest(job, now: now)
        XCTAssertEqual(request.contentType, "application/json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: String])
        XCTAssertEqual(json, [
            "text": "你好",
            "source": "recording",
            "language": "zh",
            "duration": "2.00",
            "createdAt": "1970-01-01T00:00:00Z",
        ])
    }

    func testAudioMultipartHasLegacyFieldsAndWav() throws {
        let request = Uploader.audioRequest(job, now: Date(timeIntervalSince1970: 7), boundary: "B")
        XCTAssertEqual(request.contentType, "multipart/form-data; boundary=B")
        let body = request.body
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"source\"\r\n\r\nrecording\r\n"))
        XCTAssertTrue(text.contains("name=\"audio_file\"; filename=\"whisperax-recording-7.wav\"\r\nContent-Type: audio/wav"))
        XCTAssertTrue(text.hasSuffix("\r\n--B--\r\n"))

        let wav = Wav.encode(job.samples)
        XCTAssertNotNil(body.range(of: wav))
        XCTAssertEqual(wav.count, 44 + 32_000 * 2)
        XCTAssertEqual(wav.subdata(in: 24..<28), Data([0x80, 0x3E, 0, 0]))   // 16000 Hz
    }

    func testEndpointParsing() {
        XCTAssertNil(Uploader.endpoint(false, "https://a.b"))
        XCTAssertNil(Uploader.endpoint(true, "   "))
        XCTAssertNil(Uploader.endpoint(true, "no-scheme"))
        XCTAssertEqual(Uploader.endpoint(true, " https://a.b/x \n"), URL(string: "https://a.b/x"))
    }

    func testEndpointsReadLegacyKeys() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "axtests-\(UUID().uuidString)"))
        defaults.set(true, forKey: "enableTextUpload")
        defaults.set("https://t.example", forKey: "textUploadURL")
        defaults.set(false, forKey: "enableAudioUpload")
        defaults.set("https://a.example", forKey: "audioUploadURL")
        let endpoints = Uploader.Endpoints.current(defaults)
        XCTAssertEqual(endpoints.text, URL(string: "https://t.example"))
        XCTAssertNil(endpoints.audio)
    }

    /// 不保留原始音频后重试：音频通道明确失败、不发请求；文本仍按记录时长上传。
    func testAudioChannelWithoutSamplesFailsExplicitly() async throws {
        let noAudio = Uploader.Job(source: .file, text: "hi", language: "en", duration: 9, samples: [])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Uploader.textRequest(noAudio).body) as? [String: String])
        XCTAssertEqual(json["duration"], "9.00")
        let report = await Uploader.run(noAudio, to: .init(text: nil, audio: URL(string: "https://unreachable.invalid")))
        XCTAssertEqual(report?.channels, [Uploader.audioNotKept])
        XCTAssertEqual(report?.failed, true)
    }

    func testRunWithNoChannelsReturnsNil() async {
        let report = await Uploader.run(job, to: .init(text: nil, audio: nil))
        XCTAssertNil(report)
    }
}
