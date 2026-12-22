import OtoLightCore
import SwiftUI

/// 実物の形をしたランプの図。`brightness`（0〜1）に合わせて光る。
struct LampFigure: View {
    let model: LampModel
    let brightness: Double
    let color: Color

    var body: some View {
        switch model {
        case .floorLamp, .rgbicFloorLamp: floorLamp
        case .stripLight3, .rgbicStripLight: strip
        }
    }

    private var floorLamp: some View {
        ZStack(alignment: .bottom) {
            // 細い支柱の片側が光る、背の高いスタンド
            light(Capsule(), width: 7).frame(width: 7, height: 150).padding(.bottom, 9)
            Capsule().fill(Color.primary.opacity(0.55)).frame(width: 58, height: 6)
        }
    }

    private var strip: some View {
        light(StripShape().stroke(style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round)), width: 8)
            .frame(width: 118, height: 118)
    }

    private func light(_ shape: some View, width: CGFloat) -> some View {
        ZStack {
            shape.foregroundStyle(color).blur(radius: 26).opacity(brightness)
            shape.foregroundStyle(color).blur(radius: 9).opacity(brightness)
            shape.foregroundStyle(Color.primary.opacity(0.14))
            shape.foregroundStyle(color).opacity(0.15 + 0.85 * brightness)
            shape.foregroundStyle(.white).blur(radius: 1.5).opacity(brightness * 0.55)
        }
    }
}

/// 巻いたテープライト。
private struct StripShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let turns = 2.25
        let outer = min(rect.width, rect.height) / 2
        for step in 0...180 {
            let t = Double(step) / 180
            let angle = t * turns * 2 * .pi - .pi / 2
            let radius = outer * (0.34 + 0.66 * t)
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
