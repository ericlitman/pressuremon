import PressuremonKit
import SwiftUI

struct HardwareSilhouetteView: View {
    let formFactor: FormFactor
    var body: some View {
        Canvas { context, size in
            let path = silhouette(in: size)
            context.fill(path, with: .color(.primary.opacity(0.78)))
            context.stroke(path, with: .color(.white.opacity(0.22)), lineWidth: 0.7)
            if formFactor == .macBookPro {
                var screen = Path()
                screen.addRoundedRect(
                    in: CGRect(
                        x: size.width * 0.19,
                        y: size.height * 0.08,
                        width: size.width * 0.62,
                        height: size.height * 0.62
                    ),
                    cornerSize: CGSize(width: 2, height: 2)
                )
                context.stroke(screen, with: .color(.white.opacity(0.28)), lineWidth: 0.7)
            }
        }
        .frame(width: 42, height: 34)
        .accessibilityLabel(formFactor.rawValue)
    }

    private func silhouette(in _: CGSize) -> Path {
        var path = Path()
        switch formFactor {
        case .macStudio:
            path.addRoundedRect(
                in: CGRect(x: 8, y: 2, width: 26, height: 30),
                cornerSize: CGSize(width: 5, height: 5)
            )
        case .macMini:
            path.addRoundedRect(
                in: CGRect(x: 5, y: 8, width: 32, height: 20),
                cornerSize: CGSize(width: 4, height: 4)
            )
        case .macBookPro:
            path.move(to: CGPoint(x: 8, y: 4)); path.addLine(to: CGPoint(x: 34, y: 4)); path
                .addLine(to: CGPoint(
                    x: 37,
                    y: 27
                )); path.addLine(to: CGPoint(x: 5, y: 27)); path.closeSubpath()
            path.move(to: CGPoint(x: 2, y: 29)); path.addQuadCurve(
                to: CGPoint(x: 40, y: 29),
                control: CGPoint(x: 21, y: 36)
            ); path.closeSubpath()
        case .miniPC:
            path.addRoundedRect(
                in: CGRect(x: 7, y: 7, width: 28, height: 22),
                cornerSize: CGSize(width: 3, height: 3)
            )
            path.addEllipse(in: CGRect(x: 13, y: 14, width: 3, height: 3))
        }
        return path
    }
}
