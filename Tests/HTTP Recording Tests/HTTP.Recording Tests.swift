import Byte
import Cardinal
import File_System
import HTTP
import HTTP_Client
import HTTP_Exchange
import HTTP_Recording
import IETF_RFC_9110
import Standard_Library_Extensions_Test_Support
import Synchronization
import Testing

extension HTTP.Recording {
    @Suite(.hang) struct Test {}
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

extension HTTP.Recording.Test {
    static func exchange(_ target: Swift.String, method: IETF.RFC.`9110`.Method = .get, status: Int = 200) -> HTTP.Exchange {
        HTTP.Exchange(
            request: IETF.RFC.`9110`.Message.Request(method: method, target: IETF.RFC.`9110`.Target(unchecked: target)),
            response: IETF.RFC.`9110`.Message.Response(status: IETF.RFC.`9110`.Status(status))
        )
    }

    static func answers(_ recording: HTTP.Recording) throws -> File.Directory {
        recording.directory.subdirectory(try File.Path.Component("answers"))
    }

    static func manifest(_ recording: HTTP.Recording) throws -> File {
        recording.directory[try File.Path.Component("manifest.tsv")]
    }

    @Test func `the last kept try answers a request, and a recording without a manifest lists nothing`() throws {
        let recording = try Self.recording()
        #expect(try recording.entries().isEmpty)
        #expect(try recording.exchange(for: Self.request("/a")) == nil)
        try recording.keep(Self.exchange("/a", status: 500))
        try recording.keep(Self.exchange("/a", status: 201))
        #expect(try recording.exchange(for: Self.request("/a"))?.response.status.code == 201)
        #expect(try recording.tries(of: Self.request("/a")) == Cardinal(2))
    }

    @Test func `the manifest is a line of six cells for each try: status, type, size, method, target and file`() throws {
        let recording = try Self.recording()
        try recording.keep(Self.exchange("/a?b=c", method: .post, status: 202))
        let file = try #require(try recording.entries().first).file
        let written = try Self.manifest(recording).read.bytes()
        #expect(Swift.String(decoding: written.map(\.bitPattern), as: UTF8.self) == "202\t\t0\tPOST\t/a?b=c\t\(file)\n")
        #expect("\(file)".hasSuffix(".1"))
    }

    @Test(arguments: [
        "", "200\t\t0\tGET\t/a", "200\t\t0\tGET\t/a\tb.1\tc", "x\t\t0\tGET\t/a\tb.1", "200\t\t-1\tGET\t/a\tb.1", "200\t\t0\tG T\t/a\tb.1",
        "200\t\t0\tGET\t\tb.1", "200\t\t0\tGET\t/a\t",
    ])
    func `a line of the manifest that states no entry is left out, and the others are read`(line: Swift.String) throws {
        let recording = try Self.recording()
        try recording.keep(Self.exchange("/a"))
        try Self.manifest(recording).write.append(line + "\n")
        try recording.keep(Self.exchange("/b"))
        #expect(try recording.entries().map(\.target.reference) == ["/a", "/b"])
    }

    @Test func `an answer that is no response is damaged, and both clients say the exchange was interrupted`() async throws {
        let recording = try Self.recording()
        try recording.keep(Self.exchange("/a"))
        let file = try #require(try recording.entries().first).file
        try Self.answers(recording)[file].write.atomic("no response")
        #expect(throws: HTTP.Recording.Error.damaged) { try recording.exchange(for: Self.request("/a")) }
        let sent = Sent()
        let client = recording.keeping(try Self.site(sent))
        await #expect(throws: HTTP.Client.Error.interrupted) { try await client.send(Self.request("/a")) }
        await #expect(throws: HTTP.Client.Error.interrupted) { try await recording.answering.send(Self.request("/a")) }
        #expect(sent.targets.withLock { $0.isEmpty })
    }

    @Test func `an answer or a manifest that is a directory cannot be read`() throws {
        let recording = try Self.recording()
        try recording.keep(Self.exchange("/a"))
        let name = "\(try #require(try recording.entries().first).file)".replacing(".1", with: ".2")
        try Self.answers(recording).subdirectory(try File.Path.Component(name)).create.recursive()
        #expect(throws: HTTP.Recording.Error.read) { try recording.exchange(for: Self.request("/a")) }
        let other = try Self.recording()
        try other.directory.subdirectory(try File.Path.Component("manifest.tsv")).create.recursive()
        #expect(throws: HTTP.Recording.Error.read) { try other.entries() }
        #expect(throws: HTTP.Recording.Error.write) { try other.keep(Self.exchange("/a")) }
    }

    @Test func `a recording whose folder of answers leads nowhere cannot make it, and a keeping client says so`() async throws {
        let recording = try Self.recording()
        try recording.directory.create.recursive()
        let nowhere = try File.Path.Temporary.unique(prefix: "http-recording-")
        try File.System.Link.Symbolic.create(at: Self.answers(recording).path, pointingTo: nowhere)
        #expect(throws: HTTP.Recording.Error.directory) { try recording.keep(Self.exchange("/a")) }
        await #expect(throws: HTTP.Client.Error.interrupted) {
            try await recording.keeping(try Self.site(Sent())).send(Self.request("/a"))
        }
    }

    @Test(arguments: ["a\tb", "a\nb", "a\rb"])
    func `a tab or a line break in a content type is listed as a space`(type: Swift.String) throws {
        #expect(try Self.listed(type) == ["a b"])
    }

    @Test func `both halves of a line break of two characters are listed as spaces, so the line stays one`() throws {
        #expect(try Self.listed("a\r\nb") == ["a  b"])
    }

    static func listed(_ type: Swift.String) throws -> [Swift.String?] {
        let recording = try Self.recording()
        let field = IETF.RFC.`9110`.Field(name: .contentType, value: IETF.RFC.`9110`.Field.Value(unchecked: type))
        try recording.keep(
            HTTP.Exchange(
                request: Self.request("/a"),
                response: IETF.RFC.`9110`.Message.Response(status: IETF.RFC.`9110`.Status(200), headers: IETF.RFC.`9110`.Message.Headers([field]))
            )
        )
        return try recording.entries().map { $0.type?.description }
    }

    @Test func `an answer is kept under the SHA-256 of its method, a space and its target, and the number of its try`() throws {
        let recording = try Self.recording()
        try recording.keep(Self.exchange("/a"))
        try recording.keep(Self.exchange("/a"))
        let key = "f302dfbc31f97b899dc2601c904bbc09c2741de815604d41b03593e91cb7017d"
        #expect(try recording.entries().map { "\($0.file)" } == [key + ".1", key + ".2"])
        #expect(try recording.exchange(for: Self.exchange("/a", method: .post).request) == nil)
    }

    @Test func `a recording whose folder of answers leads to itself can neither count nor read its tries`() throws {
        let recording = try Self.recording()
        try recording.directory.create.recursive()
        let answers = try Self.answers(recording).path
        try File.System.Link.Symbolic.create(at: answers, pointingTo: answers)
        #expect(throws: HTTP.Recording.Error.read) { try recording.tries(of: Self.request("/a")) }
        #expect(throws: HTTP.Recording.Error.read) { try recording.exchange(for: Self.request("/a")) }
    }

    #if os(Linux)
        @Test func `an answer that cannot be written is not listed`() throws {
            let recording = try Self.recording()
            try recording.directory.create.recursive()
            try File.System.Link.Symbolic.create(at: Self.answers(recording).path, pointingTo: File.Path("/proc/self"))
            #expect(throws: HTTP.Recording.Error.write) { try recording.keep(Self.exchange("/a")) }
            #expect(try recording.entries().isEmpty)
        }
    #endif
}
