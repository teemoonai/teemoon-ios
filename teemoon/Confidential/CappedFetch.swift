//
//  CappedFetch.swift
//  teemoon
//
//  One compose file from GitHub, never more than the cap. The action log names the files, so neither the transfer
//  nor what is read may depend on the server honouring the Range header.
//

import Foundation

enum CappedFetch {
    enum Answer: Equatable, Sendable {
        /// The whole file, at or under the cap. `status` is 200 for a 206 whose Content-Range covers the file.
        case body(Data, status: Int)
        /// More than the cap: not read. Couldn't-check, never a mismatch.
        case tooLarge
        /// No answer, or a 206 that isn't the whole file and isn't over the cap either.
        case failed
    }

    /// The same, given up after `deadline` for the whole request: no answer in time is `.failed`.
    static func get(_ url: URL, session: URLSession, cap: Int, deadline: Duration, limits: HostLimits? = nil) async -> Answer {
        await withTaskGroup(of: Answer.self) { group in
            group.addTask { await get(url, session: session, cap: cap, timeoutInterval: Double(deadline.components.seconds) + 1, limits: limits) }
            group.addTask { try? await Task.sleep(for: deadline); return .failed }
            let first = await group.next() ?? .failed
            group.cancelAll()
            return first
        }
    }

    /// `limits`: a host that refused for its limit isn't asked, and that is `.failed`.
    /// Asks for one byte past the cap and stops reading there, whatever the server sends.
    static func get(_ url: URL, session: URLSession, cap: Int, timeoutInterval: TimeInterval? = nil,
                    limits: HostLimits? = nil) async -> Answer {
        guard limits?.mayAsk(url) != false else { return .failed }
        var request = URLRequest(url: url)
        if let timeoutInterval { request.timeoutInterval = timeoutInterval }
        request.setValue("bytes=0-\(cap)", forHTTPHeaderField: "Range")
        // Never compressed: GitHub's Content-Range counts the bytes it sends, and the check below counts the file's.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        limits?.heard(http, from: url)
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > cap { return .tooLarge }
            }
        } catch {
            return .failed
        }
        guard http.statusCode == 206 else { return .body(data, status: http.statusCode) }
        // A 206 is the file only when its Content-Range says these bytes are all of it: "bytes 0-(n-1)/n".
        let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        if !data.isEmpty, range == "bytes 0-\(data.count - 1)/\(data.count)" { return .body(data, status: 200) }
        if let total = range.split(separator: "/").last.flatMap({ Int($0) }), total > cap { return .tooLarge }
        return .failed
    }
}
