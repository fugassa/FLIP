import AppKit
import Combine
import SwiftUI

/// Colori della ruota di Windows (Wheel.cs), più quelli della finestra di rilascio.
enum Palette {
    static let disk = NSColor(srgbRed: 24 / 255, green: 26 / 255, blue: 28 / 255, alpha: 214 / 255)
    static let diskStroke = NSColor(srgbRed: 128 / 255, green: 131 / 255, blue: 124 / 255, alpha: 145 / 255)
    static let restTop = NSColor(srgbRed: 73 / 255, green: 77 / 255, blue: 76 / 255, alpha: 200 / 255)
    static let restBottom = NSColor(srgbRed: 44 / 255, green: 48 / 255, blue: 48 / 255, alpha: 190 / 255)
    static let sectorStroke = NSColor(srgbRed: 130 / 255, green: 133 / 255, blue: 124 / 255, alpha: 140 / 255)
    static let fanStroke = NSColor(srgbRed: 130 / 255, green: 133 / 255, blue: 124 / 255, alpha: 180 / 255)
    /// Riempimento dello spicchio sotto il cursore.
    static let hover = NSColor(srgbRed: 255 / 255, green: 112 / 255, blue: 12 / 255, alpha: 1)
    /// FlipAccent: bagliore e bordo del gruppo aperto.
    static let flipAccent = NSColor(srgbRed: 255 / 255, green: 122 / 255, blue: 24 / 255, alpha: 1)
    static let expandedStroke = NSColor(srgbRed: 255 / 255, green: 122 / 255, blue: 24 / 255, alpha: 230 / 255)
    static let progressTrack = NSColor(white: 1, alpha: 55 / 255)
    static let progressArc = NSColor(srgbRed: 255 / 255, green: 136 / 255, blue: 24 / 255, alpha: 1)
    static let progressRay = NSColor(srgbRed: 255 / 255, green: 165 / 255, blue: 60 / 255, alpha: 170 / 255)
    static let progressTip = NSColor(srgbRed: 255 / 255, green: 210 / 255, blue: 130 / 255, alpha: 1)

    // Finestra di rilascio (SwiftUI).
    static let ring = Color(red: 20 / 255, green: 22 / 255, blue: 25 / 255).opacity(0.94)
    static let accent = Color(red: 255 / 255, green: 122 / 255, blue: 24 / 255)
    static let secondaryText = Color.white.opacity(0.62)
}

/// Un valore che va da `from` a `to` nel tempo, calcolato al momento del disegno.
struct Tween {
    var from: CGFloat = 0
    var to: CGFloat = 0
    var start: CFTimeInterval = 0
    var duration: CFTimeInterval = 0.0001

    func value(_ now: CFTimeInterval) -> CGFloat {
        let t = min(max((now - start) / duration, 0), 1)
        return from + (to - from) * CGFloat(Ease.cubicOut(t))
    }

    func finished(_ now: CFTimeInterval) -> Bool { now >= start + duration }

    mutating func retarget(_ target: CGFloat, now: CFTimeInterval, duration: CFTimeInterval) {
        guard target != to else { return }
        from = value(now)
        to = target
        start = now
        self.duration = duration
    }
}

/// Le curve di WPF usate dalla ruota di Windows.
enum Ease {
    static func cubicOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

    /// BackEase EaseOut con Amplitude 0.25: supera di poco l'arrivo e torna indietro.
    static func backOut(_ t: Double) -> Double {
        let u = 1 - t
        return 1 - (u * u * u - u * 0.25 * sin(.pi * u))
    }

    static func progress(_ now: CFTimeInterval, start: CFTimeInterval, duration: CFTimeInterval) -> Double {
        min(max((now - start) / duration, 0), 1)
    }
}

/// La ruota: disegnata con Core Graphics su fondo trasparente, nelle unità di Windows (centro 300, scala 320/420).
/// Riceve mouse e trascinamenti: passando sopra uno spicchio si accende, rilasciando o facendo clic converte.
@MainActor
final class WheelView: NSView {
    let model: WheelModel
    /// Anteprime: tutto già fermo, nessun timer.
    var staticRender = false
    /// File trascinati sulla ruota diversi da quelli per cui è aperta: la ruota si riapre con quelli.
    var onOtherFiles: (([URL]) -> Void)?
    /// Il trascinamento è uscito dalla ruota o è finito senza una scelta.
    var onDragLeft: (() -> Void)?

    private var subscription: AnyCancellable?
    private var timer: Timer?
    private var cascadeStart: CFTimeInterval?
    private var hover: [Int: Tween] = [:]
    private var childHover: [Int: Tween] = [:]
    private var fanIndex: Int?
    private var fanOpenedAt: CFTimeInterval = 0
    private var displayedPercent: Double = 4
    private var targetPercent: Double = 12
    private var lastProgressStep: CFTimeInterval = 0
    private var trackingArea: NSTrackingArea?

    init(model: WheelModel) {
        self.model = model
        let side = WheelGeometry.panelSide
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        registerForDraggedTypes([.fileURL])
        subscription = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.modelChanged() } }
        modelChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var now: CFTimeInterval { staticRender ? CACurrentMediaTime() + 1000 : CACurrentMediaTime() }

    // MARK: Stato e animazioni

    private func modelChanged() {
        let time = staticRender ? 0 : CACurrentMediaTime()
        let instant = staticRender ? 0.0001 : 0.11
        if cascadeStart == nil, model.phase != .loading { cascadeStart = time }

        for index in model.slots.indices {
            let active = model.hovered == index && model.hoveredChild == nil && model.phase == .choosing
            var tween = hover[index] ?? Tween()
            tween.retarget(active ? 1 : 0, now: time, duration: instant)
            hover[index] = tween
        }
        if model.expanded != fanIndex {
            fanIndex = model.expanded
            fanOpenedAt = time
            childHover = [:]
        }
        if let fan = model.fan {
            for child in 0..<fan.count {
                var tween = childHover[child] ?? Tween()
                tween.retarget(model.hoveredChild == child ? 1 : 0, now: time, duration: instant)
                childHover[child] = tween
            }
        }
        switch model.phase {
        case .converting(let progress):
            targetPercent = max(targetPercent, min(progress * 100, 99))
        case .done:
            displayedPercent = 100
        default:
            break
        }
        needsDisplay = true
        startTimerIfNeeded()
    }

    private func startTimerIfNeeded() {
        guard !staticRender, timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        lastProgressStep = CACurrentMediaTime()
    }

    private func tick() {
        let time = CACurrentMediaTime()
        if case .converting = model.phase {
            // Come su Windows ogni 50 ms recupera il valore vero e, tra un aggiornamento e l'altro, avanza piano da
            // solo; ma solo poco oltre il valore vero (un terzo di quel che manca), non fino al 96%: con un PDF
            // lungo la ruota resterebbe ferma lì per minuti mentre il lavoro va avanti.
            let ceiling = min(96, targetPercent + max(8, (100 - targetPercent) * 0.3))
            while time - lastProgressStep >= 0.05 {
                lastProgressStep += 0.05
                if displayedPercent < targetPercent {
                    displayedPercent = min(targetPercent, displayedPercent + max(0.8, (targetPercent - displayedPercent) * 0.28))
                } else if displayedPercent < ceiling {
                    displayedPercent += (ceiling - displayedPercent) * 0.022
                }
            }
        } else {
            lastProgressStep = time
        }
        needsDisplay = true
        if !isAnimating(time) {
            timer?.invalidate()
            timer = nil
        }
    }

    private func isAnimating(_ time: CFTimeInterval) -> Bool {
        if case .converting = model.phase { return true }
        if model.phase == .loading { return false }
        if let cascadeStart, time < cascadeStart + Double(model.slots.count) * 0.019 + 0.12 { return true }
        if let fan = model.fan, time < fanOpenedAt + Double(fan.count) * 0.022 + 0.17 { return true }
        return hover.values.contains { !$0.finished(time) } || childHover.values.contains { !$0.finished(time) }
    }

    // MARK: Disegno

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let time = now
        context.clear(bounds)
        context.saveGState()
        context.scaleBy(x: WheelGeometry.scale, y: WheelGeometry.scale)

        drawDisk(context)
        drawPrimarySectors(context, time)
        drawFan(context, time)
        drawProgress(context, time)
        drawCenterText()

        context.restoreGState()
    }

    private func drawDisk(_ context: CGContext) {
        let r = WheelGeometry.diskRadius
        let c = WheelGeometry.center
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        context.setFillColor(Palette.disk.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(Palette.diskStroke.cgColor)
        context.setLineWidth(1.4)
        context.strokeEllipse(in: rect.insetBy(dx: 0.7, dy: 0.7))
    }

    /// Lo spicchio acceso durante la conversione: quello del formato scelto o il gruppo che lo contiene.
    private var chosenIndex: Int? {
        guard let chosen = model.chosen else { return nil }
        return model.slots.firstIndex { $0.format == chosen || $0.children.contains(chosen) }
    }

    private func drawPrimarySectors(_ context: CGContext, _ time: CFTimeInterval) {
        let count = model.slots.count
        guard count > 0 else { return }
        let busy = model.phase != .choosing && model.phase != .loading
        let lit = busy ? chosenIndex : model.hovered
        // Quello acceso per ultimo, così il bagliore passa sopra ai vicini.
        let order = (0..<count).filter { $0 != lit } + (lit.map { [$0] } ?? [])
        let span = WheelGeometry.span(count)

        for index in order {
            let mid = Double(index) * span
            let reveal = cascadeAmount(index, time)
            let isLit = index == lit
            let glowing = isLit && !busy && model.hoveredChild == nil
            let shift = (hover[index]?.value(time) ?? 0) * WheelGeometry.hoverShift
            let direction = WheelGeometry.outward(mid)
            let isExpandedParent = !busy && model.fan != nil && model.expanded == index

            context.saveGState()
            context.setAlpha((busy && !isLit ? 0.22 : 1) * reveal)
            scaleAroundCenter(context, 0.88 + 0.12 * reveal)
            context.translateBy(x: direction.dx * shift, y: direction.dy * shift)
            let path = Self.primarySector(index, count)
            fill(context, path, lit: isLit, glow: glowing)
            stroke(context, path, color: isExpandedParent ? Palette.expandedStroke : Palette.sectorStroke,
                   width: isExpandedParent ? 2 : 1.4)
            context.restoreGState()

            // L'etichetta non scivola con lo spicchio, come su Windows.
            context.saveGState()
            context.setAlpha(reveal)
            scaleAroundCenter(context, 0.88 + 0.12 * reveal)
            drawPrimaryLabel(model.slots[index].label, index: index, count: count)
            context.restoreGState()
        }
    }

    /// Apertura a cascata in senso orario: 19 ms tra uno spicchio e il successivo, 120 ms ciascuno.
    private func cascadeAmount(_ index: Int, _ time: CFTimeInterval) -> CGFloat {
        guard let cascadeStart, !staticRender else { return staticRender ? 1 : 0 }
        if model.hovered == index { return 1 }
        let t = Ease.progress(time, start: cascadeStart + Double(index) * 0.019, duration: 0.12)
        return CGFloat(Ease.cubicOut(t))
    }

    private func drawFan(_ context: CGContext, _ time: CFTimeInterval) {
        guard model.phase == .choosing, let fan = model.fan, let expanded = model.expanded else { return }
        let children = model.slots[expanded].children
        let order = (0..<fan.count).filter { $0 != model.hoveredChild } + (model.hoveredChild.map { [$0] } ?? [])
        let outer = WheelGeometry.fanOuter, inner = WheelGeometry.fanInner

        for child in order where child < children.count {
            let angle = fan.angle(child)
            let half = fan.step / 2 - fan.gap
            let direction = WheelGeometry.outward(angle)
            // "Uno alla volta": ogni formato esce da sotto il gruppo, 22 ms dopo il precedente.
            let delay = staticRender ? 0 : Double(child) * 0.022
            let fade = staticRender ? 1 : CGFloat(Ease.cubicOut(Ease.progress(time, start: fanOpenedAt + delay, duration: 0.15)))
            let move = staticRender ? 1 : CGFloat(Ease.backOut(Ease.progress(time, start: fanOpenedAt + delay, duration: 0.17)))
            let entrance = -14 * (1 - move)
            let shift = (childHover[child]?.value(time) ?? 0) * WheelGeometry.hoverShift + entrance
            let isLit = model.hoveredChild == child

            context.saveGState()
            context.setAlpha(fade)
            context.translateBy(x: direction.dx * shift, y: direction.dy * shift)
            let path = Self.fanSector(angle - half, angle + half, outer)
            fill(context, path, lit: isLit, glow: isLit)
            stroke(context, path, color: Palette.fanStroke, width: 1.4)
            context.restoreGState()

            context.saveGState()
            context.setAlpha(fade)
            context.translateBy(x: direction.dx * entrance, y: direction.dy * entrance)
            let caption = children[child].shortLabel
            let tangential = 2 * (inner + 6) * CGFloat(sin(half * .pi / 180)) - 8
            let radial = outer - inner - 12
            let size = Self.fittedSize(caption, base: 15, angle: angle, tangential: tangential, radial: radial, minimum: 7)
            drawLabel(caption, size: size, at: WheelGeometry.point((inner + outer) / 2, angle))
            context.restoreGState()
        }
    }

    private func fill(_ context: CGContext, _ path: CGPath, lit: Bool, glow: Bool) {
        if lit {
            context.saveGState()
            if glow {
                // DropShadowEffect di Windows: FlipAccent, BlurRadius 22, opacità 0.65, nessuno spostamento.
                context.setShadow(offset: .zero, blur: 22 * WheelGeometry.scale,
                                  color: Palette.flipAccent.withAlphaComponent(0.65).cgColor)
            }
            context.addPath(path)
            context.setFillColor(Palette.hover.cgColor)
            context.fillPath()
            context.restoreGState()
            return
        }
        // RestBrush: sfumatura verticale sull'ingombro dello spicchio.
        let box = path.boundingBoxOfPath
        context.saveGState()
        context.addPath(path)
        context.clip()
        let colors = [Palette.restTop.cgColor, Palette.restBottom.cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.minY),
                                       end: CGPoint(x: box.midX, y: box.maxY), options: [])
        }
        context.restoreGState()
    }

    private func stroke(_ context: CGContext, _ path: CGPath, color: NSColor, width: CGFloat) {
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    private func scaleAroundCenter(_ context: CGContext, _ scale: CGFloat) {
        guard scale != 1 else { return }
        let c = WheelGeometry.center
        context.translateBy(x: c.x, y: c.y)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -c.x, y: -c.y)
    }

    private func drawPrimaryLabel(_ caption: String, index: Int, count: Int) {
        let span = WheelGeometry.span(count)
        let mid = Double(index) * span
        let base: CGFloat = caption.hasPrefix("+") ? 13 : caption.count >= 5 ? 15.5 : 18
        let labelHalfSpan = (span / 2 - min(2, span * 0.06)) * .pi / 180
        let tangential = 2 * (WheelGeometry.labelRadius - 22) * CGFloat(sin(labelHalfSpan)) - 10
        let size = Self.fittedSize(caption, base: base, angle: mid, tangential: tangential, radial: 185 - 98 - 16, minimum: 9)
        drawLabel(caption, size: size, at: WheelGeometry.point(WheelGeometry.labelRadius, mid))
    }

    private func drawLabel(_ text: String, size: CGFloat, at point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.white]
        let string = NSAttributedString(string: text, attributes: attributes)
        let measured = string.size()
        string.draw(at: CGPoint(x: point.x - measured.width / 2, y: point.y - measured.height / 2))
    }

    /// FitLabelFontSize di Windows: l'etichetta orizzontale deve stare nel riquadro ruotato dello spicchio.
    static func fittedSize(_ text: String, base: CGFloat, angle: Double, tangential: CGFloat, radial: CGFloat, minimum: CGFloat) -> CGFloat {
        guard !text.isEmpty, tangential > 0, radial > 0 else { return base }
        let measured = (text as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: base)])
        let w = measured.width, h = measured.height * 0.78
        let radians = angle * .pi / 180
        let s = CGFloat(abs(sin(radians))), c = CGFloat(abs(cos(radians)))
        let radialExtent = w * s + h * c, tangentialExtent = w * c + h * s
        let scale = min(1, min(radial / max(1, radialExtent), tangential / max(1, tangentialExtent)))
        return max(minimum, (base * scale * 2).rounded(.down) / 2)
    }

    private func drawProgress(_ context: CGContext, _ time: CFTimeInterval) {
        let percent: Double
        switch model.phase {
        case .converting: percent = min(max(displayedPercent, 1), 99.9)
        case .done: percent = 99.9
        default: return
        }
        let c = WheelGeometry.center
        let r = WheelGeometry.progressRadius

        context.saveGState()
        context.setStrokeColor(Palette.progressTrack.cgColor)
        context.setLineWidth(5)
        context.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))

        let degrees = max(percent, 0.8) * 3.6
        let arc = CGMutablePath()
        // 0° in alto, senso orario: in coordinate capovolte l'arco "orario" è quello con clockwise = false.
        arc.addArc(center: c, radius: r, startAngle: -.pi / 2, endAngle: CGFloat((degrees - 90) * .pi / 180), clockwise: false)
        context.addPath(arc)
        context.setStrokeColor(Palette.progressArc.cgColor)
        context.setLineWidth(5.5)
        context.setLineCap(.round)
        context.strokePath()

        let radians = (degrees - 90) * .pi / 180
        let cosine = CGFloat(cos(radians)), sine = CGFloat(sin(radians))
        context.setStrokeColor(Palette.progressRay.cgColor)
        context.setLineWidth(2.2)
        context.move(to: CGPoint(x: c.x + 66 * cosine, y: c.y + 66 * sine))
        context.addLine(to: CGPoint(x: c.x + r * cosine, y: c.y + r * sine))
        context.strokePath()

        // La punta respira: bagliore tra 12 e 26 ogni 520 ms.
        let breath = staticRender ? 0.5 : (sin(time / 0.52 * .pi) + 1) / 2
        let blur = CGFloat(12 + 14 * breath) * WheelGeometry.scale
        context.setShadow(offset: .zero, blur: blur, color: Palette.flipAccent.withAlphaComponent(0.95).cgColor)
        context.setFillColor(Palette.progressTip.cgColor)
        let tip = CGPoint(x: c.x + r * cosine, y: c.y + r * sine)
        context.fillEllipse(in: CGRect(x: tip.x - 4.5, y: tip.y - 4.5, width: 9, height: 9))
        context.restoreGState()
    }

    // MARK: Testo al centro

    private var fileHeader: String {
        guard let first = model.files.first?.lastPathComponent else { return "" }
        let short = first.count > 24 ? String(first.prefix(21)) + "…" : first
        return model.files.count == 1 ? short : "\(model.files.count) file (\(short))"
    }

    /// "PDF · Portable Document Format" e sotto "DOCX → PDF".
    private func caption(_ format: TargetFormat) -> String {
        let sigil = format.shortLabel
        let name = format.name.count <= 18 && format.name.caseInsensitiveCompare(sigil) != .orderedSame ? "\(sigil) · \(format.name)" : sigil
        return "\(name)\n\(model.sourceLabel) → \(sigil)"
    }

    private var centerText: String {
        let prefix = fileHeader.isEmpty ? "" : fileHeader + "\n"
        switch model.phase {
        case .loading:
            return prefix + "…"
        case .choosing:
            if let expanded = model.expanded, expanded < model.slots.count {
                let group = model.slots[expanded]
                if let child = model.hoveredChild, let format = group.children[safe: child] { return prefix + caption(format) }
                return prefix + group.label
            }
            if let hovered = model.hovered, let slot = model.slots[safe: hovered] {
                return prefix + (slot.format.map(caption) ?? slot.label)
            }
            return fileHeader
        case .converting:
            var source = model.files.count == 1 ? model.files[0].lastPathComponent : "\(model.files.count) file"
            if source.count > 20 { source = String(source.prefix(19)) + "…" }
            let shown = min(max(Int(displayedPercent.rounded()), 1), 99)
            return "\(source)\n→ \(model.chosen?.shortLabel ?? "")  (\(shown)%)\nConversione in corso…"
        case .done(let outputs, let warning):
            let name = outputs.first?.lastPathComponent ?? ""
            return "Fatto ✓\n\(name)\n" + (warning ?? "Clic per vederlo nel Finder")
        case .failed(let message):
            return "Non convertito\n" + message
        }
    }

    private func drawCenterText() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = 17
        paragraph.maximumLineHeight = 17
        let failed: Bool = { if case .failed = model.phase { return true }; return false }()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: failed ? 11 : 12.5),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ]
        let text = NSAttributedString(string: centerText, attributes: attributes)
        // Stessa casella di Windows (150 × 92 a 135,152 su 420), centrata in verticale sul centro della ruota.
        let width: CGFloat = failed ? 170 : 150
        let maxHeight: CGFloat = failed ? 130 : 92
        let needed = text.boundingRect(with: CGSize(width: width, height: 1000), options: [.usesLineFragmentOrigin]).height
        let height = min(needed, maxHeight)
        let c = WheelGeometry.center
        let box = CGRect(x: c.x - width / 2, y: c.y - height / 2, width: width, height: height)
        text.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Forme (stesse curve di Wheel.BuildPrimarySector e FanSectorData)

    static func primarySector(_ index: Int, _ count: Int) -> CGPath {
        let span = 360.0 / Double(count), gap = min(2, span * 0.06)
        let start = Double(index) * span - span / 2 + gap, end = Double(index + 1) * span - span / 2 - gap
        let outerCorner = min(2.2, (end - start) / 3), innerCorner = min(4, (end - start) / 3)
        let p = WheelGeometry.point
        let c = WheelGeometry.center
        let path = CGMutablePath()
        path.move(to: p(178, start))
        path.addQuadCurve(to: p(185, start + outerCorner), control: p(185, start))
        path.addArc(center: c, radius: 185, startAngle: radians(start + outerCorner), endAngle: radians(end - outerCorner), clockwise: false)
        path.addQuadCurve(to: p(178, end), control: p(185, end))
        path.addLine(to: p(105, end))
        path.addQuadCurve(to: p(98, end - innerCorner), control: p(98, end))
        path.addArc(center: c, radius: 98, startAngle: radians(end - innerCorner), endAngle: radians(start + innerCorner), clockwise: true)
        path.addQuadCurve(to: p(105, start), control: p(98, start))
        path.closeSubpath()
        return path
    }

    static func fanSector(_ start: Double, _ end: Double, _ outer: CGFloat) -> CGPath {
        let inner = WheelGeometry.fanInner
        let c = WheelGeometry.center
        let path = CGMutablePath()
        path.move(to: WheelGeometry.point(outer, start))
        path.addArc(center: c, radius: outer, startAngle: radians(start), endAngle: radians(end), clockwise: false)
        path.addLine(to: WheelGeometry.point(inner, end))
        path.addArc(center: c, radius: inner, startAngle: radians(end), endAngle: radians(start), clockwise: true)
        path.closeSubpath()
        return path
    }

    /// Da gradi della ruota (0° in alto, orario) all'angolo di Core Graphics nel sistema capovolto.
    private static func radians(_ degrees: Double) -> CGFloat { CGFloat((degrees - 90) * .pi / 180) }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func canvasPoint(_ windowPoint: NSPoint) -> CGPoint {
        let local = convert(windowPoint, from: nil)
        return CGPoint(x: local.x / WheelGeometry.scale, y: local.y / WheelGeometry.scale)
    }

    override func mouseMoved(with event: NSEvent) { model.pointer(at: canvasPoint(event.locationInWindow)) }
    override func mouseDragged(with event: NSEvent) { model.pointer(at: canvasPoint(event.locationInWindow)) }
    override func mouseExited(with event: NSEvent) { model.pointer(at: nil) }

    override func mouseUp(with event: NSEvent) {
        switch model.phase {
        case .choosing:
            model.pointer(at: canvasPoint(event.locationInWindow))
            if !model.activate() {
                // Fuori dalla ruota chiude, come un clic fuori su Windows.
                let (radius, _) = WheelGeometry.polar(canvasPoint(event.locationInWindow))
                if radius > WheelGeometry.diskRadius, model.fan == nil { model.onClose() }
            }
        case .done:
            model.revealOutputs()
        case .failed:
            model.onClose()
        default:
            break
        }
    }

    // MARK: Trascinamento

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    private func dragOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        model.pointer(at: canvasPoint(info.draggingLocation))
        return model.target != nil ? .copy : .generic
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        model.pointer(at: nil)
        onDragLeft?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        if !urls.isEmpty, Set(urls.map(\.standardizedFileURL)) != Set(model.files.map(\.standardizedFileURL)) {
            onOtherFiles?(urls)
            return true
        }
        model.pointer(at: canvasPoint(sender.draggingLocation))
        if model.activate() { return true }
        onDragLeft?()
        return false
    }

    // MARK: Anteprime

    func snapshot() -> NSBitmapImageRep? {
        staticRender = true
        cascadeStart = -1000
        modelChanged()
        if case .converting(let progress) = model.phase { displayedPercent = progress * 100 }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}
