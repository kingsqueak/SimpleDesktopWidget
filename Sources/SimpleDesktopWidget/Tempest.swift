// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import Foundation
import SwiftUI

struct TempestStation: Identifiable, Equatable {
    let id: Int
    let name: String
    let timeZone: TimeZone
    /// Sensors only (Tempest, Air, Sky), not the hub.
    let deviceIDs: [Int]
}

/// The newest value of everything the station reports, keyed by the API's own field names.
/// Always metric, as the API sends it: °C, m/s, mb, mm, km.
struct TempestReading: Equatable {
    var time: Date
    var values: [String: Double] = [:]
    var pressureTrend: String?

    subscript(_ key: String) -> Double? { values[key] }
}

struct TempestForecast: Equatable {
    struct Day: Identifiable, Equatable {
        let date: Date
        var id: Date { date }
        let highC: Double, lowC: Double
        let precipChance: Int?
        let symbol: String, summary: String
    }
    struct Hour: Identifiable, Equatable {
        let date: Date
        var id: Date { date }
        let tempC: Double
        let precipChance: Int?
        let symbol: String, summary: String
    }
    var conditions: String?
    var symbol: String?
    var sunrise: Date?
    var sunset: Date?
    var days: [Day] = []
    var hours: [Hour] = []
}

/// The user's own Tempest station: from the hub on the local network, or from the Tempest
/// account (polled over REST, and live over a WebSocket).
/// https://apidocs.tempestwx.com and https://weatherflow.github.io/Tempest/api/ws.html
@MainActor
final class TempestModel: ObservableObject {
    @Published var signedIn = false
    @Published var signingIn = false
    @Published var stations: [TempestStation] = []
    @Published var reading: TempestReading?
    @Published var rapidWind: (time: Date, speed: Double, direction: Double)?
    @Published var forecast: TempestForecast?
    @Published var message: String?
    @Published var liveStatus = "off"
    @Published var hubs: [String] = []          // serial numbers heard on the network

    /// No disk cache or cookies: the API takes the access token in the URL, and a shared
    /// session would write those URLs to the app's cache file.
    static let session = URLSession(configuration: .ephemeral)

    private static let rest = "https://swd.weatherflow.com/swd/rest"

    private let settings = Settings.shared
    private let auth = TempestAuth()
    private var token: TempestAuth.Token?
    private var timer: Timer?
    private var nextPoll = Date.distantPast
    private var nextForecast = Date.distantPast
    private var nextRange = Date.distantPast
    private var polling = false
    private var holdUntil = Date.distantPast    // after a rate limit or an expired sign-in
    /// Goes up when the account or station changes, so late replies for the old one are dropped.
    private var generation = 0

    private var socket: URLSessionWebSocketTask?
    private var socketRapid = false
    private var lastSocketMessage = Date.distantPast
    private var retryAt = Date.distantPast
    private var retryDelay: TimeInterval = 5
    private var liveKeys = Set<String>()        // values the WebSocket has supplied
    private var rangeDay: Date?                 // the local day temp_high / temp_low are for

    private let hub = TempestHubListener()
    private var history = TempestHistory()
    private var historySaved = Date.distantPast
    private var lastHubMessage: Date?
    private var lastObservation: [String: Date] = [:]   // by device, to skip repeats
    private var source: TempestSource?

    private struct APIError: LocalizedError {
        let text: String
        var status = 0
        var retryAfter: TimeInterval?
        var errorDescription: String? { text }
    }

    var station: TempestStation? {
        stations.first { $0.id == settings.tempestStationID } ?? stations.first
    }

    // MARK: Control

    func start() {
        hub.onMessage = { [weak self] in self?.handleHub($0) }
        // One slow tick decides what is due, so changed intervals and sleep need no special care.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        apply()
    }

    /// Call when a Tempest setting changes.
    func apply() {
        guard settings.showTempest else { closeSocket(); stopHub(); return }
        if source != settings.tempestSource {
            if source != nil { clearData() }
            source = settings.tempestSource
            message = nil
        }
        if source == .hub {
            startHub()
            return
        }
        stopHub()
        if token == nil, let t = TempestAuth.loadToken() {
            token = t
            signedIn = true
        }
        tick()
    }

    func refresh() {
        nextPoll = .distantPast
        nextForecast = .distantPast
        nextRange = .distantPast
        holdUntil = .distantPast
        apply()
    }

    func selectStation(_ id: Int) {
        settings.tempestStationID = id
        clearData()
        refresh()
    }

    func signIn() {
        let id = settings.tempestClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !signingIn else { return }
        signingIn = true
        message = nil
        Task {
            defer { signingIn = false }
            do {
                guard let t = try await auth.signIn(clientID: id) else { return }
                clearData()
                stations = []
                token = t
                signedIn = true
                let saved = TempestAuth.storeToken(t)
                refresh()
                if !saved { message = "Signed in, but the Keychain didn't save it: you'll have to sign in again next time." }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func signOut() {
        TempestAuth.storeToken(nil)
        token = nil
        signedIn = false
        stations = []
        message = nil
        settings.tempestStationID = 0
        clearData()
    }

    private func clearData() {
        generation += 1
        closeSocket()
        reading = nil
        rapidWind = nil
        forecast = nil
        liveKeys = []
        rangeDay = nil
        polling = false
    }

    private func tick() {
        guard settings.showTempest else { return }
        let now = Date()
        if source == .hub { checkHub(now); return }
        guard token != nil else { return }
        // A shorter interval picked in the settings applies at once.
        nextPoll = min(nextPoll, now.addingTimeInterval(Double(settings.tempestPollMinutes) * 60))
        if now >= max(nextPoll, holdUntil), !polling { poll() }
        checkSocket(now)
    }

    // MARK: REST

    private func poll() {
        polling = true
        let gen = generation
        let now = Date()
        nextPoll = now.addingTimeInterval(Double(settings.tempestPollMinutes) * 60)
        Task {
            defer { if gen == generation { polling = false } }
            do {
                if stations.isEmpty {
                    let list = Self.parseStations(try await get("/stations"))
                    guard gen == generation else { return }
                    guard !list.isEmpty else { throw APIError(text: "no stations on this account") }
                    stations = list
                    if station?.id != settings.tempestStationID { settings.tempestStationID = list[0].id }
                }
                guard let st = station else { return }

                let obs = try await get("/observations/station/\(st.id)")
                guard gen == generation else { return }
                if let r = Self.parseStationObservation(obs) { merge(r, live: false) }

                // Only the device record has the battery and the rain rate.
                if settings.tempestMetrics.contains(where: { $0 == .battery || $0 == .rainRate }) {
                    for id in st.deviceIDs {
                        let obj = try await get("/observations/device/\(id)")
                        guard gen == generation else { return }
                        if let r = Self.parseDeviceObservation(obj) { merge(r, live: false) }
                    }
                }
                if now >= nextRange, settings.tempestMetrics.contains(.highLow) {
                    try await fetchRange(st, gen)
                    nextRange = now.addingTimeInterval(30 * 60)
                }
                if now >= nextForecast, settings.tempestNeedsForecast {
                    let f = try await get("/better_forecast", ["station_id": "\(st.id)"])
                    guard gen == generation else { return }
                    forecast = Self.parseForecast(f)
                    nextForecast = now.addingTimeInterval(Double(settings.tempestForecastMinutes) * 60)
                }
                guard gen == generation else { return }
                message = reading == nil ? "No recent observation from the station" : nil
            } catch {
                guard gen == generation else { return }
                let e = error as? APIError
                if e?.status == 401 {
                    message = "Tempest sign-in has expired. Sign in again in Configure."
                    holdUntil = Date().addingTimeInterval(30 * 60)
                } else {
                    message = "Tempest: \(error.localizedDescription)"
                    nextPoll = min(nextPoll, Date().addingTimeInterval(60))
                    if e?.status == 429 { holdUntil = Date().addingTimeInterval(e?.retryAfter ?? 15 * 60) }
                }
            }
        }
    }

    /// Today's high and low so far, from the station's own 5-minute history.
    private func fetchRange(_ st: TempestStation, _ gen: Int) async throws {
        let day = startOfDay(Date(), st)
        let obj = try await get("/observations/stn/\(st.id)", [
            "bucket": "5", "time_start": "\(Int(day.timeIntervalSince1970))",
            "time_end": "\(Int(Date().timeIntervalSince1970))",
        ])
        guard gen == generation, let (lo, hi) = Self.parseRange(obj) else { return }
        rangeDay = day
        let t = reading?["air_temperature"]
        reading?.values["temp_low"] = min(lo, t ?? lo)
        reading?.values["temp_high"] = max(hi, t ?? hi)
    }

    private func startOfDay(_ d: Date, _ st: TempestStation) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = st.timeZone
        return cal.startOfDay(for: d)
    }

    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> [String: Any] {
        guard var t = token else { throw APIError(text: "not signed in", status: 401) }
        if let exp = t.expires, exp < Date().addingTimeInterval(60), let r = t.refresh {
            t = try await renew(r)
        }
        do {
            return try await send(path, query, t.access)
        } catch let e as APIError where e.status == 401 {
            guard let r = t.refresh else { throw e }
            return try await send(path, query, try await renew(r).access)
        }
    }

    private func renew(_ refresh: String) async throws -> TempestAuth.Token {
        let gen = generation
        let id = settings.tempestClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = try await TempestAuth.refresh(refresh, clientID: id)
        guard gen == generation else { throw CancellationError() }
        token = t
        TempestAuth.storeToken(t)
        return t
    }

    private func send(_ path: String, _ query: [String: String], _ access: String) async throws -> [String: Any] {
        var c = URLComponents(string: Self.rest + path)!
        c.percentEncodedQuery = TempestAuth.form(query.merging(["token": access]) { a, _ in a })
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 30
        let (data, resp) = try await Self.session.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let http = resp as? HTTPURLResponse
        let status = obj["status"] as? [String: Any]
        if let http, http.statusCode != 200 {
            throw APIError(text: (status?["status_message"] as? String) ?? "HTTP \(http.statusCode)", status: http.statusCode,
                           retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
        if let code = (status?["status_code"] as? NSNumber)?.intValue, code != 0 {
            throw APIError(text: (status?["status_message"] as? String) ?? "error \(code)")
        }
        return obj
    }

    // MARK: Merging

    private func merge(_ new: TempestReading, live: Bool) {
        var r = reading ?? new
        // REST can lag the WebSocket: don't let it put older live values back.
        let older = !live && new.time < r.time
        for (k, v) in new.values where !(older && liveKeys.contains(k)) { r.values[k] = v }
        if let t = new.pressureTrend { r.pressureTrend = t }
        r.time = max(r.time, new.time)
        if live { liveKeys.formUnion(new.values.keys) }

        if let t = r["air_temperature"], let st = station, let day = rangeDay {
            let today = startOfDay(r.time, st)
            if today > day {
                rangeDay = today
                r.values["temp_low"] = t
                r.values["temp_high"] = t
            } else {
                r.values["temp_low"] = min(r["temp_low"] ?? t, t)
                r.values["temp_high"] = max(r["temp_high"] ?? t, t)
            }
        }
        if r != reading { reading = r }
    }

    // MARK: Local hub

    private func startHub() {
        if hub.startedAt == nil {
            history = TempestHistory.load()
            hub.start()
        }
        // The elevation may have changed.
        if var r = reading {
            TempestDerived.fill(&r, elevation: settings.tempestElevation)
            if r != reading { reading = r }
        }
        checkHub(Date())
    }

    private func stopHub() {
        guard hub.startedAt != nil else { return }
        saveHistory()
        hub.stop()
        hubs = []
        lastHubMessage = nil
    }

    func saveHistory() {
        guard hub.startedAt != nil, !history.samples.isEmpty else { return }
        history.save()
        historySaved = Date()
    }

    func selectHub(_ serial: String) {
        settings.tempestHub = serial
        history = TempestHistory()          // the other station's totals don't apply
        clearData()
        apply()
    }

    private func checkHub(_ now: Date) {
        if hub.startedAt == nil {
            hub.start()
        } else if now.timeIntervalSince(max(lastHubMessage ?? .distantPast, hub.openedAt)) > 30 {
            hub.reopen()                // a hub sends something at least every 10 seconds
        }
        var status = "waiting", problem: String?
        if let e = hub.lastError {
            problem = "Can't listen for the hub: \(e)"
        } else if let last = lastHubMessage, now.timeIntervalSince(last) < 120 {
            status = "live"
        } else if let since = lastHubMessage ?? hub.startedAt, now.timeIntervalSince(since) > 120 {
            problem = "No Tempest hub heard. It has to be on this Mac's network, and SimpleDesktopWidget allowed in System Settings → Privacy & Security → Local Network."
        }
        if liveStatus != status { liveStatus = status }
        if message != problem { message = problem }
    }

    private func handleHub(_ obj: [String: Any]) {
        guard source == .hub, let type = obj["type"] as? String,
              let serial = (type == "hub_status" ? obj["serial_number"] : obj["hub_sn"]) as? String else { return }
        if !hubs.contains(serial), hubs.count < 8 { hubs.append(serial) }
        if settings.tempestHub.isEmpty { settings.tempestHub = serial }
        guard serial == settings.tempestHub else { return }
        let now = Date()
        lastHubMessage = now
        checkHub(now)

        // Anything on the network can send to this port, so take only plausible times and numbers.
        func plausible(_ t: Date) -> Bool { abs(t.timeIntervalSince(now)) < 3600 }
        switch type {
        case "rapid_wind":
            if let w = Self.parseRapidWind(obj), plausible(w.time), (0..<150).contains(w.speed) { rapidWind = w }
        case "evt_strike":
            if let s = Self.parseStrike(obj), plausible(s.time), (0..<100).contains(s.km) {
                history.strikeTime = s.time
                history.strikeKm = s.km
                addStrike(s)
            }
        default:
            guard var r = Self.parseDeviceObservation(obj), plausible(r.time),
                  r.values.values.allSatisfy({ abs($0) < 1e6 }) else { return }
            let device = obj["serial_number"] as? String ?? ""
            if let last = lastObservation[device], r.time <= last { return }
            lastObservation[device] = r.time
            history.add(r, minutes: r["report_interval"] ?? 1)
            let t = history.totals(now: r.time)
            r.values.merge(t.values) { _, new in new }
            merge(r, live: true)
            if var full = reading {
                full.pressureTrend = t.trend
                TempestDerived.fill(&full, elevation: settings.tempestElevation)
                if full != reading { reading = full }
            }
            if now.timeIntervalSince(historySaved) > 300 { saveHistory() }
        }
    }

    // MARK: WebSocket

    private func checkSocket(_ now: Date) {
        guard settings.tempestLive, let st = station, !st.deviceIDs.isEmpty else { closeSocket(); return }
        if socket != nil {
            if socketRapid != settings.tempestRapidWind {
                closeSocket()
            } else if now.timeIntervalSince(lastSocketMessage) > 180 {
                dropSocket()            // observations come every minute: it has gone quiet
            }
        }
        if socket == nil, now >= retryAt { openSocket(st) }
    }

    private func openSocket(_ st: TempestStation) {
        guard let access = token?.access else { return }
        var c = URLComponents(string: "wss://ws.weatherflow.com/swd/data")!
        c.percentEncodedQuery = TempestAuth.form(["token": access])
        let t = Self.session.webSocketTask(with: c.url!)
        socket = t
        socketRapid = settings.tempestRapidWind
        lastSocketMessage = Date()
        liveStatus = "connecting"
        t.resume()
        for id in st.deviceIDs {
            for type in ["listen_start"] + (socketRapid ? ["listen_rapid_start"] : []) {
                t.send(.string("{\"type\":\"\(type)\",\"device_id\":\(id),\"id\":\"\(type)-\(id)\"}")) { _ in }
            }
        }
        receive(on: t)
    }

    private func closeSocket() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        retryAt = .distantPast
        retryDelay = 5
        if rapidWind != nil { rapidWind = nil }
        if liveStatus != "off" { liveStatus = "off" }
    }

    private func dropSocket() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        retryAt = Date().addingTimeInterval(retryDelay)
        retryDelay = min(retryDelay * 2, 300)
        liveStatus = "reconnecting"
    }

    private func receive(on t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === t else { return }
                switch result {
                case .success(let msg):
                    self.lastSocketMessage = Date()
                    if case .string(let s) = msg { self.handle(s) }
                    self.receive(on: t)
                case .failure:
                    self.dropSocket()
                }
            }
        }
    }

    /// Counts a strike at once; the next observation brings the proper total.
    private func addStrike(_ s: (time: Date, km: Double)) {
        guard let now = reading else { return }
        var r = TempestReading(time: s.time)
        r.values["lightning_strike_last_epoch"] = s.time.timeIntervalSince1970
        r.values["lightning_strike_last_distance"] = s.km
        for k in ["lightning_strike_count_last_1hr", "lightning_strike_count_last_3hr"] {
            r.values[k] = (now[k] ?? 0) + 1
        }
        merge(r, live: true)
    }

    private func handle(_ text: String) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "rapid_wind":
            if let w = Self.parseRapidWind(obj) { rapidWind = w }
        case "evt_strike":
            if let s = Self.parseStrike(obj) { addStrike(s) }
        case "ack":
            liveStatus = "live"
            retryDelay = 5
        default:
            if let r = Self.parseDeviceObservation(obj) {
                merge(r, live: true)
                liveStatus = "live"
                retryDelay = 5
            }
        }
    }
}

// MARK: - Reading the API's replies

extension TempestModel {
    nonisolated static func numbers(_ a: Any?) -> [Double?] {
        ((a as? [Any]) ?? []).map { ($0 as? NSNumber)?.doubleValue }
    }

    nonisolated static func parseRapidWind(_ obj: [String: Any]) -> (time: Date, speed: Double, direction: Double)? {
        let ob = numbers(obj["ob"])
        guard ob.count >= 3, let t = ob[0], let speed = ob[1] else { return nil }
        return (Date(timeIntervalSince1970: t), speed, ob[2] ?? 0)
    }

    nonisolated static func parseStrike(_ obj: [String: Any]) -> (time: Date, km: Double)? {
        let e = numbers(obj["evt"])
        guard e.count >= 2, let t = e[0], let km = e[1] else { return nil }
        return (Date(timeIntervalSince1970: t), km)
    }

    nonisolated static func parseStations(_ obj: [String: Any]) -> [TempestStation] {
        ((obj["stations"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let id = (s["station_id"] as? NSNumber)?.intValue else { return nil }
            let devices: [Int] = ((s["devices"] as? [[String: Any]]) ?? []).compactMap { d in
                guard ["ST", "AR", "SK"].contains(d["device_type"] as? String ?? "") else { return nil }
                return (d["device_id"] as? NSNumber)?.intValue
            }
            return TempestStation(id: id, name: (s["name"] as? String) ?? "Station \(id)",
                                  timeZone: (s["timezone"] as? String).flatMap { TimeZone(identifier: $0) } ?? .current,
                                  deviceIDs: devices)
        }
    }

    nonisolated static func parseStationObservation(_ obj: [String: Any]) -> TempestReading? {
        guard let o = (obj["obs"] as? [[String: Any]])?.first,
              let t = (o["timestamp"] as? NSNumber)?.doubleValue else { return nil }
        var r = TempestReading(time: Date(timeIntervalSince1970: t))
        for (k, v) in o where k != "timestamp" {
            if let n = v as? NSNumber { r.values[k] = n.doubleValue }
        }
        r.pressureTrend = o["pressure_trend"] as? String
        return r
    }

    /// Where each value sits in the array of an observation, by device type.
    private nonisolated static let layouts: [String: [Int: String]] = [
        "obs_st": [1: "wind_lull", 2: "wind_avg", 3: "wind_gust", 4: "wind_direction", 6: "station_pressure",
                   7: "air_temperature", 8: "relative_humidity", 9: "brightness", 10: "uv", 11: "solar_radiation",
                   14: "strike_distance_interval", 15: "strike_count_interval", 16: "battery", 17: "report_interval", 18: "precip_accum_local_day"],
        "obs_air": [1: "station_pressure", 2: "air_temperature", 3: "relative_humidity", 4: "strike_count_interval",
                    5: "strike_distance_interval", 6: "battery", 7: "report_interval"],
        "obs_sky": [1: "brightness", 2: "uv", 4: "wind_lull", 5: "wind_avg", 6: "wind_gust", 7: "wind_direction",
                    8: "battery_sky", 9: "report_interval", 10: "solar_radiation", 11: "precip_accum_local_day"],
    ]

    /// Array positions of the rain in the last interval (mm) and the interval's length (minutes).
    private nonisolated static let rain: [String: (amount: Int, minutes: Int)] = ["obs_st": (12, 17), "obs_sky": (3, 9)]

    /// The derived values sent along with device observations, and what the station record calls them.
    private nonisolated static let summaryNames = [
        "strike_count_1h": "lightning_strike_count_last_1hr", "strike_count_3h": "lightning_strike_count_last_3hr",
        "strike_last_dist": "lightning_strike_last_distance", "strike_last_epoch": "lightning_strike_last_epoch",
        "precip_total_1h": "precip_accum_last_1hr",
    ]

    /// A device observation, from REST, the WebSocket or the hub (same layout; the hub's is shorter).
    nonisolated static func parseDeviceObservation(_ obj: [String: Any]) -> TempestReading? {
        guard let type = obj["type"] as? String, let layout = layouts[type],
              let last = (obj["obs"] as? [Any])?.last else { return nil }
        let a = numbers(last)
        guard let first = a.first, let t = first else { return nil }
        var r = TempestReading(time: Date(timeIntervalSince1970: t))
        for (i, name) in layout where i < a.count { r.values[name] = a[i] }
        if let p = rain[type], p.minutes < a.count, let mm = a[p.amount], let minutes = a[p.minutes], minutes > 0 {
            r.values["precip_interval"] = mm
            r.values["rain_rate"] = mm * 60 / minutes
        }
        for (k, v) in (obj["summary"] as? [String: Any]) ?? [:] {
            if let n = v as? NSNumber { r.values[summaryNames[k] ?? k] = n.doubleValue }
            if k == "pressure_trend" { r.pressureTrend = v as? String }
        }
        return r
    }

    /// Lowest and highest temperature in a station history reply, whose `ob_fields` names the columns.
    nonisolated static func parseRange(_ obj: [String: Any]) -> (Double, Double)? {
        guard let fields = obj["ob_fields"] as? [String], let rows = obj["obs"] as? [Any],
              let i = fields.firstIndex(of: "air_temperature") ?? fields.firstIndex(of: "air_temp") else { return nil }
        let temps = rows.compactMap { row -> Double? in
            let a = numbers(row)
            return i < a.count ? a[i] : nil
        }
        guard let lo = temps.min(), let hi = temps.max() else { return nil }
        return (lo, hi)
    }

    nonisolated static func parseForecast(_ obj: [String: Any], now: Date = Date()) -> TempestForecast {
        func num(_ d: [String: Any], _ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        func date(_ d: [String: Any], _ k: String) -> Date? { num(d, k).map { Date(timeIntervalSince1970: $0) } }
        func sym(_ d: [String: Any]) -> String { symbol(d["icon"] as? String ?? "") }
        func text(_ d: [String: Any]) -> String { d["conditions"] as? String ?? "" }

        var f = TempestForecast()
        if let c = obj["current_conditions"] as? [String: Any] {
            f.conditions = c["conditions"] as? String
            f.symbol = (c["icon"] as? String).map(symbol)
        }
        let fc = obj["forecast"] as? [String: Any]
        let daily = (fc?["daily"] as? [[String: Any]]) ?? []
        f.sunrise = daily.first.flatMap { date($0, "sunrise") }
        f.sunset = daily.first.flatMap { date($0, "sunset") }
        f.days = daily.compactMap { d in
            guard let t = date(d, "day_start_local"), let hi = num(d, "air_temp_high"), let lo = num(d, "air_temp_low")
            else { return nil }
            return .init(date: t, highC: hi, lowC: lo, precipChance: num(d, "precip_probability").map { Int($0) },
                         symbol: sym(d), summary: text(d))
        }
        f.hours = ((fc?["hourly"] as? [[String: Any]]) ?? []).compactMap { h in
            guard let t = date(h, "time"), t > now, let c = num(h, "air_temperature") else { return nil }
            return .init(date: t, tempC: c, precipChance: num(h, "precip_probability").map { Int($0) },
                         symbol: sym(h), summary: text(h))
        }
        return f
    }

    /// Tempest icon names → SF Symbols.
    nonisolated static func symbol(_ icon: String) -> String {
        let night = icon.hasSuffix("-night")
        if icon.hasPrefix("clear") { return night ? "moon.stars.fill" : "sun.max.fill" }
        if icon.hasPrefix("partly-cloudy") { return night ? "cloud.moon.fill" : "cloud.sun.fill" }
        if icon.contains("thunderstorm") { return "cloud.bolt.rain.fill" }
        if icon.contains("sleet") { return "cloud.sleet.fill" }
        if icon.contains("snow") { return "cloud.snow.fill" }
        if icon.contains("rainy") {
            return icon.hasPrefix("possib") ? (night ? "cloud.moon.rain.fill" : "cloud.sun.rain.fill") : "cloud.rain.fill"
        }
        if icon == "windy" { return "wind" }
        if icon == "foggy" { return "cloud.fog.fill" }
        return "cloud.fill"
    }
}
