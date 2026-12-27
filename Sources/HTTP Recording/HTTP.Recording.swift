public import Byte
public import Cardinal
public import File_System
public import HTTP
public import HTTP_Client
public import HTTP_Exchange
public import IETF_RFC_9110
import NIST_FIPS_180

extension HTTP {
    public struct Recording: Sendable {
        public let directory: File.Directory

        public init(_ directory: File.Directory) {
            self.directory = directory
        }
    }
}

extension HTTP.Recording {
    public func exchange(
        for request: IETF.RFC.`9110`.Message.Request<[Byte]>
    ) throws(Error) -> HTTP.Exchange? {
        let key = Self.key(request)
        let answers = answers()
        let tries = try Self.tries(of: key, in: answers)
        guard tries > .zero else { return nil }
        let file = answers[try Self.name(key, try: tries)]
        let bytes: [Byte]
        do throws(File.System.Read.Full.Error) {
            bytes = try file.read.bytes()
        } catch {
            throw .read
        }
        do throws(HTTP.Message.Frame.Error) {
            return HTTP.Exchange(request: request, response: try HTTP.Message.Frame.response(bytes.map(\.bitPattern)))
        } catch {
            throw .damaged
        }
    }

    public func tries(of request: IETF.RFC.`9110`.Message.Request<[Byte]>) throws(Error) -> Cardinal {
        try Self.tries(of: Self.key(request), in: answers())
    }

    public func keep(_ exchange: HTTP.Exchange) throws(Error) {
        let key = Self.key(exchange.request)
        let answers = answers()
        let name = try Self.name(key, try: try Self.tries(of: key, in: answers).add.saturating(.one))
        let manifest = manifest()
        do throws(File.System.Create.Directory.Error) {
            try answers.create.recursive()
        } catch {
            throw .directory
        }
        let frame = HTTP.Message.Frame.response(exchange.response).map { Byte(bitPattern: $0) }
        do throws(File.System.Write.Atomic.Error) {
            try answers[name].write.atomic(frame.span, options: .init(durability: .dataOnly))
        } catch {
            throw .write
        }
        let entry = Entry(exchange, file: name)
        do throws(File.System.Write.Append.Error) {
            try manifest.write.append(entry.line)
        } catch {
            throw .write
        }
    }

    public func entries() throws(Error) -> [Entry] {
        let manifest = manifest()
        let bytes: [Byte]?
        do throws(File.System.Read.Full.Error) {
            bytes = try manifest.read.existing()
        } catch {
            throw .read
        }
        guard let bytes else { return [] }
        return Swift.String(decoding: bytes.map(\.bitPattern), as: UTF8.self)
            .split(separator: "\n")
            .compactMap { Entry(line: Swift.String($0)) }
    }
}

extension HTTP.Recording {
    static let answersName = File.Path.Component(unchecked: "answers")
    static let manifestName = File.Path.Component(unchecked: "manifest.tsv")

    func answers() -> File.Directory {
        directory.subdirectory(Self.answersName)
    }

    func manifest() -> File {
        directory[Self.manifestName]
    }

    static func key(_ request: IETF.RFC.`9110`.Message.Request<[Byte]>) -> Swift.String {
        let method = request.method.description
        let target = Entry.reference(request.target)
        var hasher = NIST.FIPS.`180`.SHA256.Hasher()
        hasher.update(method.utf8.span.bytes)
        hasher.update(" ".utf8.span.bytes)
        hasher.update(target.utf8.span.bytes)
        return hasher.finalize().hex
    }

    static func name(_ key: Swift.String, try number: Cardinal) throws(Error) -> File.Path.Component {
        do throws(File.Path.Component.Error) {
            return try File.Path.Component(key + "." + number.description)
        } catch {
            throw .write
        }
    }

    static func tries(of key: Swift.String, in answers: File.Directory) throws(Error) -> Cardinal {
        var count = Cardinal.zero
        while true {
            let file = answers[try name(key, try: count.add.saturating(.one))]
            let exists: Swift.Bool
            do {
                exists = try file.stat.existing() != nil
            } catch {
                throw .read
            }
            guard exists else { return count }
            count = count.add.saturating(.one)
        }
    }
}

extension HTTP.Recording {
    public func keeping(
        _ client: HTTP.Client,
        tries: Cardinal = 1,
        accepting accept:
            @escaping @Sendable (
                IETF.RFC.`9110`.Message.Request<[Byte]>,
                IETF.RFC.`9110`.Message.Response<[Byte]>
            ) -> Swift.Bool = { _, _ in true }
    ) -> HTTP.Client {
        HTTP.Client { [self] request throws(HTTP.Client.Error) in
            let kept: IETF.RFC.`9110`.Message.Response<[Byte]>?
            var count: Cardinal
            do throws(Error) {
                kept = try exchange(for: request)?.response
                count = try self.tries(of: request)
            } catch {
                throw .interrupted
            }
            if let kept, accept(request, kept) || count >= tries { return kept }
            while true {
                let response = try await client.send(request)
                do throws(Error) {
                    try keep(HTTP.Exchange(request: request, response: response))
                } catch {
                    throw .interrupted
                }
                count = count.add.saturating(.one)
                if accept(request, response) || count >= tries { return response }
            }
        }
    }
}

extension HTTP.Recording {
    public var answering: HTTP.Client {
        HTTP.Client { [self] request throws(HTTP.Client.Error) in
            let kept: IETF.RFC.`9110`.Message.Response<[Byte]>?
            do throws(Error) {
                kept = try exchange(for: request)?.response
            } catch {
                throw .interrupted
            }
            guard let kept else { throw .unreachable }
            return kept
        }
    }
}
