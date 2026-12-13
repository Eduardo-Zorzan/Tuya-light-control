import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State and actions for the personal mood tuning window (tasks 9.1 & 9.2).
@MainActor
@Observable
final class MoodTuningViewModel {
    var currentMood: Mood?
    var musicStatus: MusicModeStatus?
    var examples: [MoodExample] = []
    var selectedSource: MoodSourceChoice = .builtin
    var hasPersonalModel: Bool = false
    var personalModelImportedAt: Date?
    var statusMessage: String?
    var comparison: MoodComparison = MoodComparison(
        totalExamples: 0, builtinMAE: nil, modelAllMAE: nil, heldOutCount: 0, modelHeldOutMAE: nil)
    var showDeleteConfirmation = false

    private weak var controller: MusicModeController?

    init(controller: MusicModeController? = nil) {
        self.controller = controller
        refresh()
    }

    func refresh() {
        guard let controller else { return }
        currentMood = controller.currentMood
        selectedSource = controller.moodSourceChoice
        hasPersonalModel = controller.hasPersonalModel
        personalModelImportedAt = controller.personalModelImportedAt
        if let fallback = controller.modelFallbackMessage {
            statusMessage = fallback
        }
        examples = controller.exampleStore.loadAll()
        let predict: (([Float]) -> Mood?)? = controller.personalModel.map { model in
            { emb in model.predict(embedding: emb) }
        }
        comparison = MoodComparison.evaluate(
            examples: examples, predictModel: predict, importedAt: personalModelImportedAt)
    }

    /// Marks the current moment with `mood`. Refuses if music is not playing (waiting/nil).
    @discardableResult
    func mark(mood: Mood) -> Bool {
        guard musicStatus != .waiting && musicStatus != nil else {
            statusMessage = "A música precisa estar tocando para marcar um momento."
            return false
        }
        guard let controller else { return false }
        let features =
            controller.lastFeatureSnapshot
            ?? MoodFeatureSnapshot(
                absoluteDB: -20, onsetDensity: 2, tempoBPM: nil,
                bassDB: -25, midDB: -25, highDB: -30,
                centroidHz: 1500, modeScore: 0, modeConfidence: 0)
        let builtin = controller.lastBuiltinMood ?? FeatureMood().estimate(from: features) ?? Mood(arousal: 0, valence: 0)
        let emb = controller.embeddingProvider?.latest?.embedding
            ?? [Float](repeating: 0, count: EmbeddingProvider.embeddingDimension)
        let tags = controller.embeddingProvider?.latest?.tags
            ?? [Float](repeating: 0, count: EmbeddingProvider.tagDimension)

        let example = MoodExample(
            label: mood,
            embedding: emb,
            tags: tags,
            features: features,
            builtinMood: builtin)
        do {
            try controller.exampleStore.add(example)
            statusMessage = nil
            refresh()
            return true
        } catch {
            statusMessage = "Não foi possível salvar o exemplo."
            return false
        }
    }

    func undoLast() {
        guard let controller else { return }
        try? controller.exampleStore.undoLast()
        statusMessage = nil
        refresh()
    }

    func deleteAll() {
        guard let controller else { return }
        try? controller.exampleStore.deleteAll()
        statusMessage = nil
        refresh()
    }

    func exportExamples() {
        guard let controller else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mood-examples.jsonl"
        panel.allowedContentTypes = [.json, .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try controller.exampleStore.export(to: url)
                statusMessage = "Exemplos exportados."
            } catch {
                statusMessage = "Falha ao exportar exemplos."
            }
        }
    }

    func importModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Escolha o arquivo MoodHead.mlpackage gerado pelo train.py"
        if panel.runModal() == .OK, let url = panel.url {
            importModel(from: url)
        }
    }

    func importModel(from url: URL) {
        guard let controller else { return }
        do {
            try controller.importPersonalModel(from: url)
            statusMessage = "Modelo importado com sucesso."
            refresh()
        } catch {
            statusMessage = "Arquivo incompatível: escolha um modelo de humor válido."
        }
    }

    func selectSource(_ choice: MoodSourceChoice) {
        controller?.setMoodSource(choice)
        refresh()
    }
}

/// 2D mood pad: valence on X (−1 dark to +1 bright), arousal on Y (−1 calm at bottom to +1 energetic at top).
struct MoodPadView: View {
    let currentMood: Mood?
    let onMark: (Mood) -> Void
    @State private var hoveredMood: Mood?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack {
                    Canvas { context, size in
                        let cols = 24
                        let rows = 24
                        let cw = size.width / CGFloat(cols)
                        let ch = size.height / CGFloat(rows)
                        for r in 0..<rows {
                            for c in 0..<cols {
                                let valence = (Double(c) + 0.5) / Double(cols) * 2.0 - 1.0
                                let arousal = 1.0 - (Double(r) + 0.5) / Double(rows) * 2.0
                                let color = Self.previewColor(for: Mood(arousal: arousal, valence: valence))
                                let rect = CGRect(x: CGFloat(c) * cw, y: CGFloat(r) * ch, width: cw + 1, height: ch + 1)
                                context.fill(Path(rect), with: .color(color))
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.2), lineWidth: 1))

                    // Corner labels
                    VStack {
                        HStack {
                            Text("Intenso · Escuro").font(.caption2).foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Text("Intenso · Brilhante").font(.caption2).foregroundStyle(.white.opacity(0.85))
                        }
                        Spacer()
                        HStack {
                            Text("Calmo · Escuro").font(.caption2).foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Text("Calmo · Brilhante").font(.caption2).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .padding(8)
                    .allowsHitTesting(false)

                    // Live mood marker
                    if let mood = currentMood {
                        let x = (mood.valence + 1.0) / 2.0 * geo.size.width
                        let y = (1.0 - mood.arousal) / 2.0 * geo.size.height
                        Circle()
                            .fill(.white)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(.black.opacity(0.7), lineWidth: 2))
                            .shadow(radius: 3)
                            .position(x: x, y: y)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        hoveredMood = Self.mood(at: loc, in: geo.size)
                    case .ended:
                        hoveredMood = nil
                    }
                }
                .onTapGesture { loc in
                    onMark(Self.mood(at: loc, in: geo.size))
                }
            }
            .frame(height: 210)

            HStack {
                if let hovered = hoveredMood {
                    Circle()
                        .fill(Self.previewColor(for: hovered))
                        .frame(width: 10, height: 10)
                    Text(String(format: "Prévia: energia %.2f, brilho %.2f", hovered.arousal, hovered.valence))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Clique no painel para marcar o humor da música atual")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    static func mood(at point: CGPoint, in size: CGSize) -> Mood {
        guard size.width > 0, size.height > 0 else { return Mood(arousal: 0, valence: 0) }
        let valence = (point.x / size.width) * 2.0 - 1.0
        let arousal = 1.0 - (point.y / size.height) * 2.0
        return Mood(arousal: arousal, valence: valence)
    }

    static func previewColor(for mood: Mood) -> Color {
        let palette = MoodPalette.palette(for: mood)
        let hue = palette.hueCenter / 360.0
        let sat = (palette.saturation.lowerBound + palette.saturation.upperBound) / 2.0
        return Color(hue: hue, saturation: sat, brightness: 0.85)
    }
}

/// Main SwiftUI content of the tuning window (all labels in Portuguese).
struct MoodTuningView: View {
    @Bindable var vm: MoodTuningViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Ajustar Humor da Música")
                    .font(.headline)
                Spacer()
                Text("\(vm.examples.count) exemplos")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            MoodPadView(currentMood: vm.currentMood) { mood in
                _ = vm.mark(mood: mood)
            }

            if let msg = vm.statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button("Desfazer") { vm.undoLast() }
                    .disabled(vm.examples.isEmpty)
                Button("Exportar") { vm.exportExamples() }
                    .disabled(vm.examples.isEmpty)
                Spacer()
                Button("Apagar tudo", role: .destructive) { vm.showDeleteConfirmation = true }
                    .disabled(vm.examples.isEmpty)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Fonte de humor:")
                        .font(.subheadline.weight(.medium))
                    Picker("", selection: Binding(
                        get: { vm.selectedSource },
                        set: { vm.selectSource($0) }
                    )) {
                        Text("Integrado").tag(MoodSourceChoice.builtin)
                        Text("Meu modelo").tag(MoodSourceChoice.personal)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    Spacer()
                    Button("Importar modelo…") { vm.importModel() }
                }

                if vm.hasPersonalModel, let date = vm.personalModelImportedAt {
                    Text("Meu modelo importado em \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let builtinMAE = vm.comparison.builtinMAE {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "Erro médio (Integrado): %.3f", builtinMAE))
                            .font(.caption)
                        if let heldOut = vm.comparison.modelHeldOutMAE {
                            Text(String(format: "Erro médio (Meu modelo, novos): %.3f (%d marcas)", heldOut, vm.comparison.heldOutCount))
                                .font(.caption)
                        }
                        if let allModel = vm.comparison.modelAllMAE {
                            Text(String(format: "Erro médio (Meu modelo, todos): %.3f", allModel))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 440)
        .confirmationDialog("Apagar todos os exemplos?", isPresented: $vm.showDeleteConfirmation) {
            Button("Apagar tudo", role: .destructive) { vm.deleteAll() }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Manages the standalone `NSWindow` for the tuning UI.
@MainActor
final class MoodTuningWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    func show(viewModel: MoodTuningViewModel) {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: MoodTuningView(vm: viewModel))
        let win = NSWindow(contentViewController: hosting)
        win.title = "Ajustar Modo Música"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
