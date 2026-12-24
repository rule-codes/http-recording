public import Cardinal
public import File_System
public import HTTP
public import IETF_RFC_9110

extension HTTP.Recording {
    public struct Entry: Sendable, Hashable {
        public let method: IETF.RFC.`9110`.Method
        public let target: IETF.RFC.`9110`.Target
        public let status: IETF.RFC.`9110`.Status
        public let type: IETF.RFC.`9110`.Field.Value?
        public let size: Cardinal
        public let file: File.Path.Component

        public init(
            method: IETF.RFC.`9110`.Method,
            target: IETF.RFC.`9110`.Target,
            status: IETF.RFC.`9110`.Status,
            type: IETF.RFC.`9110`.Field.Value?,
            size: Cardinal,
            file: File.Path.Component
        ) {
            self.method = method
            self.target = target
            self.status = status
            self.type = type
            self.size = size
            self.file = file
        }
    }
}

extension HTTP.Recording.Entry {
    init(_ exchange: HTTP.Exchange, file: File.Path.Component) {
        self.init(
            method: exchange.request.method,
            target: exchange.request.target,
            status: exchange.response.status,
            type: exchange.response.headers[.contentType].first,
            size: Cardinal(UInt(exchange.response.content?.count ?? 0)),
            file: file
        )
    }

    init?(line: Swift.String) {
        let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(Swift.String.init)
        guard cells.count == 6, let status = Swift.Int(cells[0]), let size = Swift.UInt(cells[2]) else { return nil }
        let target: IETF.RFC.`9110`.Target
        let file: File.Path.Component
        do throws(IETF.RFC.`9110`.Target.Error) {
            target = try IETF.RFC.`9110`.Target(cells[4])
        } catch {
            return nil
        }
        do throws(File.Path.Component.Error) {
            file = try File.Path.Component(cells[5])
        } catch {
            return nil
        }
        guard let method = IETF.RFC.`9110`.Method(rawValue: cells[3]) else { return nil }
        self.init(
            method: method,
            target: target,
            status: IETF.RFC.`9110`.Status(status),
            type: cells[1].isEmpty ? nil : IETF.RFC.`9110`.Field.Value(unchecked: cells[1]),
            size: Cardinal(size),
            file: file
        )
    }

    var line: Swift.String {
        let type = Self.cell(type?.description ?? "")
        let target = Self.cell(Self.reference(target))
        return "\(status.code)\t\(type)\t\(size)\t\(method)\t\(target)\t\(file)\n"
    }

    static func reference(_ target: IETF.RFC.`9110`.Target) -> Swift.String {
        target.reference ?? "*"
    }

    static func cell(_ text: Swift.String) -> Swift.String {
        guard text.utf8.contains(where: { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) else { return text }
        return Swift.String(text.map { $0 == "\t" || $0 == "\n" || $0 == "\r" ? " " : $0 })
    }
}
