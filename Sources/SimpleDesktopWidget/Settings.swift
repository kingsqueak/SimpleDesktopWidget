// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import AppKit
import SwiftUI

/// A colour stored as sRGB components so it can live in UserDefaults.
struct RGBA: Equatable {
    var r: Double, g: Double, b: Double, a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        r = Double(ns.redComponent); g = Double(ns.greenComponent)
        b = Double(ns.blueComponent); a = Double(ns.alphaComponent)
    }

    init?(array: [Double]?) {
        guard let v = array, v.count == 4 else { return nil }
        r = v[0]; g = v[1]; b = v[2]; a = v[3]
    }

    var array: [Double] { [r, g, b, a] }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

enum FontWeightChoice: Int, CaseIterable, Identifiable {
    case light, regular, medium, semibold, bold, heavy, black
    var id: Int { rawValue }

    var label: String {
        ["Light", "Regular", "Medium", "Semibold", "Bold", "Heavy", "Black"][rawValue]
    }

    var swiftUI: Font.Weight {
        [.light, .regular, .medium, .semibold, .bold, .heavy, .black][rawValue]
    }

    /// NSFontManager weight scale (0–15, 5 = regular, 9 = bold).
    var appKit: Int { [3, 5, 6, 8, 9, 11, 12][rawValue] }
}

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    static let systemFamily = "System (SF Pro)"
    static let roundedFamily = "System Rounded"
    static let monoFamily = "System Mono"

    private let d = UserDefaults.standard

    /// Snapshot mode (`--snapshot`): settings are changed in memory only, never saved.
    static var snapshotMode = false
    private func save(_ value: Any?, forKey key: String) {
        if !Settings.snapshotMode { d.set(value, forKey: key) }
    }

    // Appearance
    @Published var fontFamily: String { didSet { save(fontFamily, forKey: "fontFamily") } }
    @Published var clockWeight: FontWeightChoice { didSet { save(clockWeight.rawValue, forKey: "clockWeight") } }
    @Published var textWeight: FontWeightChoice { didSet { save(textWeight.rawValue, forKey: "textWeight") } }
    @Published var scale: Double { didSet { save(scale, forKey: "scale") } }
    @Published var textColor: RGBA { didSet { save(textColor.array, forKey: "textColor") } }
    @Published var backgroundColor: RGBA { didSet { save(backgroundColor.array, forKey: "backgroundColor") } }
    @Published var backgroundOpacity: Double { didSet { save(backgroundOpacity, forKey: "backgroundOpacity") } }
    @Published var displayOpacity: Double { didSet { save(displayOpacity, forKey: "displayOpacity") } }
    @Published var shadowStrength: Double { didSet { save(shadowStrength, forKey: "shadowStrength") } }
    @Published var textHalo: Double { didSet { save(textHalo, forKey: "textHalo") } }
    @Published var frostedGlass: Bool { didSet { save(frostedGlass, forKey: "frostedGlass") } }
    @Published var keepIconsClear: Bool { didSet { save(keepIconsClear, forKey: "keepIconsClear") } }

    // Clock
    @Published var use24Hour: Bool { didSet { save(use24Hour, forKey: "use24Hour") } }
    @Published var showSeconds: Bool { didSet { save(showSeconds, forKey: "showSeconds") } }
    @Published var showDate: Bool { didSet { save(showDate, forKey: "showDate") } }
    @Published var showZulu: Bool { didSet { save(showZulu, forKey: "showZulu") } }

    // Weather
    @Published var latitude: Double { didSet { save(latitude, forKey: "latitude") } }
    @Published var longitude: Double { didSet { save(longitude, forKey: "longitude") } }
    @Published var placeName: String { didSet { save(placeName, forKey: "placeName") } }
    @Published var imperial: Bool { didSet { save(imperial, forKey: "imperial") } }
    @Published var showAlerts: Bool { didSet { save(showAlerts, forKey: "showAlerts") } }
    @Published var showLightning: Bool { didSet { save(showLightning, forKey: "showLightning") } }
    @Published var lightningRadiusKm: Double { didSet { save(lightningRadiusKm, forKey: "lightningRadiusKm") } }

    // Tempest weather station
    @Published var showTempest: Bool { didSet { save(showTempest, forKey: "showTempest") } }
    @Published var tempestSource: TempestSource { didSet { save(tempestSource.rawValue, forKey: "tempestSource") } }
    @Published var tempestHub: String { didSet { save(tempestHub, forKey: "tempestHub") } }
    @Published var tempestName: String { didSet { save(tempestName, forKey: "tempestName") } }
    /// Metres above sea level, for the hub's sea-level pressure; nil until it's set.
    @Published var tempestElevation: Double? { didSet { save(tempestElevation, forKey: "tempestElevation") } }
    @Published var tempestClientID: String { didSet { save(tempestClientID, forKey: "tempestClientID") } }
    @Published var tempestStationID: Int { didSet { save(tempestStationID, forKey: "tempestStationID") } }
    @Published var tempestMetrics: [TempestMetric] { didSet { save(tempestMetrics.map(\.rawValue), forKey: "tempestMetrics") } }
    @Published var tempestConditions: Bool { didSet { save(tempestConditions, forKey: "tempestConditions") } }
    @Published var tempestHours: Int { didSet { save(tempestHours, forKey: "tempestHours") } }
    @Published var tempestDays: Int { didSet { save(tempestDays, forKey: "tempestDays") } }
    @Published var tempestLive: Bool { didSet { save(tempestLive, forKey: "tempestLive") } }
    @Published var tempestRapidWind: Bool { didSet { save(tempestRapidWind, forKey: "tempestRapidWind") } }
    @Published var tempestPollMinutes: Int { didSet { save(tempestPollMinutes, forKey: "tempestPollMinutes") } }
    @Published var tempestForecastMinutes: Int { didSet { save(tempestForecastMinutes, forKey: "tempestForecastMinutes") } }
    @Published var tempestWindUnit: WindUnit { didSet { save(tempestWindUnit.rawValue, forKey: "tempestWindUnit") } }
    @Published var tempestPressureUnit: PressureUnit { didSet { save(tempestPressureUnit.rawValue, forKey: "tempestPressureUnit") } }

    var tempestNeedsForecast: Bool {
        tempestConditions || tempestHours > 0 || tempestDays > 0 || tempestMetrics.contains(.sun)
    }

    // Calendar
    @Published var excludedCalendars: [String] { didSet { save(excludedCalendars, forKey: "excludedCalendars") } }
    @Published var hideFinishedEvents: Bool { didSet { save(hideFinishedEvents, forKey: "hideFinishedEvents") } }
    @Published var maxEvents: Int { didSet { save(maxEvents, forKey: "maxEvents") } }

    var hasLocation: Bool { !(latitude == 0 && longitude == 0) }

    private init() {
        let d = UserDefaults.standard
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        func str(_ k: String, _ def: String) -> String { d.string(forKey: k) ?? def }
        func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) == nil ? def : d.integer(forKey: k) }

        fontFamily = str("fontFamily", Settings.systemFamily)
        clockWeight = FontWeightChoice(rawValue: int("clockWeight", FontWeightChoice.bold.rawValue)) ?? .bold
        textWeight = FontWeightChoice(rawValue: int("textWeight", FontWeightChoice.medium.rawValue)) ?? .medium
        scale = dbl("scale", 1.0)
        textColor = RGBA(array: d.array(forKey: "textColor") as? [Double]) ?? RGBA(r: 1, g: 1, b: 1)
        backgroundColor = RGBA(array: d.array(forKey: "backgroundColor") as? [Double]) ?? RGBA(r: 0.08, g: 0.09, b: 0.12)
        backgroundOpacity = dbl("backgroundOpacity", 0.45)
        displayOpacity = dbl("displayOpacity", 1.0)
        shadowStrength = dbl("shadowStrength", 0.7)
        textHalo = dbl("textHalo", 0)
        frostedGlass = bool("frostedGlass", false)    // asks for Screen Recording, so opt-in
        keepIconsClear = bool("keepIconsClear", false)  // moves the user's icons, so opt-in

        use24Hour = bool("use24Hour", false)
        showSeconds = bool("showSeconds", true)
        showDate = bool("showDate", true)
        showZulu = bool("showZulu", true)

        // Windy support was removed; drop its saved key and choices.
        for k in ["weatherProvider", "windyKey", "windyModel"] { d.removeObject(forKey: k) }
        latitude = dbl("latitude", 0)
        longitude = dbl("longitude", 0)
        placeName = str("placeName", "")
        imperial = bool("imperial", true)
        showAlerts = bool("showAlerts", true)
        showLightning = bool("showLightning", false)    // Blitzortung is volunteer-run: opt-in
        lightningRadiusKm = dbl("lightningRadiusKm", 25 * 1.609344)

        showTempest = bool("showTempest", false)
        tempestSource = TempestSource(rawValue: str("tempestSource", "")) ?? .hub
        tempestHub = str("tempestHub", "")
        tempestName = str("tempestName", "")
        tempestElevation = d.object(forKey: "tempestElevation") as? Double
        tempestClientID = str("tempestClientID", "")
        tempestStationID = int("tempestStationID", 0)
        tempestMetrics = (d.array(forKey: "tempestMetrics") as? [String])?.compactMap(TempestMetric.init) ?? TempestMetric.standard
        tempestConditions = bool("tempestConditions", true)
        tempestHours = int("tempestHours", 0)
        tempestDays = int("tempestDays", 0)
        tempestLive = bool("tempestLive", true)
        tempestRapidWind = bool("tempestRapidWind", true)
        tempestPollMinutes = max(1, int("tempestPollMinutes", 5))
        tempestForecastMinutes = max(5, int("tempestForecastMinutes", 30))
        tempestWindUnit = WindUnit(rawValue: str("tempestWindUnit", "")) ?? .automatic
        tempestPressureUnit = PressureUnit(rawValue: str("tempestPressureUnit", "")) ?? .automatic

        excludedCalendars = (d.array(forKey: "excludedCalendars") as? [String]) ?? []
        hideFinishedEvents = bool("hideFinishedEvents", false)
        maxEvents = int("maxEvents", 8)
    }

    /// Every font family on the system, with the three system faces first.
    static let fontFamilies: [String] = {
        let installed = NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return [systemFamily, roundedFamily, monoFamily] + installed
    }()

    func font(_ size: CGFloat, _ weight: FontWeightChoice) -> Font {
        switch fontFamily {
        case Settings.systemFamily:
            return .system(size: size, weight: weight.swiftUI)
        case Settings.roundedFamily:
            return .system(size: size, weight: weight.swiftUI, design: .rounded)
        case Settings.monoFamily:
            return .system(size: size, weight: weight.swiftUI, design: .monospaced)
        default:
            if let f = NSFontManager.shared.font(withFamily: fontFamily, traits: [], weight: weight.appKit, size: size) {
                return Font(f as CTFont)
            }
            return .custom(fontFamily, size: size).weight(weight.swiftUI)
        }
    }

    /// Halo colour: the opposite of the text, so light text gets a dark edge and vice versa.
    var haloColor: Color {
        let lum = 0.2126 * textColor.r + 0.7152 * textColor.g + 0.0722 * textColor.b
        return lum > 0.5 ? .black : .white
    }

    // Unit formatting (data is kept in °C, mm and m/s).
    func temp(_ c: Double) -> String {
        let v = imperial ? c * 9 / 5 + 32 : c
        return "\(Int(v.rounded()))°"
    }

    func precip(_ mm: Double) -> String {
        if imperial {
            let inch = mm / 25.4
            return inch < 0.01 ? "0\"" : String(format: "%.2f\"", inch)
        }
        return mm < 0.1 ? "0 mm" : String(format: mm < 10 ? "%.1f mm" : "%.0f mm", mm)
    }

    func distance(_ km: Double) -> String {
        imperial ? "\(Int((km / 1.609344).rounded())) mi" : "\(Int(km.rounded())) km"
    }

    func wind(_ ms: Double) -> String {
        imperial ? "\(Int((ms * 2.23694).rounded())) mph" : "\(Int((ms * 3.6).rounded())) km/h"
    }
}

/// Things that are not settings: whether the widget is being configured.
@MainActor
final class AppState: ObservableObject {
    @Published var configuring = false
}
