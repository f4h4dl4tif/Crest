import SwiftUI

struct WeatherToolView: View {
    @ObservedObject private var wx = WeatherService.shared
    @State private var tab: Tab = .hourly
    @State private var searching = false

    enum Tab: Hashable { case hourly, daily }

    var body: some View {
        Group {
            if searching {
                WeatherPlaceSearch { place in
                    if let place { wx.add(place) }
                    withAnimation(.snappy(duration: 0.25)) { searching = false }
                }
                .transition(.opacity)
            } else if let s = wx.snapshot {
                main(s)
                    .transition(.opacity)
            } else if wx.loading || wx.locationState == .locating || (wx.selectedID == "current" && wx.locationState == .unknown && wx.error == nil) {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if wx.selectedID == "current" && wx.locationState == .denied {
                VStack(spacing: 6) {
                    EmptyStateView(symbol: "location.slash", title: "Location is off",
                                   message: "Allow Crest in Location Services, or search for a city.")
                    HStack(spacing: 6) {
                        SecondaryButton(title: "Open Settings", symbol: "gearshape") { wx.openLocationSettings() }
                        PrimaryButton(title: "Search City", symbol: "magnifyingglass") { startSearch() }
                    }
                    .padding(.bottom, 20)
                }
            } else {
                VStack(spacing: 6) {
                    EmptyStateView(symbol: "cloud.sun", title: wx.error ?? "No weather yet",
                                   message: "Check your connection or pick a city.")
                    HStack(spacing: 6) {
                        SecondaryButton(title: "Retry", symbol: "arrow.clockwise") { wx.refresh() }
                        PrimaryButton(title: "Search City", symbol: "magnifyingglass") { startSearch() }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
        .onAppear { wx.start(); wx.allowLocationPrompt(); wx.refreshIfStale() }
    }

    private func startSearch() {
        withAnimation(.snappy(duration: 0.25)) { searching = true }
    }

    // MARK: Main layout

    private func main(_ s: WeatherSnapshot) -> some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    hero(s)
                    tiles(s)
                }
                .frame(width: min(max(geo.size.width * 0.44, 250), 340))
                .frame(maxHeight: .infinity, alignment: .top)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        PillTabs(selection: $tab, options: [(.hourly, "Hourly"), (.daily, "7-Day")], compact: true)
                        Spacer()
                        TimelineView(.everyMinute) { ctx in
                            Text(updatedText(s, now: ctx.date))
                                .font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                        }
                    }
                    Group {
                        switch tab {
                        case .hourly: hourly(s)
                        case .daily: daily(s)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.vertical, 2)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Menu {
                Button { wx.select("current") } label: {
                    Label(wx.currentPlace.map { "My Location · \($0.name)" } ?? "My Location",
                          systemImage: wx.selectedID == "current" ? "checkmark" : "location.fill")
                }
                if !wx.places.isEmpty { Divider() }
                ForEach(wx.places) { p in
                    Button { wx.select(p.id) } label: {
                        if wx.selectedID == p.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                }
                Divider()
                Button { startSearch() } label: { Label("Add Place…", systemImage: "plus") }
                if let p = wx.selectedPlace, !p.isCurrent {
                    Button(role: .destructive) { wx.remove(p) } label: { Label("Remove \(p.name)", systemImage: "trash") }
                }
            } label: {
                HStack(spacing: 4) {
                    if wx.selectedID == "current" {
                        Image(systemName: wx.locationState == .denied ? "location.slash.fill" : "location.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    Text(wx.selectedPlace?.name ?? "My Location")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Palette.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer(minLength: 4)
            PillTabs(selection: $wx.fahrenheit, options: [(false, "°C"), (true, "°F")], compact: true)
            if wx.loading {
                ProgressView().controlSize(.mini).frame(width: 22, height: 22)
            } else {
                IconButton(symbol: "arrow.clockwise", size: 22, help: "Refresh") { wx.refresh() }
            }
        }
    }

    private func hero(_ s: WeatherSnapshot) -> some View {
        let today = s.daily.first
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: WeatherCode.symbol(s.current.code, isDay: s.current.isDay))
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 34))
                .frame(width: 46)
                .contentTransition(.symbolEffect(.replace))
            BigNumber(text: wx.tempString(s.current.temperature), size: 40)
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 2) {
                Text(WeatherCode.description(s.current.code))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if let today {
                    Text("H \(wx.tempString(today.max))  L \(wx.tempString(today.min))")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                }
                if let region = wx.selectedPlace?.region, !region.isEmpty {
                    Text(region).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func tiles(_ s: WeatherSnapshot) -> some View {
        let rainChance = s.hourly.first.map { Int($0.precipProbability) }
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                StatTile(title: "Feels Like", value: wx.tempString(s.current.apparent))
                StatTile(title: "Humidity", value: "\(Int(s.current.humidity))%")
            }
            GridRow {
                StatTile(title: "Wind", value: wx.windString(s.current.wind))
                StatTile(title: "Rain", value: rainChance.map { "\($0)%" } ?? "–",
                         tint: (rainChance ?? 0) >= 40 ? Palette.teal : Palette.text)
            }
        }
    }

    // MARK: Hourly

    private func hourly(_ s: WeatherSnapshot) -> some View {
        let now = Date()
        let hours = Array(s.hourly.filter { $0.time.addingTimeInterval(3600) > now }.prefix(24))
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: s.timezone) ?? .current
        f.setLocalizedDateFormatFromTemplate("j")
        let temps = hours.map(\.temperature)
        let lo = temps.min() ?? 0, hi = temps.max() ?? 1
        let colW: CGFloat = 44, gap: CGFloat = 4
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: gap) {
                ForEach(Array(hours.enumerated()), id: \.element.id) { i, h in
                    VStack(spacing: 5) {
                        Text(i == 0 ? "Now" : f.string(from: h.time).lowercased().replacingOccurrences(of: " ", with: ""))
                            .font(.system(size: 10.5, weight: i == 0 ? .bold : .medium))
                            .foregroundStyle(i == 0 ? Palette.text : Palette.secondary)
                        Image(systemName: WeatherCode.symbol(h.code, isDay: h.isDay))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 16))
                            .frame(height: 20)
                        Text(h.precipProbability >= 10 ? "\(Int(h.precipProbability))%" : " ")
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.teal)
                        Spacer(minLength: 0)
                        Text(wx.tempString(h.temperature))
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Palette.text)
                    }
                    .padding(.vertical, 8)
                    .frame(width: colW)
                    .frame(maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous)
                        .fill(i == 0 ? Palette.cardHover : Palette.card))
                }
            }
            .overlay {
                // A temperature curve across the cards, between the precip row and the reading.
                GeometryReader { g in
                    let top: CGFloat = 76, bottom = g.size.height - 34
                    let band = max(bottom - top, 8)
                    let pts: [CGPoint] = hours.indices.map { i in
                        let frac = hi - lo < 0.5 ? 0.5 : (hours[i].temperature - lo) / (hi - lo)
                        return CGPoint(x: CGFloat(i) * (colW + gap) + colW / 2, y: top + band * (1 - frac))
                    }
                    if band > 14, pts.count > 1 {
                        Path { p in
                            p.move(to: pts[0])
                            for i in 1..<pts.count {
                                let a = pts[i - 1], b = pts[i]
                                let mx = (a.x + b.x) / 2
                                p.addCurve(to: b, control1: CGPoint(x: mx, y: a.y), control2: CGPoint(x: mx, y: b.y))
                            }
                        }
                        .stroke(LinearGradient(colors: [Palette.orange, Palette.yellow, Palette.teal], startPoint: .top, endPoint: .bottom),
                                style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        ForEach(pts.indices, id: \.self) { i in
                            let frac = hi - lo < 0.5 ? 0.5 : (hours[i].temperature - lo) / (hi - lo)
                            Circle().fill(tempColor(frac))
                                .frame(width: 5, height: 5)
                                .position(pts[i])
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func tempColor(_ frac: Double) -> Color {
        frac > 0.66 ? Palette.orange : (frac > 0.33 ? Palette.yellow : Palette.teal)
    }

    // MARK: Daily

    private func daily(_ s: WeatherSnapshot) -> some View {
        let lo = s.daily.map(\.min).min() ?? 0
        let hi = s.daily.map(\.max).max() ?? 1
        let span = max(hi - lo, 1)
        let cal: Calendar = {
            var c = Calendar.current
            c.timeZone = TimeZone(identifier: s.timezone) ?? .current
            return c
        }()
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 1) {
                ForEach(s.daily) { d in
                    HStack(spacing: 8) {
                        Text(cal.isDateInToday(d.date) ? "Today" : dayName(d.date, tz: cal.timeZone))
                            .font(.system(size: 12, weight: cal.isDateInToday(d.date) ? .semibold : .medium))
                            .foregroundStyle(Palette.text)
                            .frame(width: 46, alignment: .leading)
                        Image(systemName: WeatherCode.symbol(d.code))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 13))
                            .frame(width: 22)
                        Text(d.precipProbability >= 10 ? "\(Int(d.precipProbability))%" : "")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.teal)
                            .frame(width: 30, alignment: .leading)
                        Text(wx.tempString(d.min))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Palette.secondary)
                            .frame(width: 30, alignment: .trailing)
                        GeometryReader { g in
                            let x0 = (d.min - lo) / span * g.size.width
                            let x1 = (d.max - lo) / span * g.size.width
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.1))
                                Capsule()
                                    .fill(LinearGradient(colors: [Palette.teal, Palette.yellow, Palette.orange], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(x1 - x0, 5))
                                    .offset(x: x0)
                            }
                        }
                        .frame(height: 4)
                        Text(wx.tempString(d.max))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.text)
                            .frame(width: 30, alignment: .trailing)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .hoverHighlight()
                }
            }
        }
    }

    private func dayName(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter(); f.timeZone = tz; f.dateFormat = "EEE"; return f.string(from: d)
    }

    private func updatedText(_ s: WeatherSnapshot, now: Date) -> String {
        let age = Fmt.age(s.fetchedAt, now: now)
        return age == "now" ? "Updated just now" : "Updated \(age) ago"
    }
}

// MARK: - City search

private struct WeatherPlaceSearch: View {
    let done: (WeatherPlace?) -> Void
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var searching = false
    @State private var task: URLSessionDataTask?
    @State private var debounce: DispatchWorkItem?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Search for a city", text: $query, symbol: "magnifyingglass") {
                    if let first = results.first { done(first) }
                }
                .focused($focused)
                SecondaryButton(title: "Cancel") { done(nil) }
            }
            if searching && results.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                EmptyStateView(symbol: "mappin.and.ellipse",
                               title: query.count < 2 ? "Find a place" : "No matches",
                               message: query.count < 2 ? "Type a city name to add it to your places." : "Try a different spelling.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(results) { p in
                            Button { done(p) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "mappin.circle.fill").foregroundStyle(Palette.red).font(.system(size: 13))
                                    Text(p.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                                    Text(p.region).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.tertiary)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverHighlight()
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focused = true } }
        .onChange(of: query) { _, q in
            debounce?.cancel()
            task?.cancel()
            guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = []; searching = false; return }
            searching = true
            let item = DispatchWorkItem {
                task = WeatherService.shared.search(q) { found in
                    guard q == query else { return }
                    withAnimation(.easeOut(duration: 0.15)) { results = found }
                    searching = false
                }
            }
            debounce = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }
}
