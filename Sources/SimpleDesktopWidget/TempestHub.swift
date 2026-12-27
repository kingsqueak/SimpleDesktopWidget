// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import Foundation

enum TempestSource: String, CaseIterable, Identifiable {
    case hub, account
    var id: String { rawValue }
    var label: String { self == .hub ? "Local hub" : "Tempest account" }
}

/// Receives what a Tempest hub broadcasts on the local network: UDP port 50222, JSON,
/// no account or token. https://weatherflow.github.io/Tempest/api/udp.html
@MainActor
final class TempestHubListener {
    var onMessage: ([String: Any]) -> Void = { _ in }
    private(set) var startedAt: Date?
    private(set) var openedAt = Date.distantPast
    private(set) var lastError: String?
    private var source: DispatchSourceRead?

    func start() {
        guard source == nil else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { lastError = String(cString: strerror(errno)); return }
        // Shared, so other Tempest software on this Mac can listen too.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(50222).bigEndian
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            lastError = String(cString: strerror(errno))
            close(fd)
            return
        }
        lastError = nil
        openedAt = Date()
        if startedAt == nil { startedAt = openedAt }
        // A few small packets a minute: the main queue is fine.
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                var buf = [UInt8](repeating: 0, count: 8192)
                while true {
                    let n = recv(fd, &buf, buf.count, 0)
                    guard n > 0 else { return }
                    if let obj = (try? JSONSerialization.jsonObject(with: Data(buf[0..<n]))) as? [String: Any] {
                        self?.onMessage(obj)
                    }
                }
            }
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
    }

    /// A socket opened before the user allows Local Network access stays blocked afterwards,
    /// so when nothing arrives it has to be opened again.
    func reopen() {
        source?.cancel()
        source = nil
        start()
    }

    func stop() {
        source?.cancel()
        source = nil
        startedAt = nil
    }
}

/// The hub sends only the last minute, so the widget keeps today and yesterday itself for
/// the daily totals, high and low, lightning counts and pressure trend. Saved to disk, so a
/// restart keeps them; time when the widget wasn't running is missing.
struct TempestHistory: Codable {
    struct Sample: Codable {
        var time: Date
        var minutes: Double
        var temp: Double?
        var pressure: Double?
        var rain: Double?
        var strikes: Double?
    }

    var samples: [Sample] = []
    var strikeTime: Date?
    var strikeKm: Double?

    mutating func add(_ r: TempestReading, minutes: Double, calendar: Calendar = .current) {
        samples.append(Sample(time: r.time, minutes: minutes, temp: r["air_temperature"], pressure: r["station_pressure"],
                              rain: r["precip_interval"], strikes: r["strike_count_interval"]))
        // The strike's own message normally came first; this is for when it got lost.
        if (r["strike_count_interval"] ?? 0) > 0, let km = r["strike_distance_interval"],
           r.time.timeIntervalSince(strikeTime ?? .distantPast) > minutes * 60 + 30 {
            strikeTime = r.time
            strikeKm = km
        }
        let today = calendar.startOfDay(for: r.time)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        if let first = samples.first, first.time < yesterday { samples.removeAll { $0.time < yesterday } }
    }

    /// Totals as of `now`, under the names the Tempest API uses for them.
    func totals(now: Date, calendar: Calendar = .current) -> (values: [String: Double], trend: String?) {
        let midnight = calendar.startOfDay(for: now)
        let today = samples.filter { $0.time >= midnight }
        let earlier = samples.filter { $0.time < midnight }
        func since(_ s: TimeInterval) -> [Sample] { samples.filter { now.timeIntervalSince($0.time) < s } }
        func rain(_ a: [Sample]) -> Double { a.compactMap(\.rain).reduce(0, +) }
        func strikes(_ a: [Sample]) -> Double { a.compactMap(\.strikes).reduce(0, +) }

        var v: [String: Double] = [:]
        v["temp_low"] = today.compactMap(\.temp).min()
        v["temp_high"] = today.compactMap(\.temp).max()
        v["precip_accum_local_day"] = rain(today)
        v["precip_minutes_local_day"] = today.filter { ($0.rain ?? 0) > 0 }.map(\.minutes).reduce(0, +)
        v["precip_accum_last_1hr"] = rain(since(3600))
        if !earlier.isEmpty { v["precip_accum_local_yesterday"] = rain(earlier) }
        v["lightning_strike_count_last_1hr"] = strikes(since(3600))
        v["lightning_strike_count_last_3hr"] = strikes(since(3 * 3600))
        v["lightning_strike_last_distance"] = strikeKm
        v["lightning_strike_last_epoch"] = strikeTime?.timeIntervalSince1970

        // Tempest's rule: a change of 1 mb over three hours.
        var trend: String?
        let pressures = samples.filter { $0.pressure != nil }
        if let last = pressures.last?.pressure,
           let old = pressures.first(where: { (2.75 * 3600...3.25 * 3600).contains(now.timeIntervalSince($0.time)) })?.pressure {
            trend = last - old >= 1 ? "rising" : last - old <= -1 ? "falling" : "steady"
        }
        return (v, trend)
    }

    // MARK: On disk

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "SimpleDesktopWidget/tempest-history.json")
    }

    static func load() -> TempestHistory {
        guard let d = try? Data(contentsOf: file), let h = try? JSONDecoder().decode(TempestHistory.self, from: d) else { return .init() }
        return h
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}

/// Values Tempest's servers work out from the raw readings, calculated here for the hub.
/// Formulas: https://weatherflow.github.io/Tempest/api/derived-metric-formulas.html and the
/// National Weather Service's heat index and wind chill. °C, %, m/s, mb, m.
enum TempestDerived {
    static func vapourPressure(_ c: Double) -> Double { 6.112 * exp(17.67 * c / (c + 243.5)) }

    static func dewPoint(_ c: Double, _ rh: Double) -> Double {
        let g = log(max(rh, 1) / 100) + 17.67 * c / (c + 243.5)
        return 243.5 * g / (17.67 - g)
    }

    static func heatIndex(_ c: Double, _ rh: Double) -> Double {
        let t = c * 9 / 5 + 32
        guard t >= 80, rh >= 40 else { return c }
        var h = -42.379 + 2.04901523 * t + 10.14333127 * rh - 0.22475541 * t * rh - 0.00683783 * t * t
        h += -0.05481717 * rh * rh + 0.00122874 * t * t * rh + 0.00085282 * t * rh * rh - 0.00000199 * t * t * rh * rh
        return (h - 32) * 5 / 9
    }

    static func windChill(_ c: Double, _ ms: Double) -> Double {
        let t = c * 9 / 5 + 32, mph = ms * 2.236936
        guard t <= 50, mph > 3 else { return c }
        let p = pow(mph, 0.16)
        return (35.74 + 0.6215 * t - 35.75 * p + 0.4275 * t * p - 32) * 5 / 9
    }

    /// Solves the psychrometer equation by halving the interval.
    static func wetBulb(_ c: Double, _ rh: Double, _ mb: Double) -> Double {
        let e = vapourPressure(c) * rh / 100
        var lo = c - 60, hi = c
        for _ in 0..<40 {
            let w = (lo + hi) / 2
            if vapourPressure(w) - 0.00066 * (1 + 0.00115 * w) * mb * (c - w) > e { hi = w } else { lo = w }
        }
        return (lo + hi) / 2
    }

    static func airDensity(_ c: Double, _ mb: Double) -> Double { mb * 100 / (287.05 * (c + 273.15)) }

    static func seaLevelPressure(_ mb: Double, elevation m: Double) -> Double {
        let k = 287.05 * 0.0065 / 9.80665
        return mb * pow(1 + pow(1013.25 / mb, k) * 0.0065 * m / 288.15, 1 / k)
    }

    static func fill(_ r: inout TempestReading, elevation: Double?) {
        if let t = r["air_temperature"], let rh = r["relative_humidity"] {
            let hi = heatIndex(t, rh), wc = windChill(t, r["wind_avg"] ?? 0)
            r.values["dew_point"] = dewPoint(t, rh)
            r.values["heat_index"] = hi
            r.values["wind_chill"] = wc
            r.values["feels_like"] = hi != t ? hi : wc
            if let p = r["station_pressure"] {
                let w = wetBulb(t, rh, p)
                r.values["wet_bulb_temperature"] = w
                r.values["delta_t"] = t - w
                r.values["air_density"] = airDensity(t, p)
            }
        }
        r.values["sea_level_pressure"] = elevation.flatMap { m in r["station_pressure"].map { seaLevelPressure($0, elevation: m) } }
    }
}
