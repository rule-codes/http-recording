public import HTTP

extension HTTP.Recording {
    public enum Error: Swift.Error, Sendable, Equatable {
        case directory
        case read
        case write
        case damaged
    }
}
