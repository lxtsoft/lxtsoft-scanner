import Foundation

/// Office 转换预留接口。
///
/// 依据用户确认的基线变更，PDF↔DOCX / PDF↔XLSX 转换暂缓实现，
/// 本文件仅保留协议定义以便后续接入独立转换引擎；
/// 应用中不提供任何 Office 转换入口或占位按钮。
protocol OfficeConversion {
    /// 是否可在当前设备离线执行转换
    var supportsOfflineConversion: Bool { get }

    /// 将文档转换为可编辑的 Office 结构化文件
    func convert(_ sourceURL: URL, to targetFormat: OfficeTargetFormat) async throws -> URL
}

enum OfficeTargetFormat: String {
    case docx
    case xlsx
}
