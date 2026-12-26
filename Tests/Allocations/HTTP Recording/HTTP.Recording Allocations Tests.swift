#if (os(macOS) || os(Linux)) && !DEBUG
    import Benchmark
    import Byte
    import File_System
    import HTTP
    import HTTP_Exchange
    import HTTP_Client
    import HTTP_Recording
    import IETF_RFC_9110
    import Testing

    extension Allocations {
        static func request(_ target: Swift.String) -> IETF.RFC.`9110`.Message.Request<[Byte]> {
            IETF.RFC.`9110`.Message.Request(method: .get, target: IETF.RFC.`9110`.Target(unchecked: target))
        }

        static func exchange(_ target: Swift.String) -> HTTP.Exchange {
            HTTP.Exchange(
                request: Self.request(target),
                response: IETF.RFC.`9110`.Message.Response(status: IETF.RFC.`9110`.Status(200))
            )
        }

        static func recording() throws -> HTTP.Recording {
            HTTP.Recording(File.Directory(try File.Path.Temporary.unique(prefix: "http-recording-")))
        }

        @Test
        func `HTTP.Recording reads of one kept try`() throws {
            let recording = try Self.recording()
            let request = Self.request("/a")
            try recording.keep(Self.exchange("/a"))
            // CEILING: The key, the paths the file system is asked with, the answer's bytes and the response parsed from them.
            Self.record("HTTP.Recording.exchange(for:)", expected: 16) {
                do { Benchmark.consume(try recording.exchange(for: request)) } catch {}
            }
            // CEILING: The key and the paths the file system is asked with.
            Self.record("HTTP.Recording.tries(of:)", expected: 8) {
                do { Benchmark.consume(try recording.tries(of: request)) } catch {}
            }
        }

        @Test
        func `HTTP.Recording.keep(_:) of a first try`() throws {
            let recording = try Self.recording()
            let exchanges = [Self.exchange("/a"), Self.exchange("/b")]
            var next = 0
            // CEILING: The key, the paths, the answer's frame and the manifest line that are written to disk.
            Self.record("HTTP.Recording.keep(_:)", expected: 18) {
                do {
                    try recording.keep(exchanges[next])
                } catch {}
                next += 1
            }
        }

        @Test
        func `HTTP.Recording clients hold what they answer with`() throws {
            let recording = try Self.recording()
            let client = recording.answering
            // CEILING: An `HTTP.Client` holds its send over the recording and a streaming send over that: two allocations.
            Self.record("HTTP.Recording.answering", expected: 2) {
                Benchmark.consume(recording.answering)
            }
            // CEILING: The send holds the recording and the client it sends over, and the streaming send holds that send: three allocations.
            Self.record("HTTP.Recording.keeping(_:tries:accepting:)", expected: 3) {
                Benchmark.consume(recording.keeping(client))
            }
        }
    }
#endif
