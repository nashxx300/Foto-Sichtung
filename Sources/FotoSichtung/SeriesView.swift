import AppKit
import FotoSichtungCore
import SwiftUI

/// „Serienaufnahmen“: erst eine Kachel je Serie, nach dem Klick die Fotos der Serie zum Aussuchen
struct SeriesView: View {
    @Environment(Library.self) private var lib
    @Bindable var model: SeriesModel
    @FocusState private var focused: Bool
    @State private var zoom = ImageZoom()

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            VStack(spacing: Theme.s3) {
                header
                if model.openID == nil, !model.series.isEmpty { kinds }
                if let summary = lib.deleteSummary { DeleteSummaryBanner(summary: summary) }
                Group {
                    if let s = model.current {
                        SeriesDetail(model: model, series: s, zoom: zoom)
                    } else {
                        tiles
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .padding(Theme.s3)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { handleKey($0) }
        .onAppear { focused = true }
        .onChange(of: model.openID) { zoom.reset(); focused = true }
        .onChange(of: lib.undoCounter) { model.undone(lib: lib) }
        .onChange(of: lib.deleteCounter) { model.notice = nil; focused = true }
        .scrollZoom(model.openID == nil ? nil : zoom)
    }

    private func close() {
        model.notice = nil
        if model.openID != nil { model.openID = nil } else { lib.seriesOpen = false }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let key = press.characters.lowercased()
        if !press.modifiers.isDisjoint(with: [.command, .control, .option]), !["+", "=", "-"].contains(key) { return .ignored }
        guard let s = model.current else { return .ignored }
        // Gedrückt gehalten gilt nur Blättern und Zoomen, nie eine Entscheidung
        let isRepeat = press.phase == .repeat
        switch press.key {
        case .leftArrow: model.step(-1)
        case .rightArrow: model.step(1)
        case .upArrow: if !isRepeat, let n = model.neighbour(-1) { model.open(n, lib: lib) }
        case .downArrow: if !isRepeat, let n = model.neighbour(1) { model.open(n, lib: lib) }
        case .return: if !isRepeat { Task { await model.rejectRest(lib: lib) } }
        default:
            switch key {
            case "+", "=": zoom.zoom(by: 1.25); return .handled
            case "-": zoom.zoom(by: 1 / 1.25); return .handled
            default: break
            }
            switch Shortcuts.action(press, where: { $0 == .keep || $0 == .reject || $0 == .info }) {
            case .keep: if !isRepeat, let c = model.cursor { model.toggle(c, in: s, lib: lib) }
            case .reject: if !isRepeat, let c = model.cursor { model.toggle(c, in: s, lib: lib, keep: false) }
            case .info: if !isRepeat, let c = model.cursor, let set = lib.loaded(c) { lib.inspect(set) }
            default: return .ignored
            }
        }
        return .handled
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "square.stack.3d.down.right").font(.title2).foregroundStyle(Theme.series)
            VStack(alignment: .leading, spacing: 1) {
                Text("Serienaufnahmen").font(.headline)
                Text("Fotos, die kurz hintereinander entstanden sind. Such dir aus, was bleibt.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if model.sessions.count > 1 {
                Picker("Ordner", selection: $model.sessionID) {
                    Text("Alle").tag(String?.none)
                    ForEach(model.sessions) { s in Text("\(s.name) (\(s.series.count))").tag(String?.some(s.id)) }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .disabled(model.working)
                .help("Nur die Serien einer Session zeigen")
            }
            if model.openID == nil { Toggle("Nur offene", isOn: $model.onlyOpen).toggleStyle(.checkbox).fixedSize() }
            Picker("Abstand höchstens", selection: $model.gap) {
                ForEach(BurstSeries.gaps, id: \.self) { g in
                    Text(g == 1 ? "1 Sekunde" : "\(g.formatted()) Sekunden").tag(g)
                }
            }
            .fixedSize()
            .disabled(model.working || model.progress != nil)
            .help("So viel Zeit darf höchstens zwischen zwei Fotos einer Serie liegen. Größer = mehr und längere Serien.")
            Button(model.openID == nil ? "Schließen" : "Alle Serien") { close() }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }

    /// Filter nach Art der Serie, daneben, wie weit die Prüfung ist
    private var kinds: some View {
        let n = lib.cached("seriesKinds-\(model.sessionID ?? "")-\(model.onlyOpen)", lib.contentVersion + lib.ratingVersion + model.version) { model.kindCounts(lib: lib) }
        let shown = BurstSeries.Kind.allCases.filter { $0 != .time || n[$0] != nil || model.kindFilter == $0 }
        return HStack(spacing: Theme.s3) {
            Picker("Art", selection: $model.kindFilter) {
                Text("Alle (\(n.values.reduce(0, +)))").tag(BurstSeries.Kind?.none)
                ForEach(shown, id: \.self) { k in Text("\(k.plural) (\(n[k] ?? 0))").tag(BurstSeries.Kind?.some(k)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(model.working)
            .help("Nur Serien dieser Art zeigen. Stapel und Panoramen erkennt die App nicht immer.")
            if let p = model.lookProgress {
                ProgressView().controlSize(.small)
                Text("Suche Stapel und Panoramen … \(p.done) von \(p.total)").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    @ViewBuilder private var tiles: some View {
        if model.series.isEmpty {
            if model.progress != nil {
                ProgressView("Suche Serien …")
            } else {
                ContentUnavailableView("Keine Serien", systemImage: "checkmark.circle",
                                       description: Text("Hier gibt es keine \(BurstSeries.minShots) Fotos mit so kurzem Abstand. Oben lässt sich der Abstand vergrößern."))
            }
        } else if model.listed.isEmpty {
            ContentUnavailableView("Nichts von dieser Art", systemImage: "square.stack.3d.down.right",
                                   description: Text(model.lookProgress == nil ? "Unter „Alle“ siehst du die übrigen Serien." : "Die App sucht noch danach."))
        } else if model.onlyOpen, model.listed.allSatisfy({ model.isDone($0, lib: lib) }) {
            ContentUnavailableView("Alles durchgesehen", systemImage: "checkmark.circle",
                                   description: Text("Hier ist keine Serie mehr offen. Ohne „Nur offene“ siehst du die erledigten."))
        } else {
            ScrollView {
                VStack(spacing: Theme.s3) {
                    if model.cloudOnly > 0 {
                        HintRow(systemImage: "icloud", tint: .orange,
                                text: String(localized: "\(MediaCount.text(photos: model.cloudOnly, videos: 0)) liegen nur in der Cloud und wurden nicht geprüft."))
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: Theme.s4)], alignment: .leading, spacing: Theme.s4) {
                        ForEach(model.sessions.filter { model.sessionID == nil || $0.id == model.sessionID }) { session in
                            let list = session.series.filter { model.matches($0) && (!model.onlyOpen || !model.isDone($0, lib: lib)) }
                            if !list.isEmpty {
                                Section {
                                    ForEach(list) { s in SeriesTile(model: model, series: s) { model.open(s, lib: lib) } }
                                } header: {
                                    if model.sessions.count > 1 {
                                        HStack(spacing: Theme.s2) {
                                            Image(systemName: "folder").foregroundStyle(.secondary)
                                            Text(session.name).font(.headline).lineLimit(1).truncationMode(.middle)
                                            Text(list.count == 1 ? "1 Serie" : "\(list.count) Serien").foregroundStyle(.secondary).monospacedDigit()
                                            Spacer()
                                        }
                                        .padding(.top, Theme.s2)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(Theme.s1)
            }
        }
    }

    private var footer: some View {
        let rejected = lib.cached("seriesRejected", lib.contentVersion + lib.ratingVersion + model.version) { model.rejected(lib: lib) }
        let open = lib.cached("seriesListed-\(model.sessionID ?? "")-\(model.kindFilter?.rawValue ?? "")", lib.contentVersion + lib.ratingVersion + model.version) {
            model.listed.count { !model.isDone($0, lib: lib) }
        }
        return HStack(spacing: Theme.s3) {
            if model.working { ProgressView().controlSize(.small) }
            Text(model.notice ?? (model.openID == nil ? String(localized: "\(open) offen von \(model.listed.count)") : String(localized: "Hier wird nichts sofort gelöscht, nur aussortiert.")))
                .foregroundStyle(model.notice == nil ? .secondary : .primary).lineLimit(2)
            Spacer(minLength: Theme.s3)
            if model.openID != nil {
                KeyCap(key: "← →", label: "Foto")
                KeyCap(key: "↑ ↓", label: "Serie")
                KeyCap(.keep, label: "behalten")
            }
            KeyCap(key: "⌘Z", label: "rückgängig")
            KeyCap(key: "Esc", label: model.openID == nil ? "schließen" : "alle Serien")
            if model.openID == nil, !rejected.isEmpty {
                Button { Task { await lib.prepareDelete(sets: model.rejected(lib: lib)) } } label: {
                    Label("\(rejected.count) Aussortierte löschen … (\(formatBytes(rejected.reduce(0) { $0 + $1.totalSize })))", systemImage: "trash").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(model.working || lib.isBusy || lib.isOffline)
                .fixedSize()
                .help("Zeigt zuerst, was gelöscht wird. Nur Fotos aus Serien, von denen mindestens eines bleibt, und Serien, die du hier ganz aussortiert hast.")
            }
        }
        .font(.callout)
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }
}

extension BurstSeries.Kind {
    var plural: String {
        switch self {
        case .burst: String(localized: "Serien")
        case .exposure: String(localized: "Belichtungsstapel")
        case .focus: String(localized: "Fokusstapel")
        case .panorama: String(localized: "Panoramen")
        case .time: String(localized: "Zeitraffer, lange belichtet")
        }
    }

    /// Für eine einzelne Serie - nie ganz sicher, deshalb „vielleicht“
    var label: String {
        switch self {
        case .burst: String(localized: "Serie")
        case .exposure: String(localized: "Vielleicht ein Belichtungsstapel")
        case .focus: String(localized: "Vielleicht ein Fokusstapel")
        case .panorama: String(localized: "Vielleicht ein Panorama")
        case .time: String(localized: "Vielleicht ein Zeitraffer oder Stapel")
        }
    }

    var icon: String { self == .panorama ? "pano" : self == .time ? "timelapse" : "square.3.layers.3d" }
}

private func startText(_ s: BurstSeries) -> String {
    Date(timeIntervalSince1970: s.shots[0].time)
        .formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: AppLanguage.locale, timeZone: TimeZone(identifier: "UTC")!))
}

/// Eine Serie als Fotostapel
private struct SeriesTile: View {
    @Environment(Library.self) private var lib
    let model: SeriesModel
    let series: BurstSeries
    let action: () -> Void

    var body: some View {
        let left = model.survivors(series, lib: lib)
        let done = model.isDone(series, lib: lib)
        let lowest = model.lowestRating(series, lib: lib)
        let cover = (left.first { model.reasonToKeep($0, lowest: lowest, lib: lib) != nil } ?? left.first ?? series.shots[0]).id
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.s2) {
                ZStack {
                    ForEach([2, 1], id: \.self) { i in
                        shape.fill(.background.secondary).overlay(shape.strokeBorder(Color.primary.opacity(0.2)))
                            .padding(.horizontal, CGFloat(i) * 7).offset(y: CGFloat(i) * -6)
                    }
                    // Bild als Überlagerung: sonst bestimmt ein Hochformat die Höhe der Kachel
                    shape.fill(.background.secondary).overlay {
                        if let s = lib.loaded(cover) { ThumbnailView(url: s.primary) }
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.2)))
                    .overlay(alignment: .topLeading) { badge(done: done, left: left.count).padding(6) }
                }
                .aspectRatio(3 / 2, contentMode: .fit)
                .padding(.top, 12)
                .opacity(done ? 0.65 : 1)
                Text("\(series.shots.count) Fotos").font(.headline).monospacedDigit()
                Text(startText(series)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(Theme.s3)
            .cardStyle(tint: done ? nil : Theme.series)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? "Serie mit \(series.shots.count) Fotos, \(startText(series)), erledigt" : "Serie mit \(series.shots.count) Fotos, \(startText(series)), offen")
    }

    @ViewBuilder private func badge(done: Bool, left: Int) -> some View {
        if done {
            TagCapsule(text: left == 0 ? String(localized: "alle aussortiert") : left == series.shots.count ? String(localized: "bleibt zusammen") : String(localized: "\(left) behalten"),
                       systemImage: "checkmark", tint: Theme.original, filled: true)
        } else if model.lock(series) != nil {
            TagCapsule(text: model.kind(series).label, systemImage: model.kind(series).icon, tint: .orange, filled: true)
        }
    }
}

/// Ein großes Bild, darunter alle Fotos der Serie. Der Zoom bleibt beim Blättern stehen, so vergleicht man die Schärfe.
private struct SeriesDetail: View {
    @Environment(Library.self) private var lib
    let model: SeriesModel
    let series: BurstSeries
    let zoom: ImageZoom

    var body: some View {
        let kept = model.kept(series, lib: lib)
        let done = model.isDone(series, lib: lib)
        let position = (series.shots.firstIndex { $0.id == model.cursor } ?? 0) + 1
        VStack(spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Button { if let n = model.neighbour(-1) { model.open(n, lib: lib) } } label: { Image(systemName: "chevron.up") }
                    .disabled(model.neighbour(-1) == nil).help("Vorige Serie (↑)").accessibilityLabel("Vorige Serie")
                Button { if let n = model.neighbour(1) { model.open(n, lib: lib) } } label: { Image(systemName: "chevron.down") }
                    .disabled(model.neighbour(1) == nil).help("Nächste Serie (↓)").accessibilityLabel("Nächste Serie")
                Text("Serie \((model.listed.firstIndex { $0.id == series.id } ?? 0) + 1) von \(model.listed.count)").fontWeight(.semibold)
                Text("\(startText(series)) · Foto \(position) von \(series.shots.count)").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Einpassen") { zoom.fit() }.disabled(!zoom.isZoomed)
                Button("100 %") { zoom.setScale(zoom.scaleFor100Percent) }
            }
            .monospacedDigit()
            if let why = model.lock(series), !done {
                HStack {
                    HintRow(systemImage: model.kind(series).icon, tint: .orange,
                            text: String(localized: "\(model.kind(series).label): \(why). Solche Fotos braucht man meist alle zusammen, deshalb ist das Aussortieren gesperrt."))
                    Button(model.kind(series) == .panorama ? "Kein Panorama" : "Kein Stapel") { model.unlock(series) }.help("Sperre für diese Serie aufheben")
                }
            }
            bigImage(kept)
            strip(kept)
            actions(kept, done: done)
        }
        .confirmationDialog("Wirklich die ganze Serie aussortieren?",
                            isPresented: Binding(get: { model.wholeQuestion?.seriesID == series.id }, set: { if !$0 { model.wholeQuestion = nil } }),
                            presenting: model.wholeQuestion) { q in
            Button("Ganze Serie aussortieren", role: .destructive) { Task { await model.rejectWhole(lib: lib, confirmed: q) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { q in
            Text(q.count == 1 ? "1 Foto davon ist zum Behalten markiert, grün, bearbeitet oder hat mehr Sterne als andere. Auch dieses wird aussortiert. Rückgängig geht mit ⌘Z."
                 : "\(q.count) Fotos davon sind zum Behalten markiert, grün, bearbeitet oder haben mehr Sterne als andere. Auch diese werden aussortiert. Rückgängig geht mit ⌘Z.")
        }
    }

    @ViewBuilder private func bigImage(_ kept: Set<String>) -> some View {
        if let shot = series.shots.first(where: { $0.id == model.cursor }), let s = lib.loaded(shot.id) {
            ZoomableImage(url: s.primary, zoom: zoom, fullResolutionOnlyWhenZoomed: true)
                .id(s.id)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if kept.contains(shot.id) {
                            TagCapsule(text: String(localized: "Behalten"), systemImage: "checkmark", tint: Theme.original, filled: true)
                        } else if model.isRejected(shot, lib: lib) {
                            TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                        }
                        if let r = s.rating, r >= 2 { TagCapsule(text: String(repeating: "★", count: r), tint: .gray, filled: true) }
                        if let why = model.reasonToKeep(shot, lowest: model.lowestRating(series, lib: lib), lib: lib) { TagCapsule(text: why, tint: .gray, filled: true) }
                    }
                    .padding(Theme.s2)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(s.displayName).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).hudStyle(radius: Theme.radiusS).padding(Theme.s2)
                }
                .contextMenu {
                    Button("Informationen") { lib.inspect(s) }
                    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([s.primary]) }.disabled(lib.isOffline)
                }
        } else {
            Color.clear
        }
    }

    private func strip(_ kept: Set<String>) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: Theme.s2) {
                    ForEach(series.shots) { shot in
                        StripCell(shot: shot, isCurrent: shot.id == model.cursor, isKept: kept.contains(shot.id),
                                  isRejected: model.isRejected(shot, lib: lib)) {
                            model.cursor = shot.id
                        } toggle: {
                            model.toggle(shot.id, in: series, lib: lib)
                        }
                        .id(shot.id)
                    }
                }
                .padding(3)
            }
            .frame(height: 92)
            .onChange(of: model.cursor, initial: true) { _, c in
                if let c { proxy.scrollTo(c) }
                preload()
            }
        }
    }

    /// Nachbarn schon laden, damit Blättern nicht wartet
    private func preload() {
        guard let i = series.shots.firstIndex(where: { $0.id == model.cursor }) else { return }
        for n in [i + 1, i + 2, i - 1] where series.shots.indices.contains(n) {
            guard let url = lib.loaded(series.shots[n].id)?.primary else { continue }
            Task { _ = await Thumbnails.shared.image(for: url, size: Thumbnails.loupeSize) }
        }
    }

    @ViewBuilder private func actions(_ kept: Set<String>, done: Bool) -> some View {
        let rest = series.shots.filter { !kept.contains($0.id) }
        let bytes = rest.flatMap(\.ids).reduce(Int64(0)) { $0 + (lib.loaded($1)?.totalSize ?? 0) }
        let isKept = model.cursor.map(kept.contains) ?? false
        HStack(spacing: Theme.s3) {
            Text(kept.isEmpty ? "Markiere, was bleiben soll" : "\(kept.count) von \(series.shots.count) bleiben").fontWeight(.semibold).monospacedDigit()
            Spacer()
            Button { if let c = model.cursor { model.toggle(c, in: series, lib: lib) } } label: {
                Label(isKept ? "Nicht behalten" : "Behalten", systemImage: isKept ? "xmark.circle" : "checkmark.circle")
            }
            .help("Dieses Foto behalten oder nicht (\(Shortcuts.label(.keep)))")
            if done {
                Button("Wieder öffnen") { model.reopen(series, lib: lib) }.help("Diese Serie gilt wieder als offen")
            } else {
                Button("Zusammen behalten") { model.keepAll(lib: lib) }.help("Alle Fotos dieser Serie bleiben, sie gilt als erledigt")
            }
            Button { Task { await model.rejectWhole(lib: lib) } } label: { Label("Ganze Serie aussortieren", systemImage: "xmark.bin") }
                .disabled(model.survivors(series, lib: lib).isEmpty || model.lock(series) != nil || lib.isBusy)
                .help("Kein Foto dieser Serie behalten, dann weiter zur nächsten. Gelöscht wird dabei noch nichts.")
            Button { Task { await model.rejectRest(lib: lib) } } label: {
                Label(rest.isEmpty || kept.isEmpty ? "Rest aussortieren" : "Rest aussortieren: \(rest.count) (\(formatBytes(bytes)))", systemImage: "trash").monospacedDigit()
            }
            .buttonStyle(.borderedProminent)
            .disabled(kept.isEmpty || rest.isEmpty || model.lock(series) != nil || lib.isBusy)
            .help("Alle nicht markierten Fotos dieser Serie aussortieren, dann weiter zur nächsten (Eingabetaste)")
        }
        .controlSize(.large)
        .disabled(model.working)
    }
}

private struct StripCell: View {
    @Environment(Library.self) private var lib
    let shot: BurstSeries.Shot
    let isCurrent: Bool
    let isKept: Bool
    let isRejected: Bool
    let select: () -> Void
    let toggle: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        ZStack {
            Color.black.opacity(0.3)
            if let s = lib.loaded(shot.id) { ThumbnailView(url: s.primary).opacity(isRejected && !isKept ? 0.35 : 1) }
        }
        .frame(width: 120, height: 84)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: isCurrent ? 3 : 1))
        .contentShape(shape)
        .onTapGesture(perform: select)
        .overlay(alignment: .topTrailing) {
            Button(action: toggle) {
                Image(systemName: isKept ? "checkmark.circle.fill" : isRejected ? "trash.circle.fill" : "circle")
                    .font(.system(size: 18)).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isKept ? Theme.original : isRejected ? Theme.reject : .black.opacity(0.4))
                    .shadow(radius: 1)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isKept ? "Bleibt. Klicken: nicht behalten" : "Klicken: behalten")
            .accessibilityLabel(isKept ? "Nicht behalten" : "Behalten")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lib.loaded(shot.id)?.displayName ?? "")
    }
}
