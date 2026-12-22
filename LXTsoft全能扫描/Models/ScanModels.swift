import Foundation
import CoreGraphics

// MARK: - 几何与编码辅助

struct CodablePoint: Codable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

/// 文档四角，归一化坐标 (0...1)，顺序：左上、右上、右下、左下
struct Quadrilateral: Codable, Equatable {
    var tl: CodablePoint
    var tr: CodablePoint
    var br: CodablePoint
    var bl: CodablePoint

    static let full = Quadrilateral(
        tl: CodablePoint(x: 0, y: 0),
        tr: CodablePoint(x: 1, y: 0),
        br: CodablePoint(x: 1, y: 1),
        bl: CodablePoint(x: 0, y: 1)
    )

    var points: [CGPoint] { [tl.cgPoint, tr.cgPoint, br.cgPoint, bl.cgPoint] }

    func inset(_ ratio: CGFloat) -> Quadrilateral {
        func clamp(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
        let c = CGPoint(x: (tl.x + tr.x + br.x + bl.x) / 4,
                        y: (tl.y + tr.y + br.y + bl.y) / 4)
        func move(_ p: CodablePoint) -> CodablePoint {
            let dx = CGFloat(p.x) - c.x
            let dy = CGFloat(p.y) - c.y
            return CodablePoint(x: clamp(CGFloat(p.x) - dx * ratio),
                                y: clamp(CGFloat(p.y) - dy * ratio))
        }
        return Quadrilateral(tl: move(tl), tr: move(tr), br: move(br), bl: move(bl))
    }

    var isValid: Bool {
        let p = points
        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot(a.x - b.x, a.y - b.y)
        }
        return dist(p[0], p[1]) > 0.08 && dist(p[1], p[2]) > 0.08 &&
               dist(p[2], p[3]) > 0.08 && dist(p[3], p[0]) > 0.08
    }
}

// MARK: - 增强设置

enum ScanMode: String, Codable, CaseIterable, Identifiable {
    case color = "彩色"
    case grayscale = "灰度"
    case blackAndWhite = "黑白"

    var id: String { rawValue }
}

struct EnhancementSettings: Codable, Equatable {
    /// 默认走灰度文档模式：局部背景除法归一化产出「纯白纸面 + 黑字」，
    /// 与扫描全能王默认的增亮/黑白文档效果一致；彩色会保留纸色与阴影色偏，故不作为默认。
    var mode: ScanMode = .grayscale
    var brightness: Double = 0.0        // -0.5 ... 0.5
    var contrast: Double = 1.06         // 0.5 ... 2.0
    var sharpness: Double = 0.35        // 0 ... 1
    var denoise: Double = 0.10          // 0 ... 1
    var shadowRemoval: Bool = true
    var backgroundCleanup: Bool = true

    static let `default` = EnhancementSettings()

    /// 无损直通：用于系统 VisionKit 已完成矫正与增强的相机扫描件
    static let passthrough = EnhancementSettings(
        mode: .color, brightness: 0.0, contrast: 1.0,
        sharpness: 0.0, denoise: 0.0,
        shadowRemoval: false, backgroundCleanup: false
    )

    /// 系统 VisionKit 相机已完成透视矫正，但输出仍带不均匀照明与阴影：
    /// 走完整文档归一化（只把纸面锚白、墨迹压黑，不会把整页调灰），并做轻度清晰化。
    static let scanClean = EnhancementSettings(
        mode: .grayscale, brightness: 0.0, contrast: 1.06,
        sharpness: 0.40, denoise: 0.12,
        shadowRemoval: true, backgroundCleanup: true
    )

    var isDefault: Bool { self == .default }
}

// MARK: - 打印排版

enum PaperSize: String, Codable, CaseIterable, Identifiable {
    case a4 = "A4"
    case a3 = "A3"
    case a5 = "A5"
    case b5 = "B5"
    case letter = "Letter"

    var id: String { rawValue }

    /// 纸张物理尺寸（毫米）
    var millimeters: (width: CGFloat, height: CGFloat) {
        switch self {
        case .a4: return (210, 297)
        case .a3: return (297, 420)
        case .a5: return (148, 210)
        case .b5: return (176, 250)
        case .letter: return (215.9, 279.4)
        }
    }

    /// PDF 页面尺寸（点，72 pt = 1 inch）
    var points: CGSize {
        let mm = millimeters
        let factor: CGFloat = 72.0 / 25.4
        return CGSize(width: mm.width * factor, height: mm.height * factor)
    }
}

enum PageFitMode: String, Codable, CaseIterable, Identifiable {
    case fit = "适合页面"
    case fill = "填满页面"

    var id: String { rawValue }
}

struct PrintSettings: Codable, Equatable {
    var paper: PaperSize = .a4
    var fitMode: PageFitMode = .fit
    var marginMillimeters: CGFloat = 10

    static let `default` = PrintSettings()
}

// MARK: - 文档与页面

struct ScanPage: Codable, Identifiable, Equatable {
    var id: UUID
    /// 相对于文档目录的原始照片路径（永不覆盖）
    var originalFileName: String
    /// 相对于文档目录的增强结果路径（可删除重算）
    var enhancedFileName: String?
    /// 手动或自动检测得到的文档四角；nil 表示整幅画面
    var quad: Quadrilateral?
    /// 顺时针旋转角度：0 / 90 / 180 / 270
    var rotationDegrees: Int = 0
    var settings: EnhancementSettings = .default

    init(id: UUID = UUID(),
         originalFileName: String,
         enhancedFileName: String? = nil,
         quad: Quadrilateral? = nil,
         rotationDegrees: Int = 0,
         settings: EnhancementSettings = .default) {
        self.id = id
        self.originalFileName = originalFileName
        self.enhancedFileName = enhancedFileName
        self.quad = quad
        self.rotationDegrees = rotationDegrees
        self.settings = settings
    }
}

enum DocumentKind: String, Codable, CaseIterable, Identifiable {
    case scan = "文件扫描"
    case print = "打印增强"
    case pdf = "PDF 文档"

    var id: String { rawValue }
}

struct ScanDocument: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var kind: DocumentKind
    var createdAt: Date
    var updatedAt: Date
    var pages: [ScanPage]
    var printSettings: PrintSettings

    init(id: UUID = UUID(),
         title: String,
         kind: DocumentKind,
         createdAt: Date = Date(),
         pages: [ScanPage] = [],
         printSettings: PrintSettings = .default) {
        self.id = id
        self.title = title
        self.kind = kind
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.pages = pages
        self.printSettings = printSettings
    }
}

/// PDF 工具生成或导入的独立 PDF 文件记录
struct PDFFileItem: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    /// 相对于 Exports 或 Imports 目录的文件名
    var fileName: String
    var inExports: Bool
    var createdAt: Date
    var pageCount: Int
    var fileSize: Int64

    var fileURL: URL {
        let base = LocalLibrary.shared.directory(inExports: inExports)
        return base.appendingPathComponent(fileName)
    }
}

// MARK: - 错误

enum ProcessingError: LocalizedError {
    case noImages
    case imageDecodeFailed
    case perspectiveFailed(String)
    case pdfCreationFailed
    case pdfLoadFailed(String)
    case fileWriteFailed(String)
    case cameraUnavailable
    case photoAccessDenied
    case cancelled
    case unsupportedPageOperation

    var errorDescription: String? {
        switch self {
        case .noImages: return "没有可处理的图片，请先拍摄或选择照片。"
        case .imageDecodeFailed: return "无法解析图片数据，请尝试重新导入。"
        case .perspectiveFailed(let detail): return "透视矫正失败：\(detail)"
        case .pdfCreationFailed: return "生成 PDF 失败，请检查可用存储空间。"
        case .pdfLoadFailed(let detail): return "无法读取 PDF：\(detail)"
        case .fileWriteFailed(let detail): return "文件保存失败：\(detail)"
        case .cameraUnavailable: return "当前设备不支持文档相机。"
        case .photoAccessDenied: return "照片访问受限，请在系统设置中允许访问所选照片。"
        case .cancelled: return "操作已取消。"
        case .unsupportedPageOperation: return "该页面操作无法完成。"
        }
    }
}
