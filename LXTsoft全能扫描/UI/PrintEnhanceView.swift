import SwiftUI
import UIKit

struct PrintEnhanceView: View {
    @EnvironmentObject var store: DocumentStore
    @StateObject private var coordinator = ScanCoordinator()

    @State private var showPhotoPicker = false
    @State private var workingDoc: ScanDocument? = nil
    @State private var editingIndex: PageSelection? = nil
    @State private var enhanceSettings = EnhancementSettings(
        mode: .grayscale, brightness: 0.0, contrast: 1.10,
        sharpness: 0.45, denoise: 0.10,
        shadowRemoval: true, backgroundCleanup: true
    )
    @State private var printSettings = PrintSettings.default
    @State private var previewURL: URL? = nil
    @State private var showPDFPreview = false
    @State private var shareItems: [Any] = []
    @State private var showShare = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("自动完成边界识别、透视矫正、方向校正、阴影与背景处理、可读性增强和纸张排版。处理前可预览，所有原图保留。")
                            .font(.system(size: 13))
                            .foregroundColor(AppTheme.textSecondary)
                        Button(action: { showPhotoPicker = true }) {
                            HStack {
                                Image(systemName: "sparkles.rectangle.stack")
                                Text("从相册选择文件照片（支持多选）")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(AppTheme.primary)
                            .foregroundColor(.white)
                            .cornerRadius(11)
                        }
                    }
                    .padding(16)
                    .background(AppTheme.card)
                    .cornerRadius(AppTheme.cornerRadius)
                    .padding(.horizontal)

                    settingsCard

                    if let doc = workingDoc {
                        resultCard(doc)
                    } else {
                        EmptyStateView(icon: "printer.fill",
                                       title: "等待选择照片",
                                       message: "选择一张或多张文件照片后，将自动处理并合并为一份适合打印的多页 PDF。")
                    }
                }
                .padding(.vertical)
            }
        }
        .background(AppTheme.background.edgesIgnoringSafeArea(.all))
        .overlay(Group {
            if coordinator.isBusy {
                ProcessingOverlay(title: coordinator.statusText,
                                  progress: coordinator.progress,
                                  cancel: { coordinator.cancel() })
            }
        })
        .navigationTitle("一键打印增强")
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(selectionLimit: 0, onSelect: { images in
                showPhotoPicker = false
                process(images)
            }, onCancel: { showPhotoPicker = false })
        }
        .sheet(item: $editingIndex) { selection in
            if let doc = workingDoc {
                NavigationView {
                    PageEditorView(document: doc, pageIndex: selection.id,
                                   onSave: { updated in
                                    workingDoc = updated
                                    store.updateDocument(updated)
                                   },
                                   onReplacePhoto: { showPhotoPicker = true })
                }
            }
        }
        .sheet(isPresented: $showPDFPreview) {
            if let url = previewURL {
                NavigationView { PDFPreviewView(url: url, title: "打印排版预览") }
            }
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
        .alert(item: $coordinator.alertMessage) { message in
            Alert(title: Text("处理提示"), message: Text(message.message), dismissButton: .default(Text("确定")))
        }
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("增强设置")
                .font(.system(size: 15, weight: .semibold))
            Picker("色彩模式", selection: $enhanceSettings.mode) {
                ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            Toggle("去阴影与不均匀照明校正", isOn: $enhanceSettings.shadowRemoval)
            Toggle("背景清理与白底归一化", isOn: $enhanceSettings.backgroundCleanup)
            Toggle("文字与线条增强（对比度/锐化/降噪）", isOn: Binding(
                get: { enhanceSettings.sharpness > 0.01 || enhanceSettings.contrast > 1.001 },
                set: { enabled in
                    enhanceSettings.sharpness = enabled ? 0.35 : 0
                    enhanceSettings.contrast = enabled ? 1.12 : 1.0
                    enhanceSettings.denoise = enabled ? 0.15 : 0
                }
            ))

            Divider()
            Text("纸张与页面适配")
                .font(.system(size: 15, weight: .semibold))
            Picker("纸张尺寸", selection: $printSettings.paper) {
                ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            Picker("适配方式", selection: $printSettings.fitMode) {
                ForEach(PageFitMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            HStack {
                Text("页边距")
                Slider(value: $printSettings.marginMillimeters, in: 0...25, step: 1)
                Text("\(Int(printSettings.marginMillimeters)) mm")
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.textSecondary)
            }
            if printSettings.fitMode == .fill {
                Text("「填满页面」会按比例放大并可能裁掉边缘内容；如需完整保留请选择「适合页面」。")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.danger)
            }
        }
        .padding(16)
        .background(AppTheme.card)
        .cornerRadius(AppTheme.cornerRadius)
        .padding(.horizontal)
    }

    private func resultCard(_ doc: ScanDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("处理结果 · \(doc.pages.count) 页")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("重新选图") { showPhotoPicker = true }
                    .font(.system(size: 13))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(Array(doc.pages.enumerated()), id: \.offset) { index, page in
                    Button(action: { editingIndex = PageSelection(id: index) }) {
                        VStack(spacing: 4) {
                            if let img = LocalLibrary.shared.loadPageImage(document: doc, page: page) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.gray.opacity(0.15)
                            }
                        }
                        .frame(height: 120)
                        .cornerRadius(8)
                        .clipped()
                        .overlay(Text("\(index + 1)")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(5)
                                    .background(AppTheme.primary)
                                    .cornerRadius(6),
                                 alignment: .topLeading)
                    }
                }
            }

            HStack(spacing: 10) {
                Button("预览排版") { generatePreview(doc) }
                    .buttonStyle(SecondaryButtonStyle())
                Button("导出 PDF") { exportPDF(doc) }
                    .buttonStyle(PrimaryButtonStyle())
            }
            Button("导出增强后的图片") { exportImages(doc) }
                .buttonStyle(SecondaryButtonStyle())
            Text("导出文件已自动登记到「我的文件」；原图与增强版本分开保存，可随时重新处理。")
                .font(.system(size: 12))
                .foregroundColor(AppTheme.textSecondary)
        }
        .padding(16)
        .background(AppTheme.card)
        .cornerRadius(AppTheme.cornerRadius)
        .padding(.horizontal)
    }

    // MARK: - 业务操作

    private func process(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        var doc = store.createDocument(
            title: FormatHelper.defaultDocumentTitle(prefix: "打印增强"),
            kind: .print,
            printSettings: printSettings
        )
        doc.printSettings = printSettings
        coordinator.begin("正在自动完成打印增强")
        let docID = doc.id
        let settings = enhanceSettings
        DispatchQueue.global(qos: .userInitiated).async {
            let pages = self.coordinator.importPages(images: images, documentID: docID,
                                                     settings: settings,
                                                     autoDetect: true, autoRotate: true)
            DispatchQueue.main.async {
                doc.pages = pages
                doc.updatedAt = Date()
                self.workingDoc = doc
                self.store.updateDocument(doc)
                self.coordinator.finish()
            }
        }
    }

    private func generatePreview(_ doc: ScanDocument) {
        coordinator.begin("正在生成预览")
        let urls = pageURLs(doc)
        let settings = doc.printSettings
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PrintLayout.makePDF(imageURLs: urls, settings: settings)
                let (_, url) = try LocalLibrary.shared.saveExportData(data, baseName: "预览", ext: "pdf")
                DispatchQueue.main.async {
                    self.previewURL = url
                    self.showPDFPreview = true
                    self.coordinator.finish()
                }
            } catch {
                DispatchQueue.main.async { self.coordinator.finish(error: error.localizedDescription) }
            }
        }
    }

    private func exportPDF(_ doc: ScanDocument) {
        coordinator.begin("正在导出打印 PDF")
        let urls = pageURLs(doc)
        let settings = doc.printSettings
        let title = doc.title
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PrintLayout.makePDF(imageURLs: urls, settings: settings)
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: title, ext: "pdf")
                DispatchQueue.main.async {
                    self.store.registerExportedPDF(name: name, title: title,
                                                   pageCount: urls.count, fileURL: url)
                    self.shareItems = [url]
                    self.showShare = true
                    self.coordinator.finish()
                }
            } catch {
                DispatchQueue.main.async { self.coordinator.finish(error: error.localizedDescription) }
            }
        }
    }

    private func exportImages(_ doc: ScanDocument) {
        coordinator.begin("正在导出增强图片")
        let settings = doc.printSettings
        let snapshot = doc
        DispatchQueue.global(qos: .userInitiated).async {
            var urls: [URL] = []
            for page in snapshot.pages {
                guard let img = LocalLibrary.shared.loadPageImage(document: snapshot, page: page) else { continue }
                let pageImage = PrintLayout.renderPageImage(img, settings: settings)
                if let data = pageImage.jpegData(compressionQuality: 0.92),
                   let (_, url) = try? LocalLibrary.shared.saveExportData(data, baseName: "\(snapshot.title)_\(page.id.uuidString.prefix(8))", ext: "jpg") {
                    urls.append(url)
                }
            }
            DispatchQueue.main.async {
                self.shareItems = urls
                self.showShare = true
                self.coordinator.finish(error: urls.isEmpty ? ProcessingError.noImages.localizedDescription : nil)
            }
        }
    }

    private func pageURLs(_ doc: ScanDocument) -> [URL] {
        doc.pages.map {
            LocalLibrary.shared.enhancedURL(for: doc, page: $0)
                ?? LocalLibrary.shared.originalURL(for: doc, page: $0)
        }
    }
}
