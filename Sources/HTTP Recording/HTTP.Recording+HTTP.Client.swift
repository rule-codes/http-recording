public import Byte
public import HTTP
public import HTTP_Client
public import IETF_RFC_9110

extension HTTP.Recording {
    public func keeping(
        _ client: HTTP.Client,
        tries: Swift.Int = 1,
        accepting accept:
            @escaping @Sendable (
                IETF.RFC.`9110`.Message.Request<[Byte]>,
                IETF.RFC.`9110`.Message.Response<[Byte]>
            ) -> Swift.Bool = { _, _ in true }
    ) -> HTTP.Client {
        HTTP.Client { [self] request throws(HTTP.Client.Error) in
            let kept: IETF.RFC.`9110`.Message.Response<[Byte]>?
            var count: Swift.Int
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
                count += 1
                if accept(request, response) || count >= tries { return response }
            }
        }
    }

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
