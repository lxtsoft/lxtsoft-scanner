import SwiftUI
import UIKit

/// 手动四角调整视图：拖动四个控制点修正文档边界
struct CornerEditorView: View {
    let image: UIImage
    @Binding var quad: Quadrilateral
    let onAutoDetect: () -> Void
    let onReset: () -> Void

    private let pointSize: CGFloat = 30

    init(image: UIImage, quad: Binding<Quadrilateral?>,
         onAutoDetect: @escaping () -> Void,
         onReset: @escaping () -> Void) {
        self.image = image
        self._quad = Binding(
            get: { quad.wrappedValue ?? .full },
            set: { quad.wrappedValue = $0 }
        )
        self.onAutoDetect = onAutoDetect
        self.onReset = onReset
    }

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / max(image.size.width, 1),
                            geo.size.height / max(image.size.height, 1))
            let display = CGSize(width: image.size.width * scale,
                                 height: image.size.height * scale)
            let origin = CGPoint(x: (geo.size.width - display.width) / 2,
                                 y: (geo.size.height - display.height) / 2)

            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                Path { path in
                    let pts = quad.points.map {
                        CGPoint(x: origin.x + $0.x * display.width,
                                y: origin.y + $0.y * display.height)
                    }
                    path.move(to: pts[0])
                    path.addLine(to: pts[1])
                    path.addLine(to: pts[2])
                    path.addLine(to: pts[3])
                    path.closeSubpath()
                }
                .stroke(AppTheme.primary, lineWidth: 2.5)
                .background(
                    Path { path in
                        let pts = quad.points.map {
                            CGPoint(x: origin.x + $0.x * display.width,
                                    y: origin.y + $0.y * display.height)
                        }
                        path.move(to: pts[0])
                        path.addLine(to: pts[1])
                        path.addLine(to: pts[2])
                        path.addLine(to: pts[3])
                        path.closeSubpath()
                    }
                    .fill(AppTheme.primary.opacity(0.12))
                )

                ForEach(0..<4) { index in
                    let p = CGPoint(x: origin.x + quad.points[index].x * display.width,
                                    y: origin.y + quad.points[index].y * display.height)
                    Circle()
                        .fill(Color.white)
                        .frame(width: pointSize, height: pointSize)
                        .overlay(Circle().stroke(AppTheme.primary, lineWidth: 3))
                        .shadow(radius: 3)
                        .position(p)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    let nx = (value.location.x - origin.x) / max(display.width, 1)
                                    let ny = (value.location.y - origin.y) / max(display.height, 1)
                                    let clamped = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
                                    updateCorner(index, clamped)
                                }
                        )
                }
            }
        }
        .overlay(
            HStack(spacing: 12) {
                Button("自动检测", action: onAutoDetect)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.black.opacity(0.65))
                    .foregroundColor(.white).cornerRadius(8)
                Button("重置四角", action: onReset)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.black.opacity(0.65))
                    .foregroundColor(.white).cornerRadius(8)
            }
            .padding(.bottom, 12),
            alignment: .bottom
        )
    }

    private func updateCorner(_ index: Int, _ point: CGPoint) {
        let cp = CodablePoint(point)
        switch index {
        case 0: quad.tl = cp
        case 1: quad.tr = cp
        case 2: quad.br = cp
        default: quad.bl = cp
        }
    }
}
