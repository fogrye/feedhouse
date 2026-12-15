import Foundation
import XCTest
@testable import FeedHouseCore

@MainActor
final class MegaphoneResolverTests: XCTestCase {
    private let enclosure = URL(string: "https://traffic.megaphone.fm/ep.mp3")!
    private let sessionURL = "https://dcs.megaphone.fm/ep.mp3?key=k&session_id=s"

    func testRecordedChainsResolveWithHeadRequestsOnly() async throws {
        for name in MegaphoneFixture.names {
            let fixture = try MegaphoneFixture.load(name)
            let hops = fixture.chain
            let next = Dictionary(uniqueKeysWithValues: hops.indices.dropLast().map { (hops[$0].url, hops[$0 + 1].url) })
            try await withRoute({ request in
                let url = request.url!.absoluteString
                if let target = next[url] {
                    return .response(302, "", headers: ["Location": target])
                }
                return .response(200, "", headers: [
                    "Content-Length": "\(fixture.contentLength)",
                    "x-megaphone-payload-2": fixture.payload,
                ])
            }) { route in
                let session = await MegaphoneResolver(session: route.session)
                    .resolve(URL(string: fixture.enclosureURL)!)
                XCTAssertEqual(session?.sessionURL.absoluteString, fixture.finalURL, name)
                XCTAssertEqual(session?.map.spans.map { [$0.start, $0.end] }, fixture.expected.spans, name)
                XCTAssertEqual(session?.map.adFreeSize, fixture.expected.episodeBytes, name)
                let requests = await StubURLProtocol.requests(for: route.token)
                XCTAssertEqual(requests.count, hops.count, name)
                XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "HEAD" }, name)
            }
        }
    }

    func testFallsBackToARangeRequestWhenHeadLacksTheHeader() async throws {
        let total = 3850
        try await withRoute({ [sessionURL] request in
            if request.url!.absoluteString == "https://traffic.megaphone.fm/ep.mp3" {
                return .response(302, "", headers: ["Location": sessionURL])
            }
            if request.httpMethod == "HEAD" { return .response(200, "") }
            return .response(206, "x", headers: [
                "Content-Range": "bytes 0-0/\(total)",
                "x-megaphone-payload-2": megaphoneSyntheticHeader,
            ])
        }) { route in
            let session = await MegaphoneResolver(session: route.session).resolve(enclosure)
            XCTAssertEqual(session?.sessionURL.absoluteString, sessionURL)
            XCTAssertEqual(session?.map.adFreeSize, 3100)
        }
    }

    func testFailuresResolveToNil() async throws {
        func run(
            header: String?,
            hostURL: URL? = nil,
            lengthHeader: String? = "3850",
            ranged: StubURLProtocol.Response = .response(200, "")
        ) async throws -> MegaphoneSession? {
            try await withRoute({ [sessionURL] request in
                if request.url!.absoluteString == "https://traffic.megaphone.fm/ep.mp3" {
                    return .response(302, "", headers: ["Location": sessionURL])
                }
                if request.httpMethod == "GET" { return ranged }
                var headers: [String: String] = [:]
                if let header { headers["x-megaphone-payload-2"] = header }
                if let lengthHeader { headers["Content-Length"] = lengthHeader }
                return .response(200, "", headers: headers)
            }) { route in
                await MegaphoneResolver(session: route.session).resolve(hostURL ?? enclosure)
            }
        }
        let missing = try await run(header: nil)
        XCTAssertNil(missing)
        let junk = try await run(header: "junk")
        XCTAssertNil(junk)
        // Slots cover everything except the ID3 tag: no episode bytes.
        let noAudio = try await run(header: "a#3849#pre#1#100###@g#8000#100")
        XCTAssertNil(noAudio)
        // The range fallback must answer 206.
        let notPartial = try await run(header: nil, ranged: .response(200, "x", headers: [
            "x-megaphone-payload-2": megaphoneSyntheticHeader, "Content-Range": "bytes 0-0/3850",
        ]))
        XCTAssertNil(notPartial)
    }

    func testAChainThatNeverReachesMegaphoneResolvesToNil() async throws {
        try await withRoute({ _ in
            .response(200, "", headers: ["Content-Length": "10", "x-megaphone-payload-2": megaphoneSyntheticHeader])
        }) { route in
            let session = await MegaphoneResolver(session: route.session)
                .resolve(URL(string: "https://cdn.example.com/ep.mp3")!)
            XCTAssertNil(session)
        }
    }

    func testAnEndlessRedirectChainStopsAfterTwelveHops() async throws {
        try await withRoute({ _ in
            .response(302, "", headers: ["Location": "https://traffic.megaphone.fm/loop.mp3"])
        }) { route in
            let session = await MegaphoneResolver(session: route.session).resolve(enclosure)
            XCTAssertNil(session)
            let requests = await StubURLProtocol.requests(for: route.token)
            XCTAssertEqual(requests.count, 12)
        }
    }

    func testMightBeMegaphone() throws {
        for name in MegaphoneFixture.names {
            let fixture = try MegaphoneFixture.load(name)
            XCTAssertTrue(MegaphoneResolver.mightBeMegaphone(URL(string: fixture.enclosureURL)!), name)
        }
        XCTAssertFalse(MegaphoneResolver.mightBeMegaphone(URL(string: "https://cdn.example.com/ep.mp3")!))
    }
}
