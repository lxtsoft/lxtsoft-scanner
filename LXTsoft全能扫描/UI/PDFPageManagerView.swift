import SwiftUI
import PDFKit
import UIKit

/// PDF 页面管理：排序、旋转、删除、拆分提取
struct PDFPageManagerView: View {
    @Environment(\.presentationMode) var presentationMode
    @EnvironmentObject var store: DocumentStore

    let item: PDFFileItem
    @State private var specs: [PDFPageSpec] = []
    @State private var thumbnails: [UIImage] = []
    @State private var selectedForSplit: Set<Int> = []
    @State private var isBusy = false
    @State private var message: String? = nil
    @State private var showMessage = false

    var body: some View {
        VStack(spacing: 0) {
            if isBusy {
                ProcessingOverlay(title: "正在处理 PDF 页面", progress: nil, cancel: nil)
            }
            HStack {
                Text("共 \(specs.count) 页 · 可调整顺序、旋转、删除或勾选拆分")
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.textSecondary)
                Spacer()
                Button(selectedForSplit.count == specs.count ? "取消全选" : "全选") {
                    if selectedForSplit.count == specs.count {
                        selectedForSplit.removeAll()
                    } else {
                        selectedForSplit = Set(0..<specs.count)
                    }
                }
                .font(.system(size: 13))
            }
            .padding(.horizontal)

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(specs.enumerated()), id: \.offset) { index, spec in
                        pageRow(index: index, spec: spec)
                    }
                }
                .padding()
            }

            Divider()
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Button("保存页面编辑") { saveEdits() }
                        .buttonStyle(PrimaryButtonStyle())
                    Button("拆分所选页") { splitSelected() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(selectedForSplit.isEmpty)
                }
                .padding(.horizontal)
                .padding(.top, 8)
                Button("返回") { presentationMode.wrappedValue.dismiss() }
                    .font(.system(size: 14))
                    .foregroundColor(AppTheme.textSecondary)
                    .padding(.bottom, 8)
            }
        }
        .navigationTitle("页面管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadPages() }
        .alert(isPresented: $showMessage) {
            Alert(title: Text("操作结果"), message: Text(message ?? ""), dismissButton: .default(Text("确定")))
        }
    }

    private func pageRow(index: Int, spec: PDFPageSpec) -> some View {
        HStack(spacing: 10) {
            Button(action: {
                if selectedForSplit.contains(index) {
                    selectedForSplit.remove(index)
                } else {
                    selectedForSplit.insert(index)
                }
            }) {
                Image(systemName: selectedForSplit.contains(index) ? "checkmark.square.fill" : "square")
                    .foregroundColor(AppTheme.primary)
                    .font(.system(size: 20))
            }
            if index < thumbnails.count {
                Image(uiImage: thumbnails[index])
                    .resizable()
                    .scaledToFit()
                    .frame(width: 62, height: 84)
                    .background(Color.white)
                    .cornerRadius(4)
                    .overlay(Rectangle().stroke(AppTheme.border, lineWidth: 1))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("第 \(index + 1) 页（原第 \(spec.sourceIndex + 1) 页）")
                    .font(.system(size: 14, weight: .medium))
                Text("旋转 \(spec.rotation)°")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.textSecondary)
                HStack(spacing: 6) {
                    pageButton("arrow.up", disabled: index == 0) { move(from: index, to: index - 1) }
                    pageButton("arrow.down", disabled: index == specs.count - 1) { move(from: index, to: index + 1) }
                    pageButton("rotate.right", disabled: false) { rotate(at: index) }
                    pageButton("trash", disabled: false) { remove(at: index) }
                }
            }
            Spacer()
        }
        .padding(10)
        .background(AppTheme.card)
        .cornerRadius(10)
    }

    private func pageButton(_ icon: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .frame(width: 30, height: 28)
                .background(disabled ? Color.gray.opacity(0.1) : AppTheme.primarySoft)
                .foregroundColor(disabled ? .gray : AppTheme.primary)
                .cornerRadius(6)
        }
        .disabled(disabled)
    }

    private func loadPages() {
        guard let doc = PDFDocument(url: item.fileURL) else {
            message = "无法读取该 PDF 文件。"
            showMessage = true
            return
        }
        specs = (0..<doc.pageCount).map { PDFPageSpec(sourceIndex: $0, rotation: 0) }
        thumbnails = []
        for index in 0..<doc.pageCount {
            guard let page = doc.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = min(120 / max(bounds.width, 1), 160 / max(bounds.height, 1))
            let size = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(CGRect(origin: .zero, size: size))
                ctx.cgContext.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: ctx.cgContext)
            }
            thumbnails.append(img)
        }
    }

    private func move(from: Int, to: Int) {
        guard to >= 0 && to < specs.count else { return }
        let itemMove = specs.remove(at: from)
        specs.insert(itemMove, at: to)
        let thumb = thumbnails.remove(at: from)
        thumbnails.insert(thumb, at: to)
        selectedForSplit = Set(selectedForSplit.compactMap { idx in
            if idx == from { return to }
            if from < to && idx > from && idx <= to { return idx - 1 }
            if from > to && idx >= to && idx < from { return idx + 1 }
            return idx
        })
    }

    private func rotate(at index: Int) {
        specs[index].rotation = (specs[index].rotation + 90) % 360
    }

    private func remove(at index: Int) {
        guard specs.count > 1 else {
            message = "至少需要保留一页。"
            showMessage = true
            return
        }
        specs.remove(at: index)
        if index < thumbnails.count { thumbnails.remove(at: index) }
        selectedForSplit.removeAll()
    }

    private func saveEdits() {
        isBusy = true
        let source = item.fileURL
        let finalSpecs = specs
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PDFEngine.rebuild(sourceURL: source, specs: finalSpecs)
                let (name, url) = try LocalLibrary.shared.saveExportData(
                    data, baseName: "\(self.item.title)_编辑", ext: "pdf")
                DispatchQueue.main.async {
                    var updated = self.item
                    updated.fileName = name
                    updated.inExports = true
                    updated.pageCount = finalSpecs.count
                    updated.fileSize = Int64(data.count)
                    self.store.updatePDFFileRecord(updated)
                    _ = url
                    self.isBusy = false
                    self.message = "页面编辑已保存，可在「我的文件」中查看。"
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

    private func splitSelected() {
        let indices = selectedForSplit.sorted()
        guard !indices.isEmpty else { return }
        isBusy = true
        let source = item.fileURL
        let baseTitle = item.title
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try PDFEngine.extractPages(from: source, indices: indices)
                let (name, url) = try LocalLibrary.shared.saveExportData(
                    data, baseName: "\(baseTitle)_拆分", ext: "pdf")
                DispatchQueue.main.async {
                    _ = self.store.registerExportedPDF(name: name, title: "\(baseTitle)_拆分",
                                                       pageCount: indices.count, fileURL: url)
                    self.isBusy = false
                    self.message = "已拆分为新 PDF（\(indices.count) 页），并保存到「我的文件」。"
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
