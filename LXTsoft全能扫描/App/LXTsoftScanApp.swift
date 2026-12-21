import SwiftUI

@main
struct LXTsoftScanApp: App {
    @StateObject private var store = DocumentStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .preferredColorScheme(.light)
        }
    }
}

struct RootTabView: View {
    @EnvironmentObject var store: DocumentStore
    @StateObject private var router = TabRouter()

    var body: some View {
        TabView(selection: $router.selected) {
            NavigationView { HomeView() }
                .tabItem {
                    Label("首页", systemImage: "house.fill")
                }
                .tag(0)

            NavigationView { ScanFlowView() }
                .tabItem {
                    Label("文件扫描", systemImage: "doc.text.viewfinder")
                }
                .tag(1)

            NavigationView { PrintEnhanceView() }
                .tabItem {
                    Label("一键打印增强", systemImage: "printer.fill")
                }
                .tag(2)

            NavigationView { PDFToolsView() }
                .tabItem {
                    Label("PDF工具", systemImage: "doc.on.doc.fill")
                }
                .tag(3)

            NavigationView { MyFilesView() }
                .tabItem {
                    Label("我的文件", systemImage: "folder.fill")
                }
                .tag(4)
        }
        .accentColor(AppTheme.primary)
        .environmentObject(router)
    }
}
