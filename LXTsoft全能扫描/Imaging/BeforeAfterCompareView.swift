import SwiftUI
import UIKit

private struct RightHalfClip: Shape {
    let leftInset: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: leftInset, y: 0,
                    width: max(rect.width - leftInset, 0), height: rect.height))
    }
}

/// 原图与增强版本对比：支持分割线拖动、并排、同步缩放平移与一键恢复原图
struct BeforeAfterCompareView: View {
    let original: UIImage
    let enhanced: UIImage
    let onRestoreOriginal: () -> Void

    @State private var split: CGFloat = 0.5
    @State private var zoom: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var mode: CompareMode = .split

    enum CompareMode: String, CaseIterable, Identifiable {
        case split = "拖动分割"
        case sideBySide = "左右并排"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                Group {
                    if mode == .split {
                        ZStack(alignment: .topLeading) {
                            imageView(original, in: geo.size)
                            imageView(enhanced, in: geo.size)
                                .clipShape(RightHalfClip(leftInset: geo.size.width * split))
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2)
                                .shadow(radius: 2)
                                .offset(x: geo.size.width * split)
                            Image(systemName: "arrow.left.and.right.circle.fill")
                                .font(.system(size: 26))
                                .foregroundColor(.white)
                                .background(AppTheme.primary)
                                .clipShape(Circle())
                                .offset(x: geo.size.width * split - 13,
                                        y: geo.size.height / 2 - 13)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    split = min(max(value.location.x / max(geo.size.width, 1), 0.02), 0.98)
                                }
                        )
                    } else {
                        HStack(spacing: 6) {
                            imageView(original, in: CGSize(width: (geo.size.width - 6) / 2, height: geo.size.height))
                            imageView(enhanced, in: CGSize(width: (geo.size.width - 6) / 2, height: geo.size.height))
                        }
                    }
                }
                .background(Color.black.opacity(0.06))
                .cornerRadius(10)
                .scaleEffect(zoom)
                .offset(offset)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            let limit: CGFloat = 160 * zoom
                            offset = CGSize(width: min(max(value.translation.width, -limit), limit),
                                            height: min(max(value.translation.height, -limit), limit))
                        }
                )
            }
            .frame(height: 390)
            .clipped()

            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Button("拖动分割") { mode = .split }
                        .font(.system(size: 14, weight: mode == .split ? .semibold : .regular))
                        .foregroundColor(mode == .split ? AppTheme.primary : AppTheme.textSecondary)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 14)
                        .background(mode == .split ? AppTheme.primarySoft : Color.gray.opacity(0.10))
                        .cornerRadius(8)
                    Button("左右并排") { mode = .sideBySide }
                        .font(.system(size: 14, weight: mode == .sideBySide ? .semibold : .regular))
                        .foregroundColor(mode == .sideBySide ? AppTheme.primary : AppTheme.textSecondary)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 14)
                        .background(mode == .sideBySide ? AppTheme.primarySoft : Color.gray.opacity(0.10))
                        .cornerRadius(8)
                    Spacer()
                }
                .padding(.horizontal)

                HStack {
                    Text("原图")
                        .font(.caption).foregroundColor(AppTheme.textSecondary)
                    Spacer()
                    Text("当前增强版本")
                        .font(.caption).foregroundColor(AppTheme.primary)
                }
                .padding(.horizontal)

                HStack(spacing: 12) {
                    Text("缩放")
                        .font(.system(size: 14))
                        .foregroundColor(AppTheme.textSecondary)
                    Slider(value: $zoom, in: 1...3, step: 0.1)
                    Text(String(format: "%.1fx", zoom))
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 42)
                }
                .padding(.horizontal)

                HStack(spacing: 12) {
                    Button("复位视图") {
                        zoom = 1.0
                        offset = .zero
                        split = 0.5
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button("一键恢复原图") {
                        onRestoreOriginal()
                    }
                    .buttonStyle(DestructiveButtonStyle())
                }
                .padding(.horizontal)
            }
        }
    }

    private func imageView(_ image: UIImage, in size: CGSize) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: size.width, height: size.height)
    }
}
