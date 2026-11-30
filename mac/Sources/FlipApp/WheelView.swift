import SwiftUI

/// Colori della ruota di Windows (Wheel.cs), per restare riconoscibile.
enum Palette {
    static let ring = Color(red: 20 / 255, green: 22 / 255, blue: 25 / 255).opacity(0.94)
    static let sector = Color(red: 44 / 255, green: 48 / 255, blue: 48 / 255).opacity(0.96)
    static let sectorEdge = Color.white.opacity(0.10)
    static let accent = Color(red: 255 / 255, green: 112 / 255, blue: 12 / 255)
    static let success = Color(red: 46 / 255, green: 204 / 255, blue: 113 / 255)
    static let failure = Color(red: 231 / 255, green: 76 / 255, blue: 60 / 255)
    static let secondaryText = Color.white.opacity(0.62)
}

enum WheelGeometry {
    static let size: CGFloat = 420
    static let outerRadius: CGFloat = 205
    static let innerRadius: CGFloat = 122
    static let centerRadius: CGFloat = 112
    /// Spazio tra i settori, in gradi.
    static let gap: Double = 2.4
}

/// Settore di corona circolare. Gli angoli partono da ore 12 e crescono in senso orario.
struct AnnularSector: Shape {
    var startAngle: Double
    var endAngle: Double
    var innerRadius: CGFloat
    var outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let start = Angle.degrees(startAngle - 90)
        let end = Angle.degrees(endAngle - 90)
        var path = Path()
        path.addArc(center: center, radius: outerRadius, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: innerRadius, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

struct WheelView: View {
    // Niente @State: con i soli Command Line Tools la sua macro non è disponibile. Lo stato sta nel modello.
    @ObservedObject var model: WheelModel

    var body: some View {
        ZStack {
            Circle()
                .fill(Palette.ring)
                .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
                .frame(width: WheelGeometry.outerRadius * 2 + 10, height: WheelGeometry.outerRadius * 2 + 10)
                .shadow(color: .black.opacity(0.45), radius: 18, y: 8)

            switch model.phase {
            case .choosing:
                sectors
            case .converting, .done:
                // I settori restano, attenuati, con il formato scelto acceso.
                sectors.allowsHitTesting(false)
            case .loading, .failed:
                EmptyView()
            }

            center
        }
        .frame(width: WheelGeometry.size + 20, height: WheelGeometry.size + 20)
        .scaleEffect(model.opened ? 1 : 0.88)
        .opacity(model.opened ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { model.opened = true }
        }
    }

    private var sectors: some View {
        let slots = model.slots
        let step = 360.0 / Double(max(slots.count, 1))
        return ZStack {
            ForEach(Array(slots.enumerated()), id: \.element) { index, slot in
                let middle = Double(index) * step
                let shape = AnnularSector(
                    startAngle: middle - step / 2 + WheelGeometry.gap / 2,
                    endAngle: middle + step / 2 - WheelGeometry.gap / 2,
                    innerRadius: WheelGeometry.innerRadius + 3,
                    outerRadius: WheelGeometry.outerRadius - 6)
                let isMore: Bool = { if case .more = slot { return true } else { return false } }()
                let isChosen: Bool = { if case .format(let format) = slot { return format.extensionName == model.chosen } else { return false } }()
                let busy = model.phase != .choosing
                let isHovered = busy ? isChosen : model.hovered == index

                ZStack {
                    shape
                        .fill(isHovered ? Palette.accent : Palette.sector)
                        // Il bordo arrotondato ammorbidisce gli spigoli dei settori, come nella versione Windows.
                        .overlay(shape.stroke(isHovered ? Palette.accent : Palette.sector, style: StrokeStyle(lineWidth: 6, lineJoin: .round)))
                        .overlay(shape.stroke(Palette.sectorEdge, lineWidth: 1))
                    Text(slot.label)
                        .font(.system(size: isMore ? 12 : 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(isMore && !isHovered ? Palette.secondaryText : .white)
                        .position(labelPosition(angle: middle))
                }
                .frame(width: WheelGeometry.size, height: WheelGeometry.size)
                .contentShape(shape)
                .onHover { inside in
                    if inside { model.hovered = index } else if model.hovered == index { model.hovered = nil }
                }
                .onTapGesture { model.choose(slot) }
                .opacity(busy && !isChosen ? 0.35 : 1)
                .scaleEffect(isHovered ? 1.025 : 1)
                .animation(.easeOut(duration: 0.12), value: isHovered)
            }
        }
        .frame(width: WheelGeometry.size, height: WheelGeometry.size)
    }

    private func labelPosition(angle: Double) -> CGPoint {
        let radius = (WheelGeometry.innerRadius + WheelGeometry.outerRadius) / 2
        let radians = (angle - 90) * .pi / 180
        return CGPoint(x: WheelGeometry.size / 2 + radius * cos(radians),
                       y: WheelGeometry.size / 2 + radius * sin(radians))
    }

    @ViewBuilder
    private var center: some View {
        VStack(spacing: 6) {
            switch model.phase {
            case .loading:
                ProgressView().controlSize(.small).tint(.white)
                Text(model.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                Text("Cerco i formati…").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)

            case .choosing:
                Text(model.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(hoveredName ?? "FLIP")
                    .font(.system(size: 12))
                    .foregroundStyle(hoveredName == nil ? Palette.secondaryText : Palette.accent)
                    .lineLimit(1)
                Text(model.pageCount > 1 ? "Tab: altri formati (\(model.page + 1)/\(model.pageCount))" : "Esc per annullare")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)

            case .converting(let format, let progress):
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: max(progress, 0.03))
                        .stroke(Palette.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.2), value: progress)
                    Text("\(Int(progress * 100))%").font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .frame(width: 58, height: 58)
                Text("In \(format.uppercased())…").font(.system(size: 12)).foregroundStyle(Palette.secondaryText)

            case .done(let outputs, let warning):
                Image(systemName: warning == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(warning == nil ? Palette.success : Palette.accent)
                Text(outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) file creati")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let warning {
                    Text(warning).font(.system(size: 10)).foregroundStyle(Palette.secondaryText).lineLimit(3)
                }
                Button("Mostra nel Finder") { model.revealOutputs() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.accent)

            case .failed(let message):
                Image(systemName: "xmark.octagon.fill").font(.system(size: 28)).foregroundStyle(Palette.failure)
                Text(message)
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                Text("Esc per chiudere").font(.system(size: 10)).foregroundStyle(Palette.secondaryText)
            }
        }
        .foregroundStyle(.white)
        .frame(width: WheelGeometry.centerRadius * 1.55)
    }

    private var hoveredName: String? {
        guard let index = model.hovered, index < model.slots.count else { return nil }
        switch model.slots[index] {
        case .format(let format): return format.name
        case .more(let remaining): return "\(remaining) altri formati"
        }
    }
}
