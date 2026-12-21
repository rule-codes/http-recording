public import Byte
public import File_System
public import HTTP
import HTTP_Client
public import IETF_RFC_9110
import NIST_FIPS_180_4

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
        let tries = try tries(of: key)
        guard tries > 0 else { return nil }
        let file = try answers()[try Self.name(key, try: tries)]
        let bytes: [Byte]
        do throws(File.System.Read.Full.Error) {
            bytes = try file.read.bytes()
        } catch {
            throw .read
        }
        do throws(HTTP.Client.Error) {
            return HTTP.Exchange(request: request, response: try HTTP.Client.Frame.response(bytes.map(\.bitPattern)))
        } catch {
            throw .damaged
        }
    }

    public func tries(of request: IETF.RFC.`9110`.Message.Request<[Byte]>) throws(Error) -> Swift.Int {
        try tries(of: Self.key(request))
    }

    public func keep(_ exchange: HTTP.Exchange) throws(Error) {
        let key = Self.key(exchange.request)
        let name = try Self.name(key, try: try tries(of: key) + 1)
        let answers = try answers()
        let manifest = try manifest()
        do throws(File.System.Create.Directory.Error) {
            try answers.create.recursive()
        } catch {
            throw .directory
        }
        let frame = HTTP.Client.Frame.response(exchange.response).map { Byte(bitPattern: $0) }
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
        let manifest = try manifest()
        let bytes: [Byte]?
        do throws(File.System.Read.Full.Error) {
            bytes = try manifest.read.existing()
        } catch {
            throw .read
        }
        guard let bytes else { return [] }
        return String(decoding: bytes.map(\.bitPattern), as: UTF8.self)
            .split(separator: "\n")
            .compactMap { Entry(line: Swift.String($0)) }
    }
}

extension HTTP.Recording {
    func answers() throws(Error) -> File.Directory {
        directory.subdirectory(try Self.component("answers"))
    }

    func manifest() throws(Error) -> File {
        directory[try Self.component("manifest.tsv")]
    }

    static func component(_ name: Swift.String) throws(Error) -> File.Path.Component {
        do throws(File.Path.Component.Error) {
            return try File.Path.Component(name)
        } catch {
            throw .directory
        }
    }

    static func key(_ request: IETF.RFC.`9110`.Message.Request<[Byte]>) -> Swift.String {
        let line = request.method.description + " " + (request.target.reference ?? "/")
        return NIST.FIPS.`180`.`4`.SHA256.digest(line.utf8.map { Byte(bitPattern: $0) }).hex
    }

    static func name(_ key: Swift.String, try number: Swift.Int) throws(Error) -> File.Path.Component {
        do throws(File.Path.Component.Error) {
            return try File.Path.Component(key + "." + Swift.String(number))
        } catch {
            throw .write
        }
    }

    func tries(of key: Swift.String) throws(Error) -> Swift.Int {
        let answers = try answers()
        var count = 0
        while true {
            let file = answers[try Self.name(key, try: count + 1)]
            let bytes: [Byte]?
            do throws(File.System.Read.Full.Error) {
                bytes = try file.read.existing()
            } catch {
                throw .read
            }
            guard bytes != nil else { return count }
            count += 1
        }
    }
}
