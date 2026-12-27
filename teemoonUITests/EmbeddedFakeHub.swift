//
//  EmbeddedFakeHub.swift
//  teemoonUITests
//
//  A stand-in model Hub inside the test runner, for a test that only needs a download to be under way: every path is one file of
//  zeros, sent slowly, with Range support (a resumed transfer asks for one). It never ends in a good model. The tests that kill
//  the app, or finish an install, keep tools/fake_hub.py: it outlives the runner and serves a real file.
//

import Foundation
import Network

final class EmbeddedFakeHub: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-hub", qos: .userInitiated)
    private let size: Int, bytesPerSecond: Int
    private(set) var port: UInt16 = 0
    var baseURL: String { "http://127.0.0.1:\(port)" }

    /// The defaults last about 150 s, as tools/run_download_uitests.sh's throttled Hub does.
    init(size: Int = 30 << 20, bytesPerSecond: Int = 200 << 10) throws {
        self.size = size
        self.bytesPerSecond = bytesPerSecond
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        listener.start(queue: queue)
        for _ in 0..<100 {
            if let bound = listener.port?.rawValue, bound != 0 { port = bound; break }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, _ so: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, _, error in
            guard let self, error == nil, let data else { return connection.cancel() }
            let all = so + data
            guard all.range(of: Data("\r\n\r\n".utf8)) != nil else { return self.receive(connection, all) }
            self.answer(connection, String(decoding: all, as: UTF8.self))
        }
    }

    private func answer(_ connection: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let asked = lines.first { $0.lowercased().hasPrefix("range: bytes=") }?.dropFirst("range: bytes=".count).split(separator: "-")
        let start = min(asked?.first.flatMap { Int($0) } ?? 0, size - 1)
        let last = min(asked.flatMap { $0.count > 1 ? Int($0[1]) : nil } ?? size - 1, size - 1)
        var response = "HTTP/1.1 \(asked == nil ? "200 OK" : "206 Partial Content")\r\nContent-Type: application/octet-stream\r\n"
            + "Accept-Ranges: bytes\r\nETag: \"fake-hub\"\r\nContent-Length: \(last - start + 1)\r\nConnection: close\r\n"
        if asked != nil { response += "Content-Range: bytes \(start)-\(last)/\(size)\r\n" }
        let isHead = lines.first?.hasPrefix("HEAD") == true
        connection.send(content: Data((response + "\r\n").utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !isHead else { return connection.cancel() }
            self.send(connection, left: last - start + 1)
        })
    }

    /// A quarter of a second's worth at a time.
    private func send(_ connection: NWConnection, left: Int) {
        guard left > 0 else { return connection.cancel() }
        let some = min(left, bytesPerSecond / 4)
        connection.send(content: Data(count: some), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return connection.cancel() }
            self.queue.asyncAfter(deadline: .now() + 0.25) { self.send(connection, left: left - some) }
        })
    }
}
