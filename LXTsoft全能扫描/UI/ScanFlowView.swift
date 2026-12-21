import SwiftUI
import UIKit

struct ScanFlowView: View {
    @EnvironmentObject var store: DocumentStore
    @StateObject private var coordinator = ScanCoordinator()

    @State private var currentDocument: ScanDocument? = nil
    @State private var showCamera = false
    @State private var showRawCamera = false
    @State private var showPhotoPicker = false
    @State private var editingPageIndex: PageSelection? = nil
    @State private var replacePageIndex: Int? = nil
    @State private var shareURL: URL? = nil
    @State private var showShare = false
    @State private var showRename = false
    @State private var renameText = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Button(action: {
                            replacePageIndex = nil
                            showCamera = true
                        }) {
                            VStack(spacing: 8) {
                                Image(systemName: "camera.viewfinder")
                                    .font(.system(size: 26))
                                Text("相机拍摄扫描")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("自动抓取四角")
                                    .font(.system(size: 12))
                                    .opacity(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 108)
                            .background(AppTheme.primary)
                            .foregroundColor(.white)
                            .cornerRadius(AppTheme.cornerRadius)
                        }

                        Button(action: {
                            replacePageIndex = nil
                            showPhotoPicker = true
                        }) {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 26))
                                Text("相册导入")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("自动裁边增强")
                                    .font(.system(size: 12))
                                    .opacity(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 108)
                            .background(AppTheme.primarySoft)
                            .foregroundColor(AppTheme.primary)
                            .cornerRadius(AppTheme.cornerRadius)
                        }
                    }
                    .padding(.horizontal)

                    Button(action: {
                        replacePageIndex = nil
                        showRawCamera = true
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "camera.aperture")
                            Text("原生相机（保留镜头原片，可手动四角裁剪）")
                                .font(.system(size: 13))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12))
                        }
                        .foregroundColor(AppTheme.textSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppTheme.card)
                        .cornerRadius(10)
                    }
                    .padding(.horizontal)

                    if let doc = currentDocument {
                        documentPanel(doc)
                    } else {
                        EmptyStateView(icon: "doc.text.viewfinder",
                                       title: "尚未开始扫描",
                                       message: "使用相机拍摄纸质文件，或从相册选择已有照片。所有处理在设备本地完成。")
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
        .navigationTitle("文件扫描")
        .sheet(isPresented: $showCamera) {
            DocumentCamera(onFinish: { images in
                showCamera = false
                importImages(images, source: .visionKit)
            }, onCancel: { showCamera = false })
        }
        .sheet(isPresented: $showRawCamera) {
            ManualDocumentCamera(onFinish: { images in
                showRawCamera = false
                importImages(images, source: .rawCamera)
            }, onCancel: { showRawCamera = false })
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(selectionLimit: 0, onSelect: { images in
                showPhotoPicker = false
                importImages(images, source: .library)
            }, onCancel: { showPhotoPicker = false })
        }
        .sheet(item: $editingPageIndex) { selection in
            if let doc = currentDocument {
                NavigationView {
                    PageEditorView(document: doc, pageIndex: selection.id,
                                   onSave: { updated in
                                    currentDocument = updated
                                    store.updateDocument(updated)
                                   },
                                   onReplacePhoto: {
                                    replacePageIndex = selection.id
                                    editingPageIndex = nil
                                    showPhotoPicker = true
                                   })
                }
            }
        }
        .sheet(isPresented: $showShare) {
            if let url = shareURL { ShareSheet(items: [url]) }
        }
        .alert("重命名文档", isPresented: $showRename) {
            TextField("文档名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let doc = currentDocument, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    var updated = doc
                    updated.title = renameText
                    currentDocument = updated
                    store.updateDocument(updated)
                }
            }
        }
        .alert(item: $coordinator.alertMessage) { message in
            Alert(title: Text("处理提示"), message: Text(message.message), dismissButton: .default(Text("确定")))
        }
    }

    private func documentPanel(_ doc: ScanDocument) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title)
                        .font(.system(size: 18, weight: .semibold))
                    Text("\(doc.pages.count) 页 · 原图已保留")
                        .font(.system(size: 13))
                        .foregroundColor(AppTheme.textSecondary)
                }
                Spacer()
                Button("重命名") {
                    renameText = doc.title
                    showRename = true
                }
                .font(.system(size: 14))
            }

            // 纸张与适配设置
            VStack(alignment: .leading, spacing: 8) {
                Text("导出纸张与排版")
                    .font(.system(size: 14, weight: .medium))
                HStack(spacing: 8) {
                    Picker("纸张", selection: bindingPrint(\.paper)) {
                        ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
                Picker("适配方式", selection: bindingPrint(\.fitMode)) {
                    ForEach(PageFitMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(SegmentedPickerStyle())
                if doc.printSettings.fitMode == .fill {
                    Text("「填满页面」可能裁掉超出纸张的内容；如需完整保留请使用「适合页面」。")
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.danger)
                }
            }
            .padding(12)
            .background(AppTheme.primarySoft)
            .cornerRadius(10)

            // 页面网格
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 12) {
                ForEach(Array(doc.pages.enumerated()), id: \.offset) { index, page in
                    pageCell(doc: doc, page: page, index: index, total: doc.pages.count)
                }
            }

            HStack(spacing: 10) {
                Button("继续拍摄 / 添加页") {
                    replacePageIndex = nil
                    showCamera = true
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("导出 PDF 并分享") { exportPDF() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            Button("新建空白扫描文档") {
                currentDocument = nil
            }
            .font(.system(size: 13))
            .foregroundColor(AppTheme.textSecondary)
            .frame(maxWidth: .infinity)
        }
        .padding(16)
        .background(AppTheme.card)
        .cornerRadius(AppTheme.cornerRadius)
        .padding(.horizontal)
    }

    private func pageCell(doc: ScanDocument, page: ScanPage, index: Int, total: Int) -> some View {
        VStack(spacing: 6) {
            Button(action: { editingPageIndex = PageSelection(id: index) }) {
                ZStack(alignment: .topLeading) {
                    if let img = LocalLibrary.shared.loadPageImage(document: doc, page: page) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.gray.opacity(0.15)
                    }
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(5)
                        .background(AppTheme.primary)
                        .cornerRadius(6)
                }
                .frame(height: 125)
                .cornerRadius(8)
                .clipped()
            }
            HStack(spacing: 2) {
                smallIcon("arrow.up", disabled: index == 0) { movePage(in: doc, from: index, to: index - 1) }
                smallIcon("arrow.down", disabled: index == total - 1) { movePage(in: doc, from: index, to: index + 1) }
                smallIcon("arrow.clockwise", disabled: false) { rotateQuick(in: doc, at: index) }
                smallIcon("trash", disabled: false) { deletePage(in: doc, at: index) }
            }
        }
    }

    private func smallIcon(_ name: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
                .background(disabled ? Color.gray.opacity(0.1) : AppTheme.primarySoft)
                .foregroundColor(disabled ? .gray : AppTheme.primary)
                .cornerRadius(5)
        }
        .disabled(disabled)
    }

    private func bindingPrint<T>(_ keyPath: WritableKeyPath<PrintSettings, T>) -> Binding<T> {
        Binding(
            get: { currentDocument?.printSettings[keyPath: keyPath] ?? PrintSettings.default[keyPath: keyPath] },
            set: { newValue in
                guard var doc = currentDocument else { return }
                doc.printSettings[keyPath: keyPath] = newValue
                currentDocument = doc
                store.updateDocument(doc)
            }
        )
    }

    // MARK: - 业务操作

    private enum ImageSource {
        case visionKit   // 系统文档相机：已完成实时边缘检测与透视矫正
        case rawCamera   // 原生相机：保留镜头原片，需完整检测/矫正/增强
        case library     // 相册导入：完整检测/矫正/增强
    }

    private func importImages(_ images: [UIImage], source: ImageSource) {
        guard !images.isEmpty else { return }
        let replacing = replacePageIndex
        replacePageIndex = nil
        coordinator.begin("正在导入并处理照片")
        let baseDoc: ScanDocument
        if let existing = currentDocument, let idx = replacing, idx < existing.pages.count {
            baseDoc = existing
        } else if let existing = currentDocument {
            baseDoc = existing
        } else {
            baseDoc = store.createDocument(title: FormatHelper.defaultDocumentTitle(prefix: "扫描件"),
                                           kind: .scan)
        }
        let docID = baseDoc.id
        let importSettings: EnhancementSettings = (source == .visionKit) ? .scanClean : .default
        let alreadyRectified = (source == .visionKit)
        let autoRotate = (source != .visionKit)
        DispatchQueue.global(qos: .userInitiated).async {
            let newPages = self.coordinator.importPages(images: images, documentID: docID,
                                                        settings: importSettings,
                                                        autoDetect: true,
                                                        autoRotate: autoRotate,
                                                        alreadyRectified: alreadyRectified)
            DispatchQueue.main.async {
                var updated = self.currentDocument?.id == docID ? self.currentDocument! : baseDoc
                if let idx = replacing, idx < updated.pages.count, !newPages.isEmpty {
                    updated.pages[idx] = newPages[0]
                    if newPages.count > 1 {
                        updated.pages.insert(contentsOf: Array(newPages.dropFirst()), at: idx + 1)
                    }
                } else {
                    updated.pages.append(contentsOf: newPages)
                }
                updated.updatedAt = Date()
                self.currentDocument = updated
                self.store.updateDocument(updated)
                self.coordinator.finish()
            }
        }
    }

    private func movePage(in doc: ScanDocument, from: Int, to: Int) {
        var updated = doc
        guard to >= 0 && to < updated.pages.count else { return }
        let item = updated.pages.remove(at: from)
        updated.pages.insert(item, at: to)
        updated.updatedAt = Date()
        currentDocument = updated
        store.updateDocument(updated)
    }

    private func rotateQuick(in doc: ScanDocument, at index: Int) {
        var updated = doc
        var page = updated.pages[index]
        page.rotationDegrees = (page.rotationDegrees + 90) % 360
        updated.pages[index] = page
        currentDocument = updated
        store.updateDocument(updated)
        let docID = updated.id
        let target = page
        DispatchQueue.global(qos: .userInitiated).async {
            guard let orig = LocalLibrary.shared.loadImage(LocalLibrary.shared.originalURL(documentID: docID, page: target)) else { return }
            let enhanced = ImageProcessing.rebuildPage(original: orig, quad: target.quad,
                                                       rotationDegrees: target.rotationDegrees,
                                                       settings: target.settings)
            if let name = try? LocalLibrary.shared.saveEnhanced(enhanced, documentID: docID, pageID: target.id) {
                DispatchQueue.main.async {
                    guard var latest = self.currentDocument, latest.id == docID,
                          index < latest.pages.count else { return }
                    latest.pages[index].enhancedFileName = name
                    self.currentDocument = latest
                    self.store.updateDocument(latest)
                }
            }
        }
    }

    private func deletePage(in doc: ScanDocument, at index: Int) {
        var updated = doc
        let removed = updated.pages.remove(at: index)
        LocalLibrary.shared.removeEnhanced(documentID: doc.id, fileName: removed.enhancedFileName)
        updated.updatedAt = Date()
        currentDocument = updated
        store.updateDocument(updated)
    }

    private func exportPDF() {
        guard let doc = currentDocument, !doc.pages.isEmpty else { return }
        coordinator.begin("正在导出 PDF")
        let docID = doc.id
        let settings = doc.printSettings
        let urls = doc.pages.map { page in
            LocalLibrary.shared.enhancedURL(for: doc, page: page)
                ?? LocalLibrary.shared.originalURL(for: doc, page: page)
        }
        let title = doc.title
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PrintLayout.makePDF(imageURLs: urls, settings: settings)
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: title, ext: "pdf")
                DispatchQueue.main.async {
                    self.store.registerExportedPDF(name: name, title: title,
                                                   pageCount: urls.count, fileURL: url)
                    self.shareURL = url
                    self.showShare = true
                    self.coordinator.finish()
                }
            } catch {
                DispatchQueue.main.async { self.coordinator.finish(error: error.localizedDescription) }
            }
        }
    }
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let message: String
}
