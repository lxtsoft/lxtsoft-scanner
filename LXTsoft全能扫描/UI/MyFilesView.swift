import SwiftUI
import UIKit

struct MyFilesView: View {
    @EnvironmentObject var store: DocumentStore
    @State private var filter: FilterKind = .all

    enum FilterKind: String, CaseIterable, Identifiable {
        case all = "全部"
        case scan = "文件扫描"
        case print = "打印增强"
        case pdf = "PDF 文档"
        var id: String { rawValue }
    }

    private var visibleDocuments: [ScanDocument] {
        switch filter {
        case .all: return store.documents
        case .scan: return store.documents.filter { $0.kind == .scan }
        case .print: return store.documents.filter { $0.kind == .print }
        case .pdf: return []
        }
    }

    private var visiblePDFs: [PDFFileItem] {
        filter == .all || filter == .pdf ? store.pdfFiles : []
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("分类", selection: $filter) {
                ForEach(FilterKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle())
            .padding(.horizontal)
            .padding(.vertical, 8)

            if visibleDocuments.isEmpty && visiblePDFs.isEmpty {
                EmptyStateView(icon: "folder", title: "暂无文件",
                               message: "扫描、打印增强或导出的 PDF 都会保存在本机「我的文件」中。")
            } else {
                List {
                    if !visibleDocuments.isEmpty {
                        Section(header: Text("扫描与打印文档（\(visibleDocuments.count)）")) {
                            ForEach(visibleDocuments) { doc in
                                NavigationLink(destination: DocumentDetailView(document: doc)) {
                                    HStack(spacing: 12) {
                                        if let first = doc.pages.first,
                                           let img = LocalLibrary.shared.loadPageImage(document: doc, page: first) {
                                            Image(uiImage: img).resizable().scaledToFill()
                                                .frame(width: 46, height: 56)
                                                .cornerRadius(6).clipped()
                                        } else {
                                            Image(systemName: "doc.text")
                                                .font(.system(size: 22))
                                                .foregroundColor(AppTheme.primary)
                                                .frame(width: 46, height: 56)
                                                .background(AppTheme.primarySoft)
                                                .cornerRadius(6)
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(doc.title)
                                                .font(.system(size: 15, weight: .medium))
                                                .lineLimit(1)
                                            Text("\(doc.kind.rawValue) · \(doc.pages.count) 页 · \(FormatHelper.date(doc.updatedAt))")
                                                .font(.system(size: 12))
                                                .foregroundColor(AppTheme.textSecondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                    }

                    if !visiblePDFs.isEmpty {
                        Section(header: Text("PDF 文件（\(visiblePDFs.count)）")) {
                            ForEach(visiblePDFs) { item in
                                NavigationLink(destination: PDFFileDetailView(item: item)) {
                                    HStack(spacing: 12) {
                                        Image(systemName: "doc.fill")
                                            .font(.system(size: 22))
                                            .foregroundColor(AppTheme.primary)
                                            .frame(width: 46, height: 56)
                                            .background(AppTheme.primarySoft)
                                            .cornerRadius(6)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.system(size: 15, weight: .medium))
                                                .lineLimit(1)
                                            Text("\(item.pageCount) 页 · \(FormatHelper.fileSize(item.fileSize)) · \(FormatHelper.date(item.createdAt))")
                                                .font(.system(size: 12))
                                                .foregroundColor(AppTheme.textSecondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                    }
                }
                .listStyle(InsetGroupedListStyle())
            }
        }
        .navigationTitle("我的文件")
    }
}

/// 扫描/打印文档详情
struct DocumentDetailView: View {
    @Environment(\.presentationMode) var presentationMode
    @EnvironmentObject var store: DocumentStore
    @State var document: ScanDocument

    @State private var editingIndex: PageSelection? = nil
    @State private var replaceIndex: Int? = nil
    @State private var showReplacePicker = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showDeleteConfirm = false
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var isBusy = false
    @State private var message: String? = nil
    @State private var showMessage = false

    var body: some View {
        List {
            Section(header: Text("文档信息")) {
                Text(document.title)
                    .font(.system(size: 17, weight: .semibold))
                Text("\(document.kind.rawValue) · \(document.pages.count) 页 · 创建于 \(FormatHelper.date(document.createdAt))")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.textSecondary)
                Text("导出纸张：\(document.printSettings.paper.rawValue) · \(document.printSettings.fitMode.rawValue)")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.textSecondary)
                Text("原始照片独立保存，所有增强均可撤销并重新生成。")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.success)
            }

            if !document.pages.isEmpty {
                Section(header: Text("页面（点击编辑）")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                        ForEach(Array(document.pages.enumerated()), id: \.offset) { index, page in
                            Button(action: { editingIndex = PageSelection(id: index) }) {
                                ZStack(alignment: .topLeading) {
                                    if let img = LocalLibrary.shared.loadPageImage(document: document, page: page) {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        Color.gray.opacity(0.15)
                                    }
                                    Text("\(index + 1)")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(4)
                                        .background(AppTheme.primary)
                                        .cornerRadius(5)
                                }
                                .frame(height: 108)
                                .cornerRadius(6)
                                .clipped()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(header: Text("操作")) {
                Button("导出 PDF 并分享") { exportPDF() }
                Button("重命名") { renameText = document.title; showRename = true }
                Button("删除文档", role: .destructive) { showDeleteConfirm = true }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("文档详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingIndex) { selection in
            NavigationView {
                PageEditorView(document: document, pageIndex: selection.id,
                               onSave: { updated in
                                document = updated
                                store.updateDocument(updated)
                               },
                               onReplacePhoto: {
                                replaceIndex = selection.id
                                editingIndex = nil
                                showReplacePicker = true
                               })
            }
        }
        .sheet(isPresented: $showReplacePicker) {
            PhotoPicker(selectionLimit: 1, onSelect: { images in
                showReplacePicker = false
                if let first = images.first, let idx = replaceIndex {
                    replacePage(at: idx, with: first)
                }
            }, onCancel: { showReplacePicker = false })
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
        .overlay(Group {
            if isBusy { ProcessingOverlay(title: "正在导出 PDF", progress: nil, cancel: nil) }
        })
        .alert("重命名", isPresented: $showRename) {
            TextField("文档名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    var updated = document
                    updated.title = renameText
                    document = updated
                    store.updateDocument(updated)
                }
            }
        }
        .alert("确认删除", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                store.deleteDocument(document)
                presentationMode.wrappedValue.dismiss()
            }
        } message: {
            Text("将删除「\(document.title)」及其本地处理文件，此操作不可撤销。")
        }
        .alert(isPresented: $showMessage) {
            Alert(title: Text("导出结果"), message: Text(message ?? ""), dismissButton: .default(Text("确定")))
        }
    }

    private func replacePage(at index: Int, with image: UIImage) {
        let normalized = ImageProcessing.normalized(image)
        let newID = UUID()
        do {
            let origName = try LocalLibrary.shared.saveOriginal(normalized, documentID: document.id, pageID: newID)
            let quad = DocumentDetector.detectQuadrilateral(in: normalized)
            let enhanced = ImageProcessing.rebuildPage(original: normalized, quad: quad,
                                                       rotationDegrees: 0, settings: .default)
            let enhName = try LocalLibrary.shared.saveEnhanced(enhanced, documentID: document.id, pageID: newID)
            var updated = document
            guard index < updated.pages.count else { return }
            let old = updated.pages[index]
            updated.pages[index] = ScanPage(id: newID, originalFileName: origName,
                                            enhancedFileName: enhName, quad: quad)
            LocalLibrary.shared.removeEnhanced(documentID: document.id, fileName: old.enhancedFileName)
            updated.updatedAt = Date()
            document = updated
            store.updateDocument(updated)
        } catch {
            message = error.localizedDescription
            showMessage = true
        }
    }

    private func exportPDF() {
        guard !document.pages.isEmpty else {
            message = "该文档没有页面。"
            showMessage = true
            return
        }
        isBusy = true
        let snapshot = document
        let urls = document.pages.map {
            LocalLibrary.shared.enhancedURL(for: document, page: $0)
                ?? LocalLibrary.shared.originalURL(for: document, page: $0)
        }
        let settings = document.printSettings
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PrintLayout.makePDF(imageURLs: urls, settings: settings)
                let (name, url) = try LocalLibrary.shared.saveExportData(data, baseName: snapshot.title, ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: snapshot.title,
                                                       pageCount: urls.count, fileURL: url)
                    self.shareItems = [url]
                    self.showShare = true
                    self.isBusy = false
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
