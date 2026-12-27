// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import Foundation

enum WindUnit: String, CaseIterable, Identifiable {
    case automatic, mph, kmh, knots, ms
    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Same as Weather"
        case .mph: "mph"
        case .kmh: "km/h"
        case .knots: "knots"
        case .ms: "m/s"
        }
    }
}

enum PressureUnit: String, CaseIterable, Identifiable {
    case automatic, inHg, mb, mmHg
    var id: String { rawValue }
    var label: String { self == .automatic ? "Same as Weather" : rawValue }
}

/// Everything a Tempest station reports that can be shown as a detail on the widget.
/// The order here is the order on the widget.
enum TempestMetric: String, CaseIterable, Identifiable {
    case feelsLike, highLow
    case wind, gust, lull
    case humidity, dewPoint, pressure, stationPressure
    case rainToday, rainRate, rainHour, rainMinutes, rainYesterday
    case lightning, uv, solar, brightness, sun
    case heatIndex, windChill, wetBulb, wbgt, deltaT, airDensity
    case battery
    var id: String { rawValue }

    static let standard: [TempestMetric] = [.feelsLike, .highLow, .wind, .gust, .humidity, .dewPoint, .pressure, .rainToday, .lightning, .uv]

    /// Shown beside the big temperature instead of in the grid.
    static let headline: Set<TempestMetric> = [.feelsLike, .highLow]

    /// Needs a request of its own, so switching it on should fetch at once.
    var needsFetch: Bool { [.highLow, .battery, .rainRate, .sun].contains(self) }

    /// The hub sends no forecast (sunrise and sunset come with it), and Tempest
    /// doesn't publish how it works out WBGT.
    func available(from source: TempestSource) -> Bool {
        source == .account || ![.sun, .wbgt].contains(self)
    }

    var label: String {
        switch self {
        case .feelsLike: "Feels like"
        case .highLow: "Today's high and low"
        case .wind: "Wind"
        case .gust: "Wind gust"
        case .lull: "Wind lull"
        case .humidity: "Humidity"
        case .dewPoint: "Dew point"
        case .pressure: "Pressure (sea level) and trend"
        case .stationPressure: "Station pressure"
        case .rainToday: "Rain today"
        case .rainRate: "Rain rate"
        case .rainHour: "Rain in the last hour"
        case .rainMinutes: "Rain duration today"
        case .rainYesterday: "Rain yesterday"
        case .lightning: "Lightning in the last 3 hours"
        case .uv: "UV index"
        case .solar: "Solar radiation"
        case .brightness: "Brightness"
        case .sun: "Sunrise and sunset"
        case .heatIndex: "Heat index"
        case .windChill: "Wind chill"
        case .wetBulb: "Wet bulb"
        case .wbgt: "Wet bulb globe (WBGT)"
        case .deltaT: "Delta T"
        case .airDensity: "Air density"
        case .battery: "Station battery"
        }
    }

    /// Heading above the value on the widget.
    var short: String {
        switch self {
        case .highLow: "High / low"
        case .gust: "Gust"
        case .lull: "Lull"
        case .pressure: "Pressure"
        case .stationPressure: "Station press."
        case .rainHour: "Rain, 1 h"
        case .rainMinutes: "Rain time"
        case .rainYesterday: "Rain, yest."
        case .lightning: "Lightning, 3 h"
        case .solar: "Solar"
        case .sun: "Sun"
        case .wbgt: "WBGT"
        case .battery: "Battery"
        default: label
        }
    }

    var symbol: String {
        switch self {
        case .feelsLike, .highLow, .heatIndex, .wetBulb, .wbgt, .deltaT: "thermometer.medium"
        case .windChill: "thermometer.snowflake"
        case .wind, .gust, .lull: "wind"
        case .humidity: "humidity.fill"
        case .dewPoint: "drop.degreesign.fill"
        case .pressure, .stationPressure: "barometer"
        case .rainToday, .rainRate, .rainHour, .rainMinutes: "cloud.rain.fill"
        case .rainYesterday: "clock.arrow.circlepath"
        case .lightning: "bolt.fill"
        case .uv, .solar, .brightness: "sun.max.fill"
        case .sun: "sunrise.fill"
        case .airDensity: "aqi.medium"
        case .battery: "battery.75percent"
        }
    }

    /// The value in the user's units, or nil when the station hasn't sent it.
    @MainActor
    func text(_ r: TempestReading, _ f: TempestForecast?, _ s: Settings, timeZone: TimeZone = .current) -> String? {
        func temp(_ k: String) -> String? { r[k].map(s.temp) }
        func rain(_ k: String) -> String? { r[k].map(s.precip) }
        switch self {
        case .feelsLike: return temp("feels_like")
        case .highLow:
            guard let h = temp("temp_high"), let l = temp("temp_low") else { return nil }
            return "\(h) / \(l)"
        case .wind:
            guard let w = r["wind_avg"] else { return nil }
            return Self.wind(w, r["wind_direction"], s)
        case .gust: return r["wind_gust"].map { Self.wind($0, nil, s) }
        case .lull: return r["wind_lull"].map { Self.wind($0, nil, s) }
        case .humidity: return r["relative_humidity"].map { "\(Int($0.rounded()))%" }
        case .dewPoint: return temp("dew_point")
        case .pressure:
            guard let p = r["sea_level_pressure"] ?? r["barometric_pressure"] else { return nil }
            let arrow = ["rising": " ↑", "falling": " ↓", "steady": " →"][r.pressureTrend ?? ""] ?? ""
            return Self.pressure(p, s) + arrow
        case .stationPressure: return r["station_pressure"].map { Self.pressure($0, s) }
        case .rainToday: return rain("precip_accum_local_day")
        case .rainRate: return rain("rain_rate").map { $0 + "/h" }
        case .rainHour: return rain("precip_accum_last_1hr")
        case .rainMinutes:
            return r["precip_minutes_local_day"].map { $0 < 60 ? "\(Int($0)) min" : "\(Int($0) / 60) h \(Int($0) % 60) m" }
        case .rainYesterday:
            // The "final" figure is Tempest's Rain Check correction, when there is one.
            return rain("precip_accum_local_yesterday_final") ?? rain("precip_accum_local_yesterday")
        case .lightning:
            guard let n = r["lightning_strike_count_last_3hr"] else { return nil }
            guard n > 0 else { return "None" }
            return "\(Int(n))" + (r["lightning_strike_last_distance"].map { " · \(s.distance($0))" } ?? "")
        case .uv: return r["uv"].map { String(format: "%.1f", $0) }
        case .solar: return r["solar_radiation"].map { "\(Int($0.rounded())) W/m²" }
        case .brightness: return r["brightness"].map { $0 < 1000 ? "\(Int($0)) lx" : String(format: "%.1f klx", $0 / 1000) }
        case .sun:
            guard let up = f?.sunrise, let down = f?.sunset else { return nil }
            let df = DateFormatter()
            df.timeZone = timeZone
            df.dateFormat = s.use24Hour ? "HH:mm" : "h:mm"
            return "\(df.string(from: up))–\(df.string(from: down))"
        case .heatIndex: return temp("heat_index")
        case .windChill: return temp("wind_chill")
        case .wetBulb: return temp("wet_bulb_temperature")
        case .wbgt: return temp("wet_bulb_globe_temperature")
        case .deltaT:
            // A difference between two temperatures: scaled, not offset by 32.
            return r["delta_t"].map { String(format: "%.1f°", s.imperial ? $0 * 9 / 5 : $0) }
        case .airDensity:
            return r["air_density"].map { s.imperial ? String(format: "%.4f lb/ft³", $0 * 0.0624280) : String(format: "%.3f kg/m³", $0) }
        case .battery: return r["battery"].map { String(format: "%.2f V", $0) }
        }
    }

    @MainActor
    static func wind(_ ms: Double, _ direction: Double?, _ s: Settings) -> String {
        let unit = s.tempestWindUnit == .automatic ? (s.imperial ? .mph : .kmh) : s.tempestWindUnit
        let speed = switch unit {
        case .knots: "\(Int((ms * 1.943844).rounded())) kn"
        case .ms: String(format: "%.1f m/s", ms)
        case .kmh: "\(Int((ms * 3.6).rounded())) km/h"
        default: "\(Int((ms * 2.236936).rounded())) mph"
        }
        guard let direction, ms > 0 else { return speed }
        return speed + " " + LightningMonitor.compass(direction)
    }

    @MainActor
    static func pressure(_ mb: Double, _ s: Settings) -> String {
        let unit = s.tempestPressureUnit == .automatic ? (s.imperial ? .inHg : .mb) : s.tempestPressureUnit
        return switch unit {
        case .mb: String(format: "%.1f mb", mb)
        case .mmHg: String(format: "%.1f mmHg", mb * 0.750062)
        default: String(format: "%.2f\"", mb * 0.0295300)
        }
    }
}
