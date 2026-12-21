import SwiftUI
import PDFKit
import UIKit

struct PDFToolsView: View {
    @EnvironmentObject var store: DocumentStore
    @StateObject private var coordinator = ScanCoordinator()

    @State private var showPhotoPicker = false
    @State private var showFilePicker = false
    @State private var paper: PaperSize = .a4
    @State private var fitMode: PageFitMode = .fit
    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var shareItems: [Any] = []
    @State private var showShare = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("创建与导入")
                            .font(.system(size: 16, weight: .semibold))
                        HStack(spacing: 10) {
                            Button(action: { showPhotoPicker = true }) {
                                VStack(spacing: 6) {
                                    Image(systemName: "photo.stack")
                                        .font(.system(size: 22))
                                    Text("图片生成 PDF").font(.system(size: 14, weight: .medium))
                                }
                                .frame(maxWidth: .infinity, minHeight: 80)
                                .background(AppTheme.primarySoft)
                                .foregroundColor(AppTheme.primary)
                                .cornerRadius(10)
                            }
                            Button(action: { showFilePicker = true }) {
                                VStack(spacing: 6) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 22))
                                    Text("导入已有 PDF").font(.system(size: 14, weight: .medium))
                                }
                                .frame(maxWidth: .infinity, minHeight: 80)
                                .background(AppTheme.primarySoft)
                                .foregroundColor(AppTheme.primary)
                                .cornerRadius(10)
                            }
                        }
                        Text("图片生成 PDF 的纸张与适配")
                            .font(.system(size: 13))
                            .foregroundColor(AppTheme.textSecondary)
                        Picker("纸张", selection: $paper) {
                            ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        Picker("适配", selection: $fitMode) {
                            ForEach(PageFitMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                    }
                    .padding(16)
                    .background(AppTheme.card)
                    .cornerRadius(AppTheme.cornerRadius)
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("PDF 文件（\(store.pdfFiles.count)）")
                                .font(.system(size: 16, weight: .semibold))
                            Spacer()
                            if !store.pdfFiles.isEmpty {
                                Button(isSelecting ? "完成" : "多选合并") {
                                    isSelecting.toggle()
                                    selectedIDs.removeAll()
                                }
                                .font(.system(size: 13))
                            }
                        }
                        if isSelecting && selectedIDs.count >= 2 {
                            Button("合并所选 \(selectedIDs.count) 份 PDF") { mergeSelected() }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                        if store.pdfFiles.isEmpty {
                            EmptyStateView(icon: "doc.on.doc",
                                           title: "暂无 PDF 文件",
                                           message: "可从图片生成多页 PDF，或导入设备中的已有 PDF 进行合并、拆分、排序、旋转与压缩。")
                        } else {
                            ForEach(store.pdfFiles) { item in
                                HStack(spacing: 10) {
                                    if isSelecting {
                                        Button(action: {
                                            if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                            else { selectedIDs.insert(item.id) }
                                        }) {
                                            Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundColor(AppTheme.primary)
                                                .font(.system(size: 22))
                                        }
                                    }
                                    NavigationLink(destination: PDFFileDetailView(item: item)) {
                                        HStack(spacing: 12) {
                                            Image(systemName: "doc.fill")
                                                .font(.system(size: 24))
                                                .foregroundColor(AppTheme.primary)
                                                .frame(width: 40, height: 48)
                                                .background(AppTheme.primarySoft)
                                                .cornerRadius(8)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(item.title)
                                                    .font(.system(size: 15, weight: .medium))
                                                    .foregroundColor(AppTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text("\(item.pageCount) 页 · \(FormatHelper.fileSize(item.fileSize)) · \(FormatHelper.date(item.createdAt))")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(AppTheme.textSecondary)
                                            }
                                            Spacer()
                                        }
                                        .padding(.vertical, 4)
                                    }
                                    .disabled(isSelecting)
                                }
                                .padding(.vertical, 4)
                                Divider()
                            }
                        }
                    }
                    .padding(16)
                    .background(AppTheme.card)
                    .cornerRadius(AppTheme.cornerRadius)
                    .padding(.horizontal)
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
        .navigationTitle("PDF工具")
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(selectionLimit: 0, onSelect: { images in
                showPhotoPicker = false
                createFromImages(images)
            }, onCancel: { showPhotoPicker = false })
        }
        .sheet(isPresented: $showFilePicker) {
            PDFDocumentPicker(onPick: { urls in
                showFilePicker = false
                importPDFs(urls)
            }, onCancel: { showFilePicker = false })
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
        .alert(item: $coordinator.alertMessage) { message in
            Alert(title: Text("处理提示"), message: Text(message.message), dismissButton: .default(Text("确定")))
        }
    }

    private func createFromImages(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        coordinator.begin("正在生成 PDF")
        let settings = PrintSettings(paper: paper, fitMode: fitMode)
        let title = FormatHelper.defaultDocumentTitle(prefix: "图片PDF")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PDFEngine.createPDF(images: images, settings: settings)
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: title, ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: title,
                                                       pageCount: images.count, fileURL: url)
                    self.coordinator.finish()
                }
            } catch {
                DispatchQueue.main.async { self.coordinator.finish(error: error.localizedDescription) }
            }
        }
    }

    private func importPDFs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        for url in urls {
            let count = PDFEngine.pageCount(of: url)
            guard count > 0 else {
                coordinator.finish(error: "无法读取 PDF：\(url.lastPathComponent)")
                continue
            }
            do {
                _ = try store.addPDFFile(url: url, title: url.deletingPathExtension().lastPathComponent,
                                         pageCount: count)
            } catch {
                coordinator.finish(error: error.localizedDescription)
            }
        }
    }

    private func mergeSelected() {
        let urls = store.pdfFiles.filter { selectedIDs.contains($0.id) }.map { $0.fileURL }
        guard urls.count >= 2 else { return }
        coordinator.begin("正在合并 PDF")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PDFEngine.merge(urls: urls)
                let title = FormatHelper.defaultDocumentTitle(prefix: "合并PDF")
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: title, ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: title,
                                                       pageCount: PDFEngine.pageCount(of: url), fileURL: url)
                    self.isSelecting = false
                    self.selectedIDs.removeAll()
                    self.coordinator.finish()
                }
            } catch {
                DispatchQueue.main.async { self.coordinator.finish(error: error.localizedDescription) }
            }
        }
    }
}

/// 单个 PDF 文件的操作详情
struct PDFFileDetailView: View {
    @Environment(\.presentationMode) var presentationMode
    @EnvironmentObject var store: DocumentStore
    let item: PDFFileItem

    @State private var showPreview = false
    @State private var showPageManager = false
    @State private var quality: PDFCompressionQuality = .medium
    @State private var repagePaper: PaperSize = .a4
    @State private var repageFit: PageFitMode = .fit
    @State private var isBusy = false
    @State private var progress: Double? = nil
    @State private var message: String? = nil
    @State private var showMessage = false
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showDeleteConfirm = false

    var body: some View {
        contentWithSheets
            .alert("重命名", isPresented: $showRename) {
                TextField("文件名", text: $renameText)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    if !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                        var updated = item
                        updated.title = renameText
                        store.renamePDFFile(updated)
                    }
                }
            }
            .alert("确认删除", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    store.deletePDFFile(item)
                    presentationMode.wrappedValue.dismiss()
                }
            } message: {
                Text("将从「我的文件」中移除「\(item.title)」并删除对应本地文件。")
            }
            .alert(isPresented: $showMessage) {
                Alert(title: Text("压缩结果"), message: Text(message ?? ""), dismissButton: .default(Text("确定")))
            }
    }

    private var contentWithSheets: some View {
        baseContent
            .sheet(isPresented: $showPreview) {
                PDFPreviewView(url: item.fileURL, title: item.title)
            }
            .sheet(isPresented: $showPageManager) {
                NavigationView { PDFPageManagerView(item: item) }
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: shareItems)
            }
            .overlay(Group {
                if isBusy { ProcessingOverlay(title: "正在处理 PDF", progress: progress, cancel: nil) }
            })
    }

    private var baseContent: some View {
        List {
            fileInfoSection
            pageOperationSection
            compressSection
            Section {
                Button("重命名") { renameText = item.title; showRename = true }
                Button("删除此 PDF", role: .destructive) { showDeleteConfirm = true }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("PDF 操作")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var fileInfoSection: some View {
        Section(header: Text("文件信息")) {
            HStack {
                Image(systemName: "doc.fill")
                    .foregroundColor(AppTheme.primary)
                VStack(alignment: .leading) {
                    Text(item.title).font(.system(size: 16, weight: .semibold))
                    Text("\(item.pageCount) 页 · \(FormatHelper.fileSize(item.fileSize))")
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.textSecondary)
                }
            }
            Button("预览 PDF") { showPreview = true }
            Button("分享 / 导出") { shareItems = [item.fileURL]; showShare = true }
        }
    }

    private var pageOperationSection: some View {
        Section(header: Text("页面操作")) {
            Button("页面排序 / 旋转 / 删除 / 拆分") { showPageManager = true }
            NavigationLink("重新排版页面尺寸") {
                PDFRepageView(item: item)
            }
        }
    }

    private var compressSection: some View {
        Section(header: Text("压缩")) {
            Text("压缩会按所选质量重新编码页面图像，可能造成画质下降；原文件保留，不会覆盖。")
                .font(.system(size: 12))
                .foregroundColor(AppTheme.textSecondary)
            Picker("压缩质量", selection: $quality) {
                ForEach(PDFCompressionQuality.allCases) { Text($0.rawValue).tag($0) }
            }
            Button("开始压缩并另存") { compress() }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func compress() {
        isBusy = true
        progress = 0
        let url = item.fileURL
        let selectedQuality = quality
        let originalSize = item.fileSize
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PDFEngine.compress(url: url, quality: selectedQuality,
                                                  progress: { p in
                                                    DispatchQueue.main.async { self.progress = p }
                                                  },
                                                  isCancelled: { false })
                let (name, outURL) = try LocalLibrary.shared.saveExportData(data, baseName: item.title, ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: item.title,
                                                       pageCount: PDFEngine.pageCount(of: outURL), fileURL: outURL)
                    self.isBusy = false
                    self.progress = nil
                    self.message = "压缩完成：\(FormatHelper.fileSize(originalSize)) → \(FormatHelper.fileSize(Int64(data.count)))。已另存为新文件，原文件保留。"
                    self.showMessage = true
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.progress = nil
                    self.message = error.localizedDescription
                    self.showMessage = true
                }
            }
        }
    }
}

/// 已有 PDF 的页面尺寸重排（适合打印）
struct PDFRepageView: View {
    @EnvironmentObject var store: DocumentStore
    let item: PDFFileItem
    @State private var paper: PaperSize = .a4
    @State private var fitMode: PageFitMode = .fit
    @State private var isBusy = false
    @State private var message: String? = nil
    @State private var showMessage = false

    var body: some View {
        VStack(spacing: 16) {
            Text("将 PDF 每页按目标纸张重新排版，用于打印适配。")
                .font(.system(size: 13))
                .foregroundColor(AppTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("目标纸张", selection: $paper) {
                ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            Picker("适配方式", selection: $fitMode) {
                ForEach(PageFitMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            Button("按所选纸张另存") { repage() }
                .buttonStyle(PrimaryButtonStyle())
            Spacer()
        }
        .padding(16)
        .navigationTitle("重新排版页面尺寸")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(Group {
            if isBusy { ProcessingOverlay(title: "正在重新排版", progress: nil, cancel: nil) }
        })
        .alert(isPresented: $showMessage) {
            Alert(title: Text("操作结果"), message: Text(message ?? ""), dismissButton: .default(Text("确定")))
        }
    }

    private func repage() {
        isBusy = true
        let source = item.fileURL
        let settings = PrintSettings(paper: paper, fitMode: fitMode)
        let baseTitle = item.title
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let doc = PDFDocument(url: source) else {
                    throw ProcessingError.pdfLoadFailed(source.lastPathComponent)
                }
                var images: [UIImage] = []
                for i in 0..<doc.pageCount {
                    guard let page = doc.page(at: i) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    let scale = min(2000 / max(bounds.width, 1), 2000 / max(bounds.height, 1), 2.0)
                    let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                    let format = UIGraphicsImageRendererFormat.default()
                    format.scale = 1.0
                    let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                        ctx.cgContext.setFillColor(UIColor.white.cgColor)
                        ctx.cgContext.fill(CGRect(origin: .zero, size: size))
                        ctx.cgContext.scaleBy(x: scale, y: scale)
                        page.draw(with: .mediaBox, to: ctx.cgContext)
                    }
                    images.append(img)
                }
                let data = try PrintLayout.makePDF(images: images, settings: settings)
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: "\(baseTitle)_\(paper.rawValue)排版", ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: "\(baseTitle)_\(paper.rawValue)排版",
                                                       pageCount: images.count, fileURL: url)
                    self.isBusy = false
                    self.message = "已按 \(paper.rawValue) 另存为打印版 PDF，原文件保留。"
                    self.showMessage = true
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.message = error.localizedDescription
                    self.showMessage = true
                }
            }
        }
    }
}
