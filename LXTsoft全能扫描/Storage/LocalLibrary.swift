import Foundation
import SwiftUI
import UIKit

/// 本地沙盒文件管理：原图、增强图、导出 PDF 分离保存，原图永不覆盖
final class LocalLibrary {
    static let shared = LocalLibrary()
    private init() {
        createDirectories()
    }

    private var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var libraryDirectory: URL {
        documentsDirectory.appendingPathComponent("Library", isDirectory: true)
    }

    var exportsDirectory: URL {
        documentsDirectory.appendingPathComponent("Exports", isDirectory: true)
    }

    var importsDirectory: URL {
        documentsDirectory.appendingPathComponent("Imports", isDirectory: true)
    }

    func directory(inExports: Bool) -> URL {
        inExports ? exportsDirectory : importsDirectory
    }

    private var manifestURL: URL {
        libraryDirectory.appendingPathComponent("manifest.json")
    }

    private func createDirectories() {
        let fm = FileManager.default
        for url in [libraryDirectory, exportsDirectory, importsDirectory] {
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
    }

    func documentDirectory(for documentID: UUID) -> URL {
        let url = libraryDirectory.appendingPathComponent(documentID.uuidString, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    private func originalsDirectory(for documentID: UUID) -> URL {
        let url = documentDirectory(for: documentID).appendingPathComponent("originals", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    private func enhancedDirectory(for documentID: UUID) -> URL {
        let url = documentDirectory(for: documentID).appendingPathComponent("enhanced", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    func originalURL(documentID: UUID, page: ScanPage) -> URL {
        originalsDirectory(for: documentID).appendingPathComponent(page.originalFileName)
    }

    func originalURL(for document: ScanDocument, page: ScanPage) -> URL {
        originalURL(documentID: document.id, page: page)
    }

    func enhancedURL(for document: ScanDocument, page: ScanPage) -> URL? {
        guard let name = page.enhancedFileName else { return nil }
        return enhancedDirectory(for: document.id).appendingPathComponent(name)
    }

    func saveOriginal(_ image: UIImage, documentID: UUID, pageID: UUID) throws -> String {
        let name = "\(pageID.uuidString).jpg"
        let url = originalsDirectory(for: documentID).appendingPathComponent(name)
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            throw ProcessingError.imageDecodeFailed
        }
        try data.write(to: url, options: .atomic)
        return name
    }

    func saveEnhanced(_ image: UIImage, documentID: UUID, pageID: UUID) throws -> String {
        let name = "\(pageID.uuidString).jpg"
        let url = enhancedDirectory(for: documentID).appendingPathComponent(name)
        guard let data = image.jpegData(compressionQuality: 0.92) else {
            throw ProcessingError.imageDecodeFailed
        }
        try data.write(to: url, options: .atomic)
        return name
    }

    func removeEnhanced(documentID: UUID, fileName: String?) {
        guard let fileName = fileName else { return }
        let url = enhancedDirectory(for: documentID).appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
    }

    func loadImage(_ url: URL?) -> UIImage? {
        guard let url = url else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func loadPageImage(document: ScanDocument, page: ScanPage, preferEnhanced: Bool = true) -> UIImage? {
        if preferEnhanced, let eurl = enhancedURL(for: document, page: page),
           let image = loadImage(eurl) {
            return image
        }
        return loadImage(originalURL(for: document, page: page))
    }

    func deleteDocumentDirectory(for documentID: UUID) {
        try? FileManager.default.removeItem(at: documentDirectory(for: documentID))
    }

    func uniqueExportFileName(base: String, ext: String) -> String {
        let safe = base.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: Date())
        let suffix = Int.random(in: 100...999)
        return "\(safe)_\(stamp)_\(suffix).\(ext)"
    }

    func saveExportData(_ data: Data, baseName: String, ext: String, toExports: Bool = true) throws -> (String, URL) {
        let name = uniqueExportFileName(base: baseName, ext: ext)
        let url = directory(inExports: toExports).appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return (name, url)
    }

    func copyPDFToLibrary(from url: URL, title: String) throws -> (String, Bool, Int64) {
        let data = try Data(contentsOf: url)
        let (name, target) = try saveExportData(data, baseName: title, ext: "pdf", toExports: false)
        return (name, false, Int64(data.count))
    }

    // MARK: - Manifest

    struct Manifest: Codable {
        var documents: [ScanDocument] = []
        var pdfFiles: [PDFFileItem] = []
    }

    func loadManifest() -> Manifest {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            return Manifest()
        }
        return manifest
    }

    func saveManifest(_ manifest: Manifest) {
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }
}

/// 全局文档索引与业务状态
final class DocumentStore: ObservableObject {
    @Published var documents: [ScanDocument] = []
    @Published var pdfFiles: [PDFFileItem] = []
    private let library = LocalLibrary.shared

    init() {
        reload()
    }

    func reload() {
        let manifest = library.loadManifest()
        documents = manifest.documents.sorted { $0.updatedAt > $1.updatedAt }
        pdfFiles = manifest.pdfFiles.sorted { $0.createdAt > $1.createdAt }
    }

    private func persist() {
        var manifest = LocalLibrary.Manifest()
        manifest.documents = documents
        manifest.pdfFiles = pdfFiles
        library.saveManifest(manifest)
    }

    func createDocument(title: String, kind: DocumentKind, pages: [ScanPage] = [],
                        printSettings: PrintSettings = .default) -> ScanDocument {
        let doc = ScanDocument(title: title, kind: kind, pages: pages, printSettings: printSettings)
        documents.insert(doc, at: 0)
        persist()
        return doc
    }

    func updateDocument(_ document: ScanDocument) {
        var updated = document
        updated.updatedAt = Date()
        if let idx = documents.firstIndex(where: { $0.id == updated.id }) {
            documents[idx] = updated
        } else {
            documents.insert(updated, at: 0)
        }
        persist()
    }

    func renameDocument(_ document: ScanDocument, to title: String) {
        var updated = document
        updated.title = title
        updateDocument(updated)
    }

    func deleteDocument(_ document: ScanDocument) {
        documents.removeAll { $0.id == document.id }
        library.deleteDocumentDirectory(for: document.id)
        persist()
    }

    func addPDFFile(url: URL, title: String, pageCount: Int) throws -> PDFFileItem {
        let (name, inExports, size) = try library.copyPDFToLibrary(from: url, title: title)
        let item = PDFFileItem(id: UUID(), title: title, fileName: name,
                               inExports: inExports, createdAt: Date(),
                               pageCount: pageCount, fileSize: size)
        pdfFiles.insert(item, at: 0)
        persist()
        return item
    }

    func registerExportedPDF(name: String, title: String, pageCount: Int, fileURL: URL) -> PDFFileItem {
        let size = (try? Data(contentsOf: fileURL).count) ?? 0
        let item = PDFFileItem(id: UUID(), title: title, fileName: name,
                               inExports: true, createdAt: Date(),
                               pageCount: pageCount, fileSize: Int64(size))
        pdfFiles.insert(item, at: 0)
        persist()
        return item
    }

    func renamePDFFile(_ item: PDFFileItem, to title: String) {
        guard let idx = pdfFiles.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = item
        updated.title = title
        pdfFiles[idx] = updated
        persist()
    }

    func updatePDFFileRecord(_ item: PDFFileItem) {
        guard let idx = pdfFiles.firstIndex(where: { $0.id == item.id }) else { return }
        pdfFiles[idx] = item
        persist()
    }

    func deletePDFFile(_ item: PDFFileItem) {
        pdfFiles.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: item.fileURL)
        persist()
    }
}
