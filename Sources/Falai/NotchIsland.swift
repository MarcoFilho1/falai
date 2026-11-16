import AppKit
import SwiftUI

/// O que a ilha mostra.
enum IslandContent: Equatable {
    /// Ouvindo; `text` nil = ainda não saiu palavra ("Ouvindo…").
    case listening(text: String?)
    /// Parou de ouvir, falta o texto final; mostra a última prévia.
    case finishing(text: String?)
    /// Texto final (só quando difere da última prévia).
    case final(String)
    /// Algo deu errado (microfone, modelo, trecho que não transcreveu).
    case problem(String)
    /// Aviso neutro, ex.: "Copiado — entrada protegida ativa".
    case notice(String)
}

/// Onde e com que medidas a ilha aparece numa tela.
struct IslandGeometry: Equatable {
    /// A tela tem notch: a ilha sai dele, encostada no topo.
    var hasNotch = false
    var notchWidth: CGFloat = 180
    var notchHeight: CGFloat = 32
    /// Largura máxima do texto (a ilha inteira fica em ~560 pt ou 45% da tela).
    var maxTextWidth: CGFloat = 480
}

@MainActor
final class IslandModel: ObservableObject {
    @Published var content: IslandContent = .listening(text: nil)
    @Published var expanded = false
    @Published var geometry = IslandGeometry()
    @Published var reduceMotion = false
}

/// Nível do microfone (0…1) à parte: muda 20 vezes por segundo sem remontar o texto.
@MainActor
final class IslandLevel: ObservableObject {
    @Published var value: CGFloat = 0
}

/// Janela da ilha: sem borda, não ativa o app, nunca vira janela-chave, deixa o clique
/// passar (o foco e o mouse continuam com o app em que a pessoa está).
private final class IslandWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Transcrição ao vivo saindo do notch, no estilo "Dynamic Island".
///
/// A janela é transparente, fixa e maior que a ilha; quem cresce e encolhe (com mola)
/// é o desenho dentro dela. Sem notch (monitor externo), vira uma pílula preta no topo
/// da tela, logo abaixo da barra de menus.
@MainActor
final class NotchIsland {
    private static let maxIslandWidth: CGFloat = 560
    private static let panelSlack: CGFloat = 80   // sombra + orelhas do notch
    private static let panelHeight: CGFloat = 170

    private let panel: IslandWindow
    private let model = IslandModel()
    let level = IslandLevel()
    /// QA (`--tela-notch`): usa a tela com notch, se houver, em vez da janela em foco.
    var preferNotchScreen = false
    private var collapseGeneration = 0
    private(set) var isVisible = false

    init() {
        panel = IslandWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: Self.panelHeight),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar // por cima da barra de menus, encostado no notch
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // a sombra é desenhada na ilha, não na janela transparente
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.title = "Falaí"
        panel.contentView = NSHostingView(rootView: IslandView(model: model, level: level))
    }

    /// Mostra (ou troca o conteúdo). Ao aparecer, e com `reposition`, escolhe a tela:
    /// a da janela em foco, senão a do mouse, senão a principal.
    func show(_ content: IslandContent, reposition: Bool = false) {
        collapseGeneration += 1
        if !isVisible || reposition {
            let notched = preferNotchScreen ? NSScreen.screens.first { $0.safeAreaInsets.top > 0 } : nil
            place(on: notched ?? Self.targetScreen())
        }
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.content = content
        guard !model.expanded else { return }
        isVisible = true
        panel.orderFrontRegardless()
        // Um ciclo depois, para a mola partir do tamanho do notch já desenhado.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.expanded = true
        }
    }

    /// Volta para dentro do notch e some.
    func hide() {
        guard isVisible else { return }
        isVisible = false
        level.value = 0
        model.expanded = false
        collapseGeneration += 1
        let generation = collapseGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.collapseGeneration == generation, !self.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }

    /// Avisa o VoiceOver (a ilha não recebe foco, então não seria lida sozinha).
    func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: - Tela e posição

    private func place(on screen: NSScreen) {
        let frame = screen.frame
        var geometry = IslandGeometry()
        let islandWidth = min(Self.maxIslandWidth, frame.width * 0.45)
        geometry.maxTextWidth = islandWidth - IslandView.chromeWidth
        // O notch é sempre centrado na tela; a largura sai das áreas livres dos lados
        // (só larguras: vale com as áreas em coordenadas globais ou da tela).
        let centerX = frame.midX
        var top = screen.visibleFrame.maxY - 8 // sem notch: logo abaixo da barra de menus
        if screen.safeAreaInsets.top > 0 {
            geometry.hasNotch = true
            geometry.notchHeight = screen.safeAreaInsets.top
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                let width = frame.width - left.width - right.width
                if width > 0 { geometry.notchWidth = width }
            }
            top = frame.maxY
        }
        model.geometry = geometry
        let width = islandWidth + Self.panelSlack
        panel.setFrame(NSRect(x: centerX - width / 2, y: top - Self.panelHeight,
                              width: width, height: Self.panelHeight), display: false)
    }

    /// A tela da janela em foco (pela lista de janelas, sem Acessibilidade), senão a do
    /// mouse, senão a principal.
    private static func targetScreen() -> NSScreen {
        let screens = NSScreen.screens
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           pid != ProcessInfo.processInfo.processIdentifier,
           let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]],
           let window = list.first(where: {
               ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
           }),
           let boundsDict = window[kCGWindowBounds as String] as CFTypeRef?,
           let bounds = CGRect(dictionaryRepresentation: boundsDict as! CFDictionary),
           let primary = screens.first {
            // Lista usa origem no topo da tela principal; AppKit, embaixo.
            let center = CGPoint(x: bounds.midX, y: primary.frame.maxY - bounds.midY)
            if let screen = screens.first(where: { $0.frame.contains(center) }) { return screen }
        }
        let mouse = NSEvent.mouseLocation
        if let screen = screens.first(where: { $0.frame.contains(mouse) }) { return screen }
        return NSScreen.main ?? screens[0]
    }
}

// MARK: - Desenho

struct IslandView: View {
    @ObservedObject var model: IslandModel
    /// Não observado aqui: só as barras observam o nível (20×/s); o texto não é remedido.
    let level: IslandLevel

    static let fontSize: CGFloat = 13
    static let maxLines = 2
    static let horizontalPadding: CGFloat = 18
    static let glyphWidth: CGFloat = 18
    static let glyphGap: CGFloat = 9
    /// Tudo na largura da ilha que não é texto.
    static let chromeWidth = horizontalPadding * 2 + glyphWidth + glyphGap
    private static let ear: CGFloat = 7

    var body: some View {
        let g = model.geometry
        let layout = Self.fit(text, keepEnd: keepsEnd, maxWidth: g.maxTextWidth)
        let contentWidth = layout.width + Self.chromeWidth
        let openWidth = max(contentWidth, g.hasNotch ? g.notchWidth + 56 : 0)
        let grown = model.expanded || model.reduceMotion
        let radius: CGFloat = g.hasNotch ? 20 : 18

        VStack(spacing: 0) {
            if g.hasNotch { Color.clear.frame(height: g.notchHeight) }
            HStack(alignment: .top, spacing: Self.glyphGap) {
                glyph.frame(width: Self.glyphWidth, height: 16)
                Text(layout.text)
                    .font(.system(size: Self.fontSize))
                    .foregroundStyle(Color.white.opacity(isPlaceholder ? 0.62 : 0.94))
                    .frame(width: layout.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    // Texto troca na hora (sem esmaecer um sobre o outro); só a ilha anda com mola.
                    .transaction { $0.animation = nil }
            }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.top, g.hasNotch ? 5 : 9)
            .padding(.bottom, g.hasNotch ? 13 : 9)
            .opacity(model.expanded ? 1 : 0)
            .animation(.easeOut(duration: model.expanded ? 0.22 : 0.08), value: model.expanded)
        }
        // Com notch, encolhe de volta para o tamanho dele; sem notch, a pílula recua e esmaece.
        .frame(width: grown || !g.hasNotch ? openWidth : g.notchWidth,
               height: grown || !g.hasNotch ? nil : g.notchHeight, alignment: .top)
        // Camada única recortada pela ilha: o texto (que troca sem animação) nunca vaza
        // para fora enquanto o fundo ainda está crescendo com a mola.
        .compositingGroup()
        .mask(IslandShape(ear: 0, radius: g.hasNotch ? radius : 17, roundTop: !g.hasNotch))
        .background(
            IslandShape(ear: g.hasNotch ? Self.ear : 0, radius: g.hasNotch ? radius : 17, roundTop: !g.hasNotch)
                .fill(Color.black)
                .padding(.horizontal, g.hasNotch ? -Self.ear : 0)
                .shadow(color: .black.opacity(model.expanded ? 0.28 : 0), radius: 14, y: 6)
        )
        .scaleEffect(g.hasNotch || grown ? 1 : 0.86, anchor: .top)
        .opacity(model.reduceMotion ? (model.expanded ? 1 : 0) : (g.hasNotch || model.expanded ? 1 : 0))
        .animation(model.reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.42, dampingFraction: 0.8),
                   value: model.expanded)
        .animation(model.reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1), value: layout.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark) // preta como o notch nos dois temas
        .accessibilityElement(children: .combine)
        .accessibilityLabel(layout.text)
    }

    private var isPlaceholder: Bool {
        switch model.content {
        case .listening(let text), .finishing(let text): return text == nil
        default: return false
        }
    }

    private var keepsEnd: Bool {
        switch model.content {
        case .problem, .notice: return false
        default: return true
        }
    }

    private var text: String {
        switch model.content {
        case .listening(let text): return text ?? "Ouvindo…"
        case .finishing(let text): return text ?? "Transcrevendo…"
        case .final(let text), .problem(let text), .notice(let text): return text
        }
    }

    @ViewBuilder private var glyph: some View {
        switch model.content {
        case .listening:
            LiveLevelBars(level: level)
        case .finishing:
            LevelBars(level: 0, active: false)
        case .final:
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.7))
        case .problem:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemOrange))
        case .notice:
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7))
        }
    }

    /// Mede com a mesma fonte do `Text`: largura = a do texto numa linha, até `maxWidth`;
    /// se passar de 2 linhas, tira palavras do começo e põe "…" (o fim é o mais novo).
    static func fit(_ text: String, keepEnd: Bool, maxWidth: CGFloat) -> (text: String, width: CGFloat) {
        let font = NSFont.systemFont(ofSize: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func size(_ s: String, width: CGFloat) -> CGSize {
            NSAttributedString(string: s, attributes: attributes).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        }
        let oneLine = ceil(size(text, width: .greatestFiniteMagnitude).width) + 1
        guard oneLine > maxWidth else { return (text, oneLine) }
        guard keepEnd else { return (text, maxWidth) }
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let limit = lineHeight * CGFloat(maxLines) + 2
        var words = text.split(separator: " ", omittingEmptySubsequences: true)
        var shown = text
        while words.count > 1, ceil(size(shown, width: maxWidth).height) > limit {
            // Tira várias palavras por vez em textos longos, uma por vez perto do limite.
            words.removeFirst(max(1, (words.count - 40) / 2))
            shown = "…" + words.joined(separator: " ")
        }
        return (shown, maxWidth)
    }
}

/// Fundo da ilha: cantos de baixo arredondados e, no notch, duas "orelhas" côncavas no
/// topo que fundem a ilha com a borda da tela, como o próprio notch. Sem notch, pílula.
private struct IslandShape: Shape {
    var ear: CGFloat
    var radius: CGFloat
    var roundTop: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, rect.height / 2, (rect.width - 2 * ear) / 2)
        guard r >= 0, rect.width > 2 * ear else { return p }
        let left = rect.minX + ear, right = rect.maxX - ear
        if roundTop {
            p.addRoundedRect(in: CGRect(x: left, y: rect.minY, width: right - left, height: rect.height),
                             cornerSize: CGSize(width: r, height: r), style: .continuous)
            return p
        }
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        if ear > 0 {
            p.addQuadCurve(to: CGPoint(x: left, y: rect.minY + ear), control: CGPoint(x: left, y: rect.minY))
        }
        p.addLine(to: CGPoint(x: left, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: left + r, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        p.addLine(to: CGPoint(x: right - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - r), control: CGPoint(x: right, y: rect.maxY))
        p.addLine(to: CGPoint(x: right, y: rect.minY + ear))
        if ear > 0 {
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        }
        p.closeSubpath()
        return p
    }
}

/// Única view que observa o nível do microfone.
private struct LiveLevelBars: View {
    @ObservedObject var level: IslandLevel

    var body: some View { LevelBars(level: level.value, active: true) }
}

/// Quatro barras brancas que sobem com a voz; paradas e apagadas quando não está ouvindo.
private struct LevelBars: View {
    let level: CGFloat
    let active: Bool

    private static let weights: [CGFloat] = [0.55, 1.0, 0.75, 0.4]
    private static let minHeight: CGFloat = 3
    private static let maxHeight: CGFloat = 14

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Self.weights.indices, id: \.self) { i in
                Capsule().frame(width: 2.5, height: height(Self.weights[i]))
            }
        }
        .foregroundStyle(Color.white.opacity(active ? 0.92 : 0.35))
        .animation(.easeOut(duration: 0.09), value: level)
    }

    private func height(_ weight: CGFloat) -> CGFloat {
        Self.minHeight + (Self.maxHeight - Self.minHeight) * min(max(level * weight, 0), 1)
    }
}
