import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: DocumentStore
    @EnvironmentObject var router: TabRouter

    private var totalPages: Int {
        store.documents.reduce(0) { $0 + $1.pages.count }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "shield.checkered")
                            .foregroundColor(AppTheme.success)
                        Text("离线本地处理 · 原图永不覆盖")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(AppTheme.success)
                    }
                    Text("LXTsoft全能扫描")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(AppTheme.textPrimary)
                    Text("把纸质文件处理为清晰规整的扫描件与适合打印的 PDF")
                        .font(.system(size: 14))
                        .foregroundColor(AppTheme.textSecondary)
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(AppTheme.background)

            Section(header: Text("概览")) {
                HStack(spacing: 8) {
                    statCell(value: "\(store.documents.count)", label: "扫描文档")
                    statCell(value: "\(store.pdfFiles.count)", label: "PDF 文件")
                    statCell(value: "\(totalPages)", label: "累计页面")
                }
                .padding(.vertical, 4)
            }

            Section(header: Text("快捷入口")) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    shortcut(icon: "doc.text.viewfinder", title: "文件扫描", subtitle: "相机 / 相册", color: AppTheme.primary) {
                        router.selected = 1
                    }
                    shortcut(icon: "printer.fill", title: "一键打印增强", subtitle: "自动排版导出", color: Color(red: 0.09, green: 0.55, blue: 0.48)) {
                        router.selected = 2
                    }
                    shortcut(icon: "doc.on.doc.fill", title: "PDF工具", subtitle: "合并 / 拆分 / 压缩", color: Color(red: 0.78, green: 0.42, blue: 0.12)) {
                        router.selected = 3
                    }
                    shortcut(icon: "folder.fill", title: "我的文件", subtitle: "本地管理", color: Color(red: 0.45, green: 0.32, blue: 0.68)) {
                        router.selected = 4
                    }
                }
                .padding(.vertical, 4)
            }

            if !store.documents.isEmpty {
                Section(header: Text("最近文档")) {
                    ForEach(store.documents.prefix(5)) { doc in
                        NavigationLink(destination: DocumentDetailView(document: doc)) {
                            HStack(spacing: 12) {
                                documentThumbnail(doc)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(doc.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(AppTheme.textPrimary)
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

            Section(header: Text("隐私说明")) {
                Text("照片与文档默认仅在 iPhone 本地处理，不上传云端，不强制登录，无广告。相机与相册权限仅用于导入和处理你主动选择的文档。")
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.textSecondary)
                    .padding(.vertical, 2)
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("首页")
    }

    private func statCell(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(AppTheme.primary)
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(AppTheme.card)
        .cornerRadius(10)
    }

    private func shortcut(icon: String, title: String, subtitle: String,
                          color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 24))
                    .foregroundColor(color)
                    .frame(width: 40, height: 40)
                    .background(color.opacity(0.12))
                    .cornerRadius(10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AppTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(AppTheme.card)
            .cornerRadius(AppTheme.cornerRadius)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func documentThumbnail(_ doc: ScanDocument) -> some View {
        Group {
            if let first = doc.pages.first,
               let img = LocalLibrary.shared.loadPageImage(document: doc, page: first) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "doc.text")
                    .foregroundColor(AppTheme.primary)
            }
        }
        .frame(width: 46, height: 56)
        .background(AppTheme.primarySoft)
        .cornerRadius(6)
        .clipped()
    }
}
