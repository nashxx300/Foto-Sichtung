import FotoSichtungCore
import SwiftUI

/// Die drei Schritte der Aufräum-Pipeline (wie in aufraeum-webapp/). Ruft die unveränderten
/// Skripte aus trash-review-tool/ auf - build_app.sh kopiert sie in Contents/Resources.
enum PipelineStep: String, CaseIterable, Identifiable {
    case moveOneStar = "move_one_star_to_session_trash"
    case collectTrash = "collect_trash"
    case deleteOneStar = "delete_one_star"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .moveOneStar: String(localized: "1★ in Session-Trash verschieben")
        case .collectTrash: String(localized: "Trash sichten (sammeln)")
        case .deleteOneStar: String(localized: "1★ aus Sichtung löschen")
        }
    }

    var icon: String {
        switch self {
        case .moveOneStar: "tray.and.arrow.down"
        case .collectTrash: "square.stack.3d.down.right"
        case .deleteOneStar: "trash"
        }
    }

    var info: String {
        switch self {
        case .moveOneStar:
            String(localized: "Verschiebt alle 1★-Sets aus Capture/Selects/Output im Archiv in den Trash-Ordner ihrer eigenen Session. Vorher alle Fotoprogramme schließen, die das Archiv geöffnet haben.")
        case .collectTrash:
            String(localized: "Kopiert alle Trash-Ordner des Archivs nach _Trash_Sichtung (Originale bleiben). Danach _Trash_Sichtung hier in der App öffnen und bewerten.")
        case .deleteOneStar:
            String(localized: "Verschiebt alle 1★-Sets aus _Trash_Sichtung in den macOS-Papierkorb.")
        }
    }

    var hasDryRun: Bool { self != .collectTrash }

    var applyLabel: String {
        switch self {
        case .moveOneStar: String(localized: "Jetzt verschieben")
        case .collectTrash: String(localized: "Start")
        case .deleteOneStar: String(localized: "Jetzt löschen")
        }
    }

    var scriptURL: URL? {
        if let u = Bundle.main.url(forResource: rawValue, withExtension: "sh") { return u }
        // Start ohne App-Bundle (swift run): Skripte direkt aus dem Repo
        let u = repoDirectory.appendingPathComponent("trash-review-tool/\(rawValue).sh")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}

struct PipelineSheet: View {
    let step: PipelineStep
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    @State private var output = ""
    @State private var running = false
    @State private var dryRunOK = false
    @State private var onlyCurrentFolder = false

    /// Destruktive Schritte (verschieben/löschen) rot, Sammeln neutral
    private var tint: Color { step.hasDryRun ? Theme.reject : .accentColor }

    /// Letzte Ausgabezeile = Zusammenfassung der Skripte (TROCKENLAUF: … / FERTIG: …)
    private var summary: String? {
        output.split(whereSeparator: \.isNewline).last
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            // Kopf: Symbol, Titel, Beschreibung
            HStack(alignment: .top, spacing: Theme.s3) {
                Image(systemName: step.icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 48, height: 48)
                    .background(tint.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                VStack(alignment: .leading, spacing: Theme.s1) {
                    Text(step.title).font(.title2.weight(.semibold))
                    Text(step.info).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            if step == .moveOneStar, lib.rootIsInArchive, let root = lib.root {
                Toggle("Nur aktueller Ordner (\(root.lastPathComponent))", isOn: $onlyCurrentFolder)
                    .onChange(of: onlyCurrentFolder) { dryRunOK = false }
                    .padding(.horizontal, Theme.s3)
                    .padding(.vertical, Theme.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle()
            }

            if step == .moveOneStar, lib.rootIsInArchive, let text = lib.excludedText {
                HintRow(systemImage: "exclamationmark.triangle", tint: .orange,
                        text: String(localized: "\(text). Das gilt hier nicht: Dieser Schritt nimmt auch die abgewählten Ordner mit."))
            }

            // Ausgabe der Skripte als Karte
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.s2) {
                    Label("Ausgabe", systemImage: "terminal")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if running {
                        ProgressView().controlSize(.small)
                        Text("läuft …").font(.caption).foregroundStyle(.secondary)
                    } else if dryRunOK {
                        TagCapsule(text: String(localized: "Trockenlauf ok"), systemImage: "checkmark", tint: .green)
                    } else if step.hasDryRun && output.isEmpty {
                        TagCapsule(text: String(localized: "Zuerst Trockenlauf"), systemImage: "eye", tint: .secondary)
                    }
                }
                .padding(.horizontal, Theme.s3)
                .padding(.vertical, Theme.s2)

                Divider()

                ScrollView {
                    Text(output.isEmpty ? String(localized: "Noch nicht ausgeführt.") : output)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.s3)
                }
                .frame(height: 260)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6))

                if let summary, !running {
                    Divider()
                    Text(summary)
                        .font(.callout.weight(.semibold))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.s3)
                        .padding(.vertical, Theme.s2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous))
            .cardStyle(radius: Theme.radiusL)

            HStack(spacing: Theme.s2) {
                if step != .moveOneStar {
                    Button("_Trash_Sichtung hier öffnen") {
                        lib.open(Library.review)
                        dismiss()
                    }
                    .disabled(running)
                }
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                if step.hasDryRun {
                    Button("Trockenlauf") { run(apply: false) }
                        .buttonStyle(.bordered)
                        .disabled(running)
                    Button(step.applyLabel, role: .destructive) { run(apply: true) }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.reject)
                        .disabled(running || !dryRunOK)
                } else {
                    Button(step.applyLabel) { run(apply: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(running)
                }
            }
            .controlSize(.large)
        }
        .padding(Theme.s5)
        .frame(width: 640)
    }

    private func run(apply: Bool) {
        guard let script = step.scriptURL else {
            output = String(localized: "Skript \(step.rawValue).sh nicht gefunden.")
            return
        }
        var arguments = [script.path]
        if apply { arguments.append("--apply") }
        if step == .moveOneStar, onlyCurrentFolder, let root = lib.root { arguments += ["--dir", root.path] }
        let args = arguments
        running = true
        dryRunOK = false
        Task {
            let r = await Task.detached { Shell.run("/bin/bash", args) }.value
            output = r.output.isEmpty ? (r.ok ? String(localized: "Fertig.") : String(localized: "Fehler ohne Ausgabe.")) : r.output
            running = false
            dryRunOK = !apply && r.ok
            if apply || step == .collectTrash { lib.rescan() }
        }
    }
}
