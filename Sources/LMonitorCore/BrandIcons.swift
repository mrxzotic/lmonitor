import SwiftUI
import AppKit

enum BrandIconKind: Equatable, Sendable {
    case gemini
    case antigravity
    case openai
    case claude
    case deepseek
}

struct BrandIconView: View {
    let kind: BrandIconKind

    var body: some View {
        Group {
            switch kind {
            case .gemini:
                GeminiSparkIcon()
            case .antigravity:
                AntigravityArchIcon()
            case .openai:
                OpenAIRosetteIcon()
            case .claude:
                ClaudeStarburstIcon()
            case .deepseek:
                DeepSeekWhaleIcon()
            }
        }
        .frame(width: UIMetrics.iconBox, height: UIMetrics.iconBox, alignment: .center)
        .accessibilityHidden(true)
    }
}

// MARK: - 4-Color Gemini Sparkle

private struct GeminiSparkIcon: View {
    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let r = min(size.width, size.height) * 0.48

            var star = Path()
            star.move(to: CGPoint(x: cx, y: cy - r))
            star.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + r * 0.14, y: cy - r * 0.14))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + r * 0.14, y: cy + r * 0.14))
            star.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - r * 0.14, y: cy + r * 0.14))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - r * 0.14, y: cy - r * 0.14))
            star.closeSubpath()

            ctx.clip(to: star)

            let red = Color(nsColor: NSColor(srgbRed: 0.92, green: 0.26, blue: 0.21, alpha: 1))
            let yellow = Color(nsColor: NSColor(srgbRed: 0.98, green: 0.74, blue: 0.02, alpha: 1))
            let green = Color(nsColor: NSColor(srgbRed: 0.20, green: 0.66, blue: 0.33, alpha: 1))
            let blue = Color(nsColor: NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1))

            ctx.fill(Path(CGRect(x: 0, y: 0, width: cx, height: cy)), with: .color(red))
            ctx.fill(Path(CGRect(x: cx, y: 0, width: cx, height: cy)), with: .color(blue))
            ctx.fill(Path(CGRect(x: 0, y: cy, width: cx, height: cy)), with: .color(yellow))
            ctx.fill(Path(CGRect(x: cx, y: cy, width: cx, height: cy)), with: .color(green))
        }
        .frame(width: 15, height: 15)
    }
}

// MARK: - Antigravity Gradient A-Arch

private struct AntigravityArchIcon: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            var arch = Path()
            arch.move(to: CGPoint(x: w * 0.16, y: h * 0.86))
            arch.addCurve(
                to: CGPoint(x: w * 0.50, y: h * 0.14),
                control1: CGPoint(x: w * 0.26, y: h * 0.52),
                control2: CGPoint(x: w * 0.36, y: h * 0.14)
            )
            arch.addCurve(
                to: CGPoint(x: w * 0.84, y: h * 0.86),
                control1: CGPoint(x: w * 0.64, y: h * 0.14),
                control2: CGPoint(x: w * 0.74, y: h * 0.52)
            )

            let gradient = Gradient(colors: [
                Color(nsColor: NSColor(srgbRed: 0.92, green: 0.28, blue: 0.24, alpha: 1)),
                Color(nsColor: NSColor(srgbRed: 0.98, green: 0.72, blue: 0.08, alpha: 1)),
                Color(nsColor: NSColor(srgbRed: 0.22, green: 0.68, blue: 0.40, alpha: 1)),
                Color(nsColor: NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1))
            ])

            ctx.stroke(
                arch,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: 0, y: h * 0.85),
                    endPoint: CGPoint(x: w, y: h * 0.25)
                ),
                style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 15, height: 15)
    }
}

// MARK: - Monochrome OpenAI / Codex 6-Petal Knot

private struct OpenAIRosetteIcon: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let ink = colorScheme == .dark ? Color.white.opacity(0.88) : Color.black.opacity(0.82)
            let ringR = min(size.width, size.height) * 0.24
            let lobeW = min(size.width, size.height) * 0.25
            let lobeH = min(size.width, size.height) * 0.44

            for i in 0..<6 {
                let angle = Double(i) * (.pi / 3.0)
                ctx.drawLayer { layer in
                    layer.translateBy(x: cx, y: cy)
                    layer.rotate(by: .radians(angle))
                    let rect = CGRect(x: -lobeW / 2, y: -ringR - lobeH * 0.58, width: lobeW, height: lobeH)
                    let capsule = Path(roundedRect: rect, cornerRadius: lobeW / 2)
                    layer.stroke(capsule, with: .color(ink), lineWidth: 1.25)
                }
            }
        }
        .frame(width: 15, height: 15)
    }
}

// MARK: - Terracotta Claude Starburst

private struct ClaudeStarburstIcon: View {
    private static let terracotta = Color(nsColor: NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1))

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let outerR = min(size.width, size.height) * 0.48
            let innerR = outerR * 0.24
            let rayCount = 12

            for i in 0..<rayCount {
                let angle = (Double(i) / Double(rayCount)) * Double.pi * 2.0 - Double.pi / 2.0
                let lenFactor: Double = (i % 2 == 0) ? 1.0 : 0.84
                let tipR = outerR * lenFactor
                let halfW = (i % 2 == 0) ? 0.95 : 0.75

                let cosA = cos(angle)
                let sinA = sin(angle)
                let px = -sinA
                let py = cosA

                let baseX = cx + cosA * innerR * 0.4
                let baseY = cy + sinA * innerR * 0.4
                let tipX = cx + cosA * tipR
                let tipY = cy + sinA * tipR

                var ray = Path()
                ray.move(to: CGPoint(x: baseX + px * (halfW * 0.55), y: baseY + py * (halfW * 0.55)))
                ray.addLine(to: CGPoint(x: tipX + px * (halfW * 0.85), y: tipY + py * (halfW * 0.85)))
                ray.addLine(to: CGPoint(x: tipX - px * (halfW * 0.85), y: tipY - py * (halfW * 0.85)))
                ray.addLine(to: CGPoint(x: baseX - px * (halfW * 0.55), y: baseY - py * (halfW * 0.55)))
                ray.closeSubpath()
                ctx.fill(ray, with: .color(Self.terracotta))
            }

            let centerDot = Path(ellipseIn: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))
            ctx.fill(centerDot, with: .color(Self.terracotta))
        }
        .frame(width: 15, height: 15)
    }
}

// MARK: - DeepSeek Whale Mark

private struct DeepSeekWhaleIcon: View {
    private static let brandBlue = Color(nsColor: NSColor(srgbRed: 0.30, green: 0.42, blue: 1.0, alpha: 1))

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            // Minimalist whale body + curved fluke in DeepSeek blue
            var whale = Path()
            whale.move(to: CGPoint(x: w * 0.14, y: h * 0.56))
            whale.addCurve(
                to: CGPoint(x: w * 0.66, y: h * 0.24),
                control1: CGPoint(x: w * 0.14, y: h * 0.24),
                control2: CGPoint(x: w * 0.42, y: h * 0.18)
            )
            whale.addCurve(
                to: CGPoint(x: w * 0.86, y: h * 0.44),
                control1: CGPoint(x: w * 0.78, y: h * 0.28),
                control2: CGPoint(x: w * 0.80, y: h * 0.48)
            )
            // Tail fluke
            whale.addCurve(
                to: CGPoint(x: w * 0.94, y: h * 0.24),
                control1: CGPoint(x: w * 0.92, y: h * 0.38),
                control2: CGPoint(x: w * 0.96, y: h * 0.30)
            )
            whale.addCurve(
                to: CGPoint(x: w * 0.78, y: h * 0.62),
                control1: CGPoint(x: w * 0.94, y: h * 0.44),
                control2: CGPoint(x: w * 0.88, y: h * 0.58)
            )
            // Belly curve
            whale.addCurve(
                to: CGPoint(x: w * 0.14, y: h * 0.56),
                control1: CGPoint(x: w * 0.60, y: h * 0.84),
                control2: CGPoint(x: w * 0.14, y: h * 0.80)
            )
            whale.closeSubpath()

            ctx.fill(whale, with: .color(Self.brandBlue))

            // Crisp eye highlight
            let eye = Path(ellipseIn: CGRect(x: w * 0.30, y: h * 0.44, width: w * 0.12, height: h * 0.12))
            ctx.fill(eye, with: .color(.white))
        }
        .frame(width: 15, height: 15)
    }
}
