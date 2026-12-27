// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import AppKit
import SwiftUI

/// The Tempest station's section of the widget.
struct TempestView: View {
    @EnvironmentObject var s: Settings
    @EnvironmentObject var tempest: TempestModel

    var body: some View {
        let sc = s.scale
        Ticking(every: 30) { now in
            VStack(alignment: .leading, spacing: 10 * sc) {
                header(now)
                if let r = shown(now) {
                    current(r)
                    grid(r)
                    if let f = tempest.forecast {
                        if s.tempestHours > 0 { hourly(f) }
                        if s.tempestDays > 0 { daily(f) }
                    }
                    if let m = tempest.message { warning(m) }
                } else {
                    Text(s.tempestSource == .account && !tempest.signedIn ? "Sign in to Tempest in Configure" : tempest.message ?? (s.tempestSource == .hub ? "Waiting for the hub (up to a minute)…" : "Loading station…"))
                        .font(s.font(13 * sc, s.textWeight))
                        .opacity(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The reading, with the 3-second wind in place of the last average while it's fresh.
    private func shown(_ now: Date) -> TempestReading? {
        guard var r = tempest.reading else { return nil }
        if let w = tempest.rapidWind, now.timeIntervalSince(w.time) < 60 {
            r.values["wind_avg"] = w.speed
            r.values["wind_direction"] = w.direction
        }
        return r
    }

    private func header(_ now: Date) -> some View {
        let sc = s.scale
        let age = tempest.reading.map { now.timeIntervalSince($0.time) } ?? 0
        let stale = age > (s.tempestSource == .hub ? 5 : max(15, Double(s.tempestPollMinutes) * 2)) * 60
        return HStack(spacing: 5 * sc) {
            Image(systemName: "sensor.tag.radiowaves.forward.fill")
            Text(s.tempestSource == .hub ? (s.tempestName.isEmpty ? "My station" : s.tempestName) : tempest.station?.name ?? "Tempest")
                .lineLimit(1)
            Spacer(minLength: 6)
            if let t = tempest.reading?.time {
                if stale {
                    Label("last heard \(t.formatted(date: age > 86400 ? .abbreviated : .omitted, time: .shortened))",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                } else {
                    if tempest.liveStatus == "live" {
                        Circle().fill(.green).frame(width: 6 * sc, height: 6 * sc)
                    }
                    Text("Tempest · \(t.formatted(date: .omitted, time: .shortened))").opacity(0.6)
                }
            }
        }
        .font(s.font(12 * sc, s.textWeight))
        .opacity(0.85)
    }

    private func current(_ r: TempestReading) -> some View {
        let sc = s.scale
        let f = tempest.forecast
        return HStack(alignment: .center, spacing: 12 * sc) {
            if s.tempestConditions, let sym = f?.symbol {
                Image(systemName: sym)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 34 * sc))
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
            }
            Text(r["air_temperature"].map(s.temp) ?? "—")
                .font(s.font(42 * sc, s.clockWeight))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 2 * sc) {
                if s.tempestConditions, let c = f?.conditions {
                    Text(c).font(s.font(14 * sc, .semibold))
                }
                if s.tempestMetrics.contains(.feelsLike), let t = TempestMetric.feelsLike.text(r, f, s) {
                    Text("Feels like \(t)").opacity(0.75)
                }
                if s.tempestMetrics.contains(.highLow), let t = TempestMetric.highLow.text(r, f, s) {
                    Text("Today \(t)").opacity(0.75)
                }
            }
            .font(s.font(12 * sc, s.textWeight))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func grid(_ r: TempestReading) -> some View {
        let sc = s.scale
        let zone = tempest.station?.timeZone ?? .current
        let items = TempestMetric.allCases
            .filter { s.tempestMetrics.contains($0) && !TempestMetric.headline.contains($0) }
            .compactMap { m in m.text(r, tempest.forecast, s, timeZone: zone).map { (metric: m, text: $0) } }
        if !items.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8 * sc, alignment: .leading), count: 3),
                      alignment: .leading, spacing: 8 * sc) {
                ForEach(items, id: \.metric) { item in
                    VStack(alignment: .leading, spacing: 1 * sc) {
                        Label(item.metric.short, systemImage: item.metric.symbol)
                            .labelStyle(SmallLabel(scale: sc))
                            .font(s.font(10.5 * sc, s.textWeight))
                            .opacity(0.65)
                        Text(item.text)
                            .font(s.font(14 * sc, .semibold))
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .help(item.metric.label)
                }
            }
        }
    }

    private func hourly(_ f: TempestForecast) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(f.hours.prefix(s.tempestHours)) { h in
                column(hour(h.date), h.symbol, h.summary, h.precipChance) { Text(s.temp(h.tempC)) }
            }
        }
    }

    private func daily(_ f: TempestForecast) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        return HStack(alignment: .top, spacing: 0) {
            ForEach(f.days.filter { $0.date >= today.addingTimeInterval(-43200) }.prefix(s.tempestDays)) { d in
                column(d.date.formatted(.dateTime.weekday(.abbreviated)), d.symbol, d.summary, d.precipChance) {
                    HStack(spacing: 3 * s.scale) {
                        Text(s.temp(d.highC))
                        Text(s.temp(d.lowC)).opacity(0.6)
                    }
                }
            }
        }
    }

    private func column(_ title: String, _ symbol: String, _ summary: String, _ chance: Int?,
                        @ViewBuilder temps: () -> some View) -> some View {
        let sc = s.scale
        return VStack(spacing: 3 * sc) {
            Text(title).font(s.font(11 * sc, s.textWeight)).opacity(0.75)
            Image(systemName: symbol)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 18 * sc))
                .frame(height: 22 * sc)
            temps().font(s.font(12 * sc, .semibold)).monospacedDigit()
            Text(chance.map { "\($0)%" } ?? " ").font(s.font(10 * sc, s.textWeight)).opacity(0.65)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        .help(summary)
    }

    private func hour(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = tempest.station?.timeZone ?? .current
        f.dateFormat = s.use24Hour ? "HH:mm" : "h a"
        return f.string(from: d).lowercased()
    }

    private func warning(_ m: String) -> some View {
        Label(m, systemImage: "exclamationmark.triangle.fill")
            .font(s.font(11 * s.scale, s.textWeight))
            .foregroundStyle(.yellow)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Tempest section of the settings window.
struct TempestSettings: View {
    @ObservedObject var s: Settings
    @ObservedObject var tempest: TempestModel
    @State private var showDetails = false
    @State private var elevationError: String?

    var body: some View {
        Section("Tempest weather station") {
            Toggle("Show my Tempest station", isOn: $s.showTempest)
                .onChange(of: s.showTempest) { tempest.apply() }
            if s.showTempest {
                Picker("Get readings from", selection: $s.tempestSource) {
                    ForEach(TempestSource.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: s.tempestSource) { tempest.apply() }
                if s.tempestSource == .hub { hub } else if tempest.signedIn { account } else { signIn }
                if let m = tempest.message {
                    Text(m).font(.caption).foregroundStyle(.red)
                }
            }
        }
        if s.showTempest && s.tempestSource == .account && tempest.signedIn { updates }
        if s.showTempest && (s.tempestSource == .hub || tempest.signedIn) { contents }
    }

    @ViewBuilder
    private var hub: some View {
        Text("Live readings straight from your hub over this network: every minute, and wind every 3 seconds. No account needed. Daily totals, high and low, lightning counts and the pressure trend build up while the widget runs. No Tempest forecast.")
            .font(.caption).foregroundStyle(.secondary)
        if tempest.hubs.count > 1 {
            Picker("Hub", selection: Binding(get: { s.tempestHub }, set: { tempest.selectHub($0) })) {
                ForEach(tempest.hubs, id: \.self) { Text($0).tag($0) }
            }
        }
        TextField("Name", text: $s.tempestName, prompt: Text("My station"))
        LabeledContent("Elevation") {
            HStack {
                TextField("Elevation", value: elevation, format: .number.precision(.fractionLength(0)), prompt: Text("Not set"))
                    .labelsHidden().frame(width: 80).multilineTextAlignment(.trailing)
                Text(s.imperial ? "ft" : "m").foregroundStyle(.secondary)
                Button("Look Up") { lookUpElevation() }.disabled(!s.hasLocation)
            }
        }
        Text(elevationError ?? "Needed for sea-level pressure. Look Up uses the ground height at your Weather location, from Open-Meteo; correct it if your station is higher or lower.")
            .font(.caption).foregroundStyle(elevationError == nil ? Color.secondary : .red)
        Text(tempest.reading.map { "Last reading \($0.time.formatted(date: .omitted, time: .shortened)). Hub: \(tempest.liveStatus)." }
             ?? "Waiting for the first reading (up to a minute)…")
            .font(.caption).foregroundStyle(.secondary)
    }

    /// Elevation in the user's units (stored in metres).
    private var elevation: Binding<Double?> {
        Binding(get: { s.tempestElevation.map { s.imperial ? $0 / 0.3048 : $0 } },
                set: { v in
                    s.tempestElevation = v.map { min(max(s.imperial ? $0 * 0.3048 : $0, -500), 9000) }
                    tempest.apply()
                })
    }

    private func lookUpElevation() {
        elevationError = nil
        let url = URL(string: String(format: "https://api.open-meteo.com/v1/elevation?latitude=%.4f&longitude=%.4f", s.latitude, s.longitude))!
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                guard let m = TempestModel.numbers(obj?["elevation"]).first ?? nil else {
                    elevationError = "Open-Meteo didn't return an elevation"
                    return
                }
                s.tempestElevation = m
                tempest.apply()
            } catch {
                elevationError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var signIn: some View {
        Text("Tempest gives each app a client ID. Register one, free, on Tempest's Developers page with the callback URL below, then paste its client ID here. The client secret isn't needed.")
            .font(.caption).foregroundStyle(.secondary)
        LabeledContent("Callback URL") {
            HStack {
                Text(TempestAuth.redirectURI).textSelection(.enabled).foregroundStyle(.secondary)
                    .fixedSize()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(TempestAuth.redirectURI, forType: .string)
                }
            }
        }
        TextField("Client ID", text: $s.tempestClientID, prompt: Text("From the Developers page"))
        HStack {
            Button("Open Developers Page") { NSWorkspace.shared.open(TempestAuth.developersPage) }
            Spacer()
            if tempest.signingIn { ProgressView().controlSize(.small) }
            Button("Sign In to Tempest…") { tempest.signIn() }
                .disabled(tempest.signingIn || s.tempestClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private var account: some View {
        if tempest.stations.count > 1 {
            Picker("Station", selection: Binding(get: { tempest.station?.id ?? 0 }, set: { tempest.selectStation($0) })) {
                ForEach(tempest.stations) { Text($0.name).tag($0.id) }
            }
        } else {
            LabeledContent("Station", value: tempest.station?.name ?? "Loading…")
        }
        HStack {
            Button("Sign Out") { tempest.signOut() }
            Button("Sign In Again…") { tempest.signIn() }.disabled(tempest.signingIn)
            Spacer()
            Button("Refresh") { tempest.refresh() }
        }
        if let t = tempest.reading?.time {
            Text("Last reading \(t.formatted(date: .omitted, time: .shortened)). Live connection: \(tempest.liveStatus).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var updates: some View {
        Section("Tempest updates") {
            Toggle("Live updates (a new reading every minute)", isOn: $s.tempestLive)
                .onChange(of: s.tempestLive) { tempest.apply() }
            if s.tempestLive {
                Toggle("Live wind (every 3 seconds)", isOn: $s.tempestRapidWind)
                    .onChange(of: s.tempestRapidWind) { tempest.apply() }
            }
            Picker(s.tempestLive ? "Full refresh every" : "Check every", selection: $s.tempestPollMinutes) {
                ForEach([1, 2, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
            }
            .onChange(of: s.tempestPollMinutes) { tempest.apply() }
            if s.tempestNeedsForecast {
                Picker("Forecast and conditions every", selection: $s.tempestForecastMinutes) {
                    ForEach([15, 30, 60, 120], id: \.self) { Text("\($0) min").tag($0) }
                }
            }
        }
    }

    private var contents: some View {
        Section("Tempest details") {
            Picker("Wind", selection: $s.tempestWindUnit) { ForEach(WindUnit.allCases) { Text($0.label).tag($0) } }
            Picker("Pressure", selection: $s.tempestPressureUnit) { ForEach(PressureUnit.allCases) { Text($0.label).tag($0) } }
            if s.tempestSource == .account { forecast }
            let metrics = TempestMetric.allCases.filter { $0.available(from: s.tempestSource) }
            DisclosureGroup("Readings to show (\(metrics.filter(s.tempestMetrics.contains).count) of \(metrics.count))", isExpanded: $showDetails) {
                ForEach(metrics) { m in
                    Toggle(m.label, isOn: Binding(
                        get: { s.tempestMetrics.contains(m) },
                        set: { on in
                            s.tempestMetrics.removeAll { $0 == m }
                            if on {
                                s.tempestMetrics.append(m)
                                if m.needsFetch { tempest.refresh() }
                            }
                        }))
                }
            }
        }
    }

    @ViewBuilder
    private var forecast: some View {
        Toggle("Current conditions (icon and description)", isOn: $s.tempestConditions)
            .onChange(of: s.tempestConditions) { _, on in if on { tempest.refresh() } }
        Picker("Tempest hourly forecast", selection: $s.tempestHours) {
            Text("Off").tag(0)
            ForEach(3...8, id: \.self) { Text("\($0) hours").tag($0) }
        }
        .onChange(of: s.tempestHours) { old, _ in if old == 0 { tempest.refresh() } }
        Picker("Tempest daily forecast", selection: $s.tempestDays) {
            Text("Off").tag(0)
            ForEach(3...7, id: \.self) { Text("\($0) days").tag($0) }
        }
        .onChange(of: s.tempestDays) { old, _ in if old == 0 { tempest.refresh() } }
    }
}
