import Byte
import Cardinal
import File_System
import HTTP
import HTTP_Client
import HTTP_Exchange
import HTTP_Recording
import IETF_RFC_9110
import Synchronization
import Testing

extension HTTP.Recording {
    @Suite(.timeLimit(.minutes(1))) struct Test {}
}

extension HTTP.Recording.Test {
    static func recording() throws -> HTTP.Recording {
        HTTP.Recording(File.Directory(try File.Path.Temporary.unique(prefix: "http-recording-")))
    }

    static func request(_ target: Swift.String) -> IETF.RFC.`9110`.Message.Request<[Byte]> {
        IETF.RFC.`9110`.Message.Request(method: .get, target: IETF.RFC.`9110`.Target(unchecked: target))
    }

    static func text(_ response: IETF.RFC.`9110`.Message.Response<[Byte]>) -> Swift.String? {
        response.content.map { Swift.String(decoding: $0.map(\.bitPattern), as: UTF8.self) }
    }

    final class Sent: Sendable {
        // SAFETY: a Mutex, not an actor: it guards only short appends and reads of this record, none across an await; no atomic holds a collection.
        let targets = Mutex<[Swift.String]>([])
    }

    static func site(_ sent: Sent, statuses: [Int] = []) throws -> HTTP.Client {
        let type = try IETF.RFC.`9110`.Field(name: "Content-Type", value: "text/plain")
        return .answered { request in
            let count = sent.targets.withLock { sent in
                sent.append(request.target.reference ?? "/")
                return sent.count
            }
            let status = count <= statuses.count ? statuses[count - 1] : 200
            return IETF.RFC.`9110`.Message.Response(
                status: IETF.RFC.`9110`.Status(status),
                headers: IETF.RFC.`9110`.Message.Headers([type]),
                content: Array("answer \(count)".utf8).map(Byte.init(bitPattern:))
            )
        }
    }

    @Test func `a keeping client sends each request once and answers again from the recording`() async throws {
        let recording = try Self.recording()
        let sent = Sent()
        let client = recording.keeping(try Self.site(sent))
        let first = try await client.send(Self.request("/a?page=2"))
        let again = try await client.send(Self.request("/a?page=2"))
        #expect(Self.text(first) == "answer 1")
        #expect(Self.text(again) == "answer 1")
        #expect(sent.targets.withLock { $0 } == ["/a?page=2"])
        let replayed = try await recording.answering.send(Self.request("/a?page=2"))
        #expect(Self.text(replayed) == "answer 1")
        #expect(replayed.headers[.contentType].map(\.description) == ["text/plain"])
    }

    @Test func `an answering client throws unreachable for a request the recording does not hold`() async throws {
        let recording = try Self.recording()
        await #expect(throws: HTTP.Client.Error.unreachable) {
            try await recording.answering.send(Self.request("/missing"))
        }
    }

    @Test func `an answer that is not accepted is sent again up to the tries, and the manifest lists every try`() async throws {
        let recording = try Self.recording()
        let sent = Sent()
        let client = recording.keeping(try Self.site(sent, statuses: [503, 503, 200]), tries: 2) { _, response in
            response.status.code == 200
        }
        let response = try await client.send(Self.request("/b"))
        #expect(response.status.code == 503)
        #expect(sent.targets.withLock { $0.count } == 2)
        let resumed = try await client.send(Self.request("/b"))
        #expect(resumed.status.code == 503)
        #expect(sent.targets.withLock { $0.count } == 2)
        let entries = try recording.entries()
        #expect(entries.map(\.status.code) == [503, 503])
        #expect(entries.map(\.target.reference) == ["/b", "/b"])
        #expect(entries.map { $0.type?.description } == ["text/plain", "text/plain"])
        #expect(entries.map(\.size) == [Cardinal(8), Cardinal(8)])
    }

    @Test func `a keeping client resumed later sends only what the recording lacks`() async throws {
        let recording = try Self.recording()
        let sent = Sent()
        _ = try await recording.keeping(try Self.site(sent)).send(Self.request("/one"))
        let later = recording.keeping(try Self.site(sent))
        _ = try await later.send(Self.request("/one"))
        _ = try await later.send(Self.request("/two"))
        #expect(sent.targets.withLock { $0 } == ["/one", "/two"])
        #expect(try recording.entries().count == 2)
    }

    @Test func `a request for the whole server with an empty answer of no type is listed as it was sent`() async throws {
        let recording = try Self.recording()
        let request = IETF.RFC.`9110`.Message.Request<[Byte]>(method: .options, target: .asterisk)
        let client = recording.keeping(.answered { _ in IETF.RFC.`9110`.Message.Response(status: IETF.RFC.`9110`.Status(204)) })
        _ = try await client.send(request)
        let entry = try #require(try recording.entries().first)
        #expect(entry.target == .asterisk)
        #expect(entry.type == nil)
        #expect(entry.size == .zero)
        let root = IETF.RFC.`9110`.Message.Request<[Byte]>(method: .options, target: IETF.RFC.`9110`.Target(unchecked: "/"))
        #expect(try recording.tries(of: request) == .one)
        #expect(try recording.tries(of: root) == .zero)
    }

    @Test func `a tab in a content type is listed as a space, so the line keeps its cells`() async throws {
        let recording = try Self.recording()
        let type = try IETF.RFC.`9110`.Field(name: "Content-Type", value: "text/plain;\tcharset=utf-8")
        let client = recording.keeping(
            .answered { _ in
                IETF.RFC.`9110`.Message.Response(
                    status: IETF.RFC.`9110`.Status(200),
                    headers: IETF.RFC.`9110`.Message.Headers([type])
                )
            }
        )
        _ = try await client.send(Self.request("/c"))
        #expect(try recording.entries().map { $0.type?.description } == ["text/plain; charset=utf-8"])
    }
}
