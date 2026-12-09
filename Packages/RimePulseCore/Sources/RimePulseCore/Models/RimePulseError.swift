import Foundation

/// RimePulse 核心领域错误定义
public enum RimePulseError: LocalizedError, Equatable, Sendable {
    /// 码表文件缺少 YAML 头部结束标记 `...`
    case missingHeaderEnd(fileName: String?)
    /// 文件读取失败
    case fileReadFailed(path: String, reason: String)
    /// 文件写入失败
    case fileWriteFailed(path: String, reason: String)
    /// Rime 用户目录不存在或无法访问
    case rimeDirectoryNotFound(path: String)
    /// 鼠须管可执行文件不存在
    case squirrelNotFound(path: String)
    /// 鼠须管热部署执行失败
    case deployFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .missingHeaderEnd(let fileName):
            if let fileName {
                return "词库「\(fileName)」缺少 YAML 头部结束标记（...），无法解析。"
            }
            return "词库内容缺少 YAML 头部结束标记（...），无法解析。"
        case .fileReadFailed(let path, let reason):
            return "读取文件失败（\(path)）：\(reason)"
        case .fileWriteFailed(let path, let reason):
            return "保存文件失败（\(path)）：\(reason)"
        case .rimeDirectoryNotFound(let path):
            return "未找到 Rime 配置目录：\(path)"
        case .squirrelNotFound(let path):
            return "未找到鼠须管程序：\(path)"
        case .deployFailed(let exitCode, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "鼠须管热部署失败（退出码：\(exitCode)）。"
                : "鼠须管热部署失败（退出码：\(exitCode)）：\(detail)"
        }
    }
}
