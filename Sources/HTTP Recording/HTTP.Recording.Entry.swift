import Byte
public import Cardinal
public import File_System
public import HTTP
import HTTP_Exchange
public import IETF_RFC_9110
internal import Product_Macro

extension HTTP.Recording {
    @Memberwise
    public struct Entry: Sendable, Hashable {
        public let method: IETF.RFC.`9110`.Method
        public let target: IETF.RFC.`9110`.Target
        public let status: IETF.RFC.`9110`.Status
        public let type: IETF.RFC.`9110`.Field.Value?
        public let size: Cardinal
        public let file: File.Path.Component
    }
}

extension HTTP.Recording.Entry {
    init(_ exchange: HTTP.Exchange, file: File.Path.Component) {
        self.init(
            method: exchange.request.method,
            target: exchange.request.target,
            status: exchange.response.status,
            type: exchange.response.headers[.contentType].first,
            size: Cardinal(UInt(bitPattern: exchange.response.content?.count ?? 0)),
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

    var line: [Byte] {
        var line: [Byte] = []
        line.reserveCapacity(256)
        Self.append(status.code.description, before: 0x09, to: &line)
        Self.append(type?.description ?? "", before: 0x09, to: &line)
        Self.append(size.description, before: 0x09, to: &line)
        Self.append(method.description, before: 0x09, to: &line)
        Self.append(Self.reference(target), before: 0x09, to: &line)
        Self.append(file.description, before: 0x0A, to: &line)
        return line
    }

    static func reference(_ target: IETF.RFC.`9110`.Target) -> Swift.String {
        target.reference ?? "*"
    }

    static func append(_ cell: Swift.String, before end: UInt8, to line: inout [Byte]) {
        for byte in cell.utf8 {
            switch byte {
            case 0x09, 0x0A, 0x0D: line.append(Byte(bitPattern: 0x20))
            default: line.append(Byte(bitPattern: byte))
            }
        }
        line.append(Byte(bitPattern: end))
    }
}
