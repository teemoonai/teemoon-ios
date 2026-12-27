// Ported from nearai/inference-sdk go/retry.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum RetryDecision: Equatable, Sendable {
    case no
    case after(Duration)
    case backoff
}

let maxRetryDelay: Duration = .seconds(120)

func responseRetryDelay(status: Int, headers: HTTPHeaders, now: Date) -> RetryDecision {
    if status < 300 { return .no }
    let hint = headers["x-should-retry"]
    if hint == "false" || (hint != "true" && status != 408 && status != 409 && status != 429 && (status < 500 || status >= 600)) {
        return .no
    }
    for name in ["retry-after-ms", "retry-after"] {
        guard let raw = headers[name], !raw.isEmpty else { continue }
        guard let value = parseRetryNumber(raw) else {
            if name == "retry-after", let when = parseHTTPDate(raw) {
                let delay = nanosecondsUntil(when, from: now)
                return delay <= 120_000_000_000 ? .after(.nanoseconds(delay)) : .no
            }
            continue
        }
        if value.isNaN || value < 0 { continue }
        let unitNanos: Double = name == "retry-after-ms" ? 1_000_000 : 1_000_000_000
        if value > 120_000_000_000 / unitNanos { return .no }
        return .after(.nanoseconds(Int64(value * unitNanos)))
    }
    return .backoff
}

func serverRetryDelayBeyondCap(headers: HTTPHeaders, now: Date) -> Duration? {
    let day: Int64 = 86_400_000_000_000
    for name in ["retry-after-ms", "retry-after"] {
        guard let raw = headers[name], !raw.isEmpty else { continue }
        guard let value = parseRetryNumber(raw) else {
            if name == "retry-after", let when = parseHTTPDate(raw) {
                let delay = nanosecondsUntil(when, from: now)
                return delay > 120_000_000_000 ? .nanoseconds(min(delay, day)) : nil
            }
            continue
        }
        if value.isNaN || value < 0 { continue }
        let unitNanos: Double = name == "retry-after-ms" ? 1_000_000 : 1_000_000_000
        guard value > 120_000_000_000 / unitNanos else { return nil }
        return .nanoseconds(Int64(min(value * unitNanos, Double(day))))
    }
    return nil
}

private func nanosecondsUntil(_ when: HTTPDate.Instant, from now: Date) -> Int64 {
    let nowSeconds = now.timeIntervalSince1970
    let whole = nowSeconds.rounded(.down)
    // An unusable clock is an invalid input, not a trap.
    guard let wholeSeconds = Int64(whole: whole), let nowNanos = Int64(whole: ((nowSeconds - whole) * 1e9).rounded()) else { return Int64.max }
    let (deltaSeconds, overflow) = when.seconds.subtractingReportingOverflow(wholeSeconds)
    if overflow { return when.seconds > 0 ? Int64.max : 0 }
    if deltaSeconds > 1_000_000 { return Int64.max }
    if deltaSeconds < -1_000_000 { return 0 }
    return max(0, deltaSeconds * 1_000_000_000 + when.nanos - nowNanos)
}

func parseRetryNumber(_ raw: String) -> Double? {
    var digits = 0
    var dots = 0
    for byte in raw.utf8 {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digits += 1
        case UInt8(ascii: "."):
            dots += 1
            if dots > 1 { return nil }
        default: return nil
        }
    }
    if digits == 0 { return nil }
    if raw.hasPrefix(".") { return Double("0" + raw) }
    if raw.hasSuffix(".") { return Double(raw + "0") }
    return Double(raw)
}

func backoffDelay(attempt: Int, random: Double) -> Duration {
    let nanos = Double(sign: .plus, exponent: min(attempt, 4), significand: 500_000_000.0) * (1 - 0.25 * random)
    return .nanoseconds(Int64(whole: nanos) ?? (nanos.isNaN ? 0 : nanos > 0 ? Int64.max : Int64.min))
}

let connectTimeoutReason = "connect_timeout"

func connectTimeout(cause: any Error) -> NearAIError {
    NearAIError(.apiTransportFailed, details: ["reason": .string(connectTimeoutReason)], isRetryable: true, cause: cause)
}

func isConnectTimeout(_ error: any Error) -> Bool {
    guard let error = error as? NearAIError else { return false }
    return error.code == .apiTransportFailed && error.details["reason"] == .string(connectTimeoutReason)
}

func isTransientSendError(_ error: any Error) -> Bool {
    if isConnectTimeout(error) { return true }
    var chain: [any Error] = []
    var next: (any Error)? = error
    while let current = next, chain.count < 16 {
        chain.append(current)
        next = (current as NSError).userInfo[NSUnderlyingErrorKey] as? any Error
    }
    var transient = false
    for e in chain {
        if e is NearAIError || e is CancellationError { return false }
        if let url = e as? URLError {
            switch url.code {
            case .cancelled, .userCancelledAuthentication, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
                return false
            case .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                transient = true
            default:
                break
            }
            continue
        }
        let posix: POSIXErrorCode?
        if let p = e as? POSIXError {
            posix = p.code
        } else if (e as NSError).domain == NSPOSIXErrorDomain {
            posix = POSIXErrorCode(rawValue: Int32(truncatingIfNeeded: (e as NSError).code))
        } else {
            posix = nil
        }
        switch posix {
        case .ECONNRESET?, .ECONNREFUSED?, .EPIPE?, .ENETUNREACH?, .EHOSTUNREACH?, .ETIMEDOUT?: transient = true
        default: break
        }
    }
    return transient
}

func retryInference(
    maxRetries: Int,
    clock: any SDKClock,
    random: @Sendable () -> Double = { Double.random(in: 0..<1) },
    send: @Sendable () async throws -> TransportResponse
) async throws -> TransportResponse {
    if maxRetries < 0 { throw NearAIError.detail(.apiInvalidInput, "field", "MaxRetries") }
    var attempt = 0
    while true {
        try Task.checkCancellation()
        var response: TransportResponse?
        var failure: (any Error)?
        let decision: RetryDecision
        do {
            let r = try await send()
            response = r
            decision = responseRetryDelay(status: r.status, headers: r.headers, now: clock.now())
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failure = error
            decision = isTransientSendError(error) ? .backoff : .no
        }
        if decision == .no || attempt >= maxRetries {
            if let failure { throw failure }
            return response!
        }
        let delay: Duration
        if case .after(let d) = decision { delay = d } else { delay = backoffDelay(attempt: attempt, random: random()) }
        try await clock.sleep(for: delay)
        attempt += 1
    }
}

func parseHTTPDate(_ raw: String) -> HTTPDate.Instant? {
    let bytes = Array(raw.utf8)
    return HTTPDate.parse(bytes, HTTPDate.rfc1123) ?? HTTPDate.parse(bytes, HTTPDate.rfc850) ?? HTTPDate.parse(bytes, HTTPDate.ansic)
}

enum HTTPDate {
    struct Instant: Equatable, Sendable {
        let seconds: Int64
        let nanos: Int64
    }

    enum Token {
        case literal(String)
        case shortWeekday, longWeekday, shortMonth, zeroDay, underDay, hour, zeroMinute, zeroSecond, longYear, twoDigitYear, zone
    }

    static let rfc1123: [Token] = [
        .shortWeekday, .literal(", "), .zeroDay, .literal(" "), .shortMonth, .literal(" "), .longYear, .literal(" "),
        .hour, .literal(":"), .zeroMinute, .literal(":"), .zeroSecond, .literal(" GMT"),
    ]
    static let rfc850: [Token] = [
        .longWeekday, .literal(", "), .zeroDay, .literal("-"), .shortMonth, .literal("-"), .twoDigitYear, .literal(" "),
        .hour, .literal(":"), .zeroMinute, .literal(":"), .zeroSecond, .literal(" "), .zone,
    ]
    static let ansic: [Token] = [
        .shortWeekday, .literal(" "), .shortMonth, .literal(" "), .underDay, .literal(" "),
        .hour, .literal(":"), .zeroMinute, .literal(":"), .zeroSecond, .literal(" "), .longYear,
    ]

    private static let shortDays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let longDays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parse(_ input: [UInt8], _ layout: [Token]) -> Instant? {
        var value = input[...]
        var year = 0, month = -1, day = -1, hour = 0, minute = 0, second = 0
        var nanos: Int64 = 0
        for token in layout {
            switch token {
            case .literal(let text):
                guard let rest = skip(value, Array(text.utf8)) else { return nil }
                value = rest
            case .shortWeekday:
                guard let (_, rest) = lookup(shortDays, value) else { return nil }
                value = rest
            case .longWeekday:
                guard let (_, rest) = lookup(longDays, value) else { return nil }
                value = rest
            case .shortMonth:
                guard let (i, rest) = lookup(shortMonths, value) else { return nil }
                month = i + 1
                value = rest
            case .zeroDay, .underDay:
                if case .underDay = token, value.first == UInt8(ascii: " ") { value = value.dropFirst() }
                var fixed = false
                if case .zeroDay = token { fixed = true }
                guard let (n, rest) = getNum(value, fixed: fixed) else { return nil }
                day = n
                value = rest
            case .hour:
                guard let (n, rest) = getNum(value, fixed: false), n < 24 else { return nil }
                hour = n
                value = rest
            case .zeroMinute:
                guard let (n, rest) = getNum(value, fixed: true), n < 60 else { return nil }
                minute = n
                value = rest
            case .zeroSecond:
                guard let (n, rest) = getNum(value, fixed: true), n < 60 else { return nil }
                second = n
                value = rest
                let a = Array(value)
                if a.count >= 2, a[0] == UInt8(ascii: ".") || a[0] == UInt8(ascii: ","), isDigit(a[1]) {
                    var end = 2
                    while end < a.count, isDigit(a[end]) { end += 1 }
                    nanos = fractionNanos(Array(a[1..<end]))
                    value = value.dropFirst(end)
                }
            case .longYear:
                guard value.count >= 4, let first = value.first, isDigit(first), let y = atoi(Array(value.prefix(4))) else { return nil }
                year = y
                value = value.dropFirst(4)
            case .twoDigitYear:
                guard value.count >= 2, let y = atoi(Array(value.prefix(2))) else { return nil }
                year = y >= 69 ? y + 1900 : y + 2000
                value = value.dropFirst(2)
            case .zone:
                if value.starts(with: Array("UTC".utf8)) {
                    value = value.dropFirst(3)
                } else {
                    guard let n = timeZoneLength(Array(value)) else { return nil }
                    value = value.dropFirst(n)
                }
            }
        }
        guard value.isEmpty, day >= 1, day <= daysIn(month, year) else { return nil }
        let days = daysFromCivil(Int64(year), month, day)
        return Instant(seconds: days * 86_400 + Int64(hour) * 3_600 + Int64(minute) * 60 + Int64(second), nanos: nanos)
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") }

    private static func trimSpaces(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> { s.drop { $0 == UInt8(ascii: " ") } }

    private static func skip(_ value: ArraySlice<UInt8>, _ prefix: [UInt8]) -> ArraySlice<UInt8>? {
        var v = value
        var p = prefix[...]
        while let c = p.first {
            if c == UInt8(ascii: " ") {
                if let first = v.first, first != UInt8(ascii: " ") { return nil }
                p = trimSpaces(p)
                v = trimSpaces(v)
                continue
            }
            guard v.first == c else { return nil }
            p = p.dropFirst()
            v = v.dropFirst()
        }
        return v
    }

    private static func lookup(_ names: [String], _ value: ArraySlice<UInt8>) -> (Int, ArraySlice<UInt8>)? {
        for (i, name) in names.enumerated() {
            let n = Array(name.utf8)
            if value.count >= n.count, equalFold(Array(value.prefix(n.count)), n) { return (i, value.dropFirst(n.count)) }
        }
        return nil
    }

    private static func equalFold(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        for i in a.indices {
            var x = a[i], y = b[i]
            if x == y { continue }
            if x >= 65 && x <= 90 { x += 32 }
            if y >= 65 && y <= 90 { y += 32 }
            if x != y || x < 97 || x > 122 { return false }
        }
        return true
    }

    private static func getNum(_ s: ArraySlice<UInt8>, fixed: Bool) -> (Int, ArraySlice<UInt8>)? {
        let a = Array(s.prefix(2))
        guard let first = a.first, isDigit(first) else { return nil }
        guard a.count >= 2, isDigit(a[1]) else {
            if fixed { return nil }
            return (Int(first - 48), s.dropFirst())
        }
        return (Int(first - 48) * 10 + Int(a[1] - 48), s.dropFirst(2))
    }

    private static func atoi(_ s: [UInt8]) -> Int? {
        var t = s[...]
        var negative = false
        if let c = t.first, c == UInt8(ascii: "-") || c == UInt8(ascii: "+") {
            negative = c == UInt8(ascii: "-")
            t = t.dropFirst()
        }
        guard t.allSatisfy(isDigit) else { return nil }
        var n = 0
        for c in t { n = n * 10 + Int(c - 48) }
        return negative ? -n : n
    }

    private static func fractionNanos(_ digits: [UInt8]) -> Int64 {
        let used = digits.prefix(9)
        var n: Int64 = 0
        for c in used { n = n * 10 + Int64(c - 48) }
        for _ in used.count..<9 { n *= 10 }
        return n
    }

    private static func timeZoneLength(_ value: [UInt8]) -> Int? {
        guard value.count >= 3 else { return nil }
        if value.count >= 4, value.starts(with: Array("ChST".utf8)) || value.starts(with: Array("MeST".utf8)) { return 4 }
        if value.starts(with: Array("GMT".utf8)) { return 3 + signedOffsetLength(Array(value.dropFirst(3))) }
        if value[0] == UInt8(ascii: "+") || value[0] == UInt8(ascii: "-") {
            let n = signedOffsetLength(value)
            return n > 0 ? n : nil
        }
        var upper = 0
        while upper < 6, upper < value.count, value[upper] >= 65, value[upper] <= 90 { upper += 1 }
        switch upper {
        case 5: return value[4] == UInt8(ascii: "T") ? 5 : nil
        case 4: return value[3] == UInt8(ascii: "T") || value.starts(with: Array("WITA".utf8)) ? 4 : nil
        case 3: return 3
        default: return nil
        }
    }

    private static func signedOffsetLength(_ value: [UInt8]) -> Int {
        guard let sign = value.first, sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") else { return 0 }
        var end = 1
        var x: Int64 = 0
        while end < value.count, isDigit(value[end]) {
            x = x * 10 + Int64(value[end] - 48)
            if x > Int64(Int32.max) { return 0 }
            end += 1
        }
        if end == 1 || x > 23 { return 0 }
        return end
    }

    private static func daysIn(_ month: Int, _ year: Int) -> Int {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        case 1...12: return 31
        default: return 0
        }
    }

    private static func daysFromCivil(_ y0: Int64, _ m: Int, _ d: Int) -> Int64 {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = Int64((m + 9) % 12)
        let doy = (153 * mp + 2) / 5 + Int64(d) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
