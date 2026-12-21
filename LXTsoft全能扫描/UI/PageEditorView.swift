import SwiftUI
import UIKit

/// 单页编辑器：四角调整、旋转、增强参数、原图对比与恢复
struct PageEditorView: View {
    @Environment(\.presentationMode) var presentationMode
    @State private var draft: ScanDocument
    @State private var draftPage: ScanPage
    let pageIndex: Int
    let onSave: (ScanDocument) -> Void
    let onReplacePhoto: () -> Void

    @State private var baseImage: UIImage? = nil
    @State private var previewImage: UIImage? = nil
    @State private var section: Int = 0
    @State private var isApplying = false

    init(document: ScanDocument, pageIndex: Int,
         onSave: @escaping (ScanDocument) -> Void,
         onReplacePhoto: @escaping () -> Void) {
        _draft = State(initialValue: document)
        _draftPage = State(initialValue: document.pages[pageIndex])
        self.pageIndex = pageIndex
        self.onSave = onSave
        self.onReplacePhoto = onReplacePhoto
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("编辑模式", selection: $section) {
                Text("四角裁剪").tag(0)
                Text("图像增强").tag(1)
                Text("原图对比").tag(2)
            }
            .pickerStyle(SegmentedPickerStyle())
            .padding(.horizontal)
            .padding(.vertical, 8)

            ZStack {
                if let base = baseImage, let preview = previewImage {
                    if section == 0 {
                        CornerEditorView(image: base, quad: $draftPage.quad,
                                         onAutoDetect: { autoDetect(on: base) },
                                         onReset: { draftPage.quad = .full })
                    } else if section == 1 {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black.opacity(0.06))
                    } else {
                        BeforeAfterCompareView(original: base, enhanced: preview) {
                            applyChanges(restoreOriginal: true)
                        }
                    }
                } else {
                    EmptyStateView(icon: "photo", title: "正在载入页面", message: "请稍候")
                }
                if isApplying {
                    ProcessingOverlay(title: "正在重新处理页面", progress: nil, cancel: nil)
                }
            }
            .frame(maxHeight: 430)

            ScrollView {
                if section == 0 {
                    cornerControls
                } else if section == 1 {
                    enhancementControls
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("对比说明")
                            .font(.system(size: 15, weight: .semibold))
                        Text("左侧为校正裁剪后的原始图像（未增强），右侧为当前增强版本。拖动分割线或放大可查看同一区域；一键恢复原图将重置所有增强与裁剪参数，原始照片文件始终保留。")
                            .font(.system(size: 13))
                            .foregroundColor(AppTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            }

            Divider()
            HStack(spacing: 12) {
                Button("应用更改") { applyChanges() }
                    .buttonStyle(SecondaryButtonStyle())
                Button("保存本页") { saveAndClose() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding()
        }
        .navigationTitle("编辑第 \(pageIndex + 1) 页")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadPreview() }
    }

    private var cornerControls: some View {
        VStack(spacing: 12) {
            Text("拖动白色控制点修正纸张四角；系统自动检测后可再手动微调，避免过度裁切。")
                .font(.system(size: 13))
                .foregroundColor(AppTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Button("自动检测边界") { if let base = baseImage { autoDetect(on: base) } }
                    .buttonStyle(SecondaryButtonStyle())
                Button("向左旋转 90°") {
                    draftPage.rotationDegrees = (draftPage.rotationDegrees + 270) % 360
                    applyChanges()
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("向右旋转 90°") {
                    draftPage.rotationDegrees = (draftPage.rotationDegrees + 90) % 360
                    applyChanges()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            Button("重拍或重新选择本页原图") { onReplacePhoto() }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(16)
    }

    private var enhancementControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("扫描模式")
                .font(.system(size: 14, weight: .semibold))
            Picker("扫描模式", selection: $draftPage.settings.mode) {
                ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())

            sliderRow("亮度", value: $draftPage.settings.brightness, range: -0.5...0.5, step: 0.05,
                      format: { String(format: "%+.2f", $0) })
            sliderRow("对比度", value: $draftPage.settings.contrast, range: 0.5...2.0, step: 0.05,
                      format: { String(format: "%.2f", $0) })
            sliderRow("锐化", value: $draftPage.settings.sharpness, range: 0...1, step: 0.05,
                      format: { String(format: "%.2f", $0) })
            sliderRow("降噪", value: $draftPage.settings.denoise, range: 0...1, step: 0.05,
                      format: { String(format: "%.2f", $0) })

            Toggle("阴影与不均匀照明校正", isOn: $draftPage.settings.shadowRemoval)
            Toggle("背景清理与白底归一化", isOn: $draftPage.settings.backgroundCleanup)

            Text("增强基于原图重新计算；点击「应用更改」预览，点击「保存本页」生效。原图不会被覆盖。")
                .font(.system(size: 12))
                .foregroundColor(AppTheme.textSecondary)
        }
        .padding(16)
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                           step: Double, format: (Double) -> String) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.system(size: 14))
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.textSecondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func loadPreview() {
        isApplying = true
        let docID = draft.id
        let page = draftPage
        DispatchQueue.global(qos: .userInitiated).async {
            guard let original = LocalLibrary.shared.loadImage(
                    LocalLibrary.shared.originalURL(documentID: docID, page: page)) else {
                DispatchQueue.main.async { self.isApplying = false }
                return
            }
            let oriented = ImageProcessing.orientedBase(original, rotationDegrees: page.rotationDegrees)
            let base = ImageProcessing.perspectiveCorrect(oriented, quad: page.quad)
            let enhanced = LocalLibrary.shared.loadPageImage(document: draft, page: page)
                ?? ImageProcessing.rebuildPage(original: original, quad: page.quad,
                                               rotationDegrees: page.rotationDegrees,
                                               settings: page.settings)
            DispatchQueue.main.async {
                self.baseImage = base
                self.previewImage = enhanced
                self.isApplying = false
            }
        }
    }

    private func autoDetect(on base: UIImage) {
        if let quad = DocumentDetector.detectQuadrilateral(in: base) {
            draftPage.quad = quad
            applyChanges()
        }
    }

    private func applyChanges(restoreOriginal: Bool = false) {
        if restoreOriginal {
            draftPage.settings = .passthrough
            draftPage.quad = nil
            draftPage.rotationDegrees = 0
            LocalLibrary.shared.removeEnhanced(documentID: draft.id, fileName: draftPage.enhancedFileName)
            draftPage.enhancedFileName = nil
        }
        isApplying = true
        let docID = draft.id
        let page = draftPage
        DispatchQueue.global(qos: .userInitiated).async {
            guard let original = LocalLibrary.shared.loadImage(
                    LocalLibrary.shared.originalURL(documentID: docID, page: page)) else {
                DispatchQueue.main.async { self.isApplying = false }
                return
            }
            let oriented = ImageProcessing.orientedBase(original, rotationDegrees: page.rotationDegrees)
            let base = ImageProcessing.perspectiveCorrect(oriented, quad: page.quad)
            let enhanced = ImageProcessing.rebuildPage(original: original, quad: page.quad,
                                                       rotationDegrees: page.rotationDegrees,
                                                       settings: page.settings)
            let savedName = try? LocalLibrary.shared.saveEnhanced(enhanced, documentID: docID, pageID: page.id)
            DispatchQueue.main.async {
                self.baseImage = base
                self.previewImage = enhanced
                if let savedName = savedName { self.draftPage.enhancedFileName = savedName }
                self.isApplying = false
            }
        }
    }

    private func saveAndClose() {
        draft.pages[pageIndex] = draftPage
        draft.updatedAt = Date()
        onSave(draft)
        presentationMode.wrappedValue.dismiss()
    }
}
