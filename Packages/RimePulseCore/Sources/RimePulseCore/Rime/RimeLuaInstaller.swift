import Foundation

/// Rime 输入方案基础信息（扫描 `*.schema.yaml` 得到）
public struct RimeSchemaInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { schemaID }
    public let schemaID: String
    public let displayName: String
    public let isLuaLoggerInstalled: Bool

    public init(schemaID: String, displayName: String, isLuaLoggerInstalled: Bool) {
        self.schemaID = schemaID
        self.displayName = displayName
        self.isLuaLoggerInstalled = isLuaLoggerInstalled
    }
}

/// Rime 中文上屏监听脚本（通道 1）的一键安装与无损卸载器
public enum RimeLuaInstaller {
    private static let startMarker = "# >>> RimePulse Start >>>"
    private static let endMarker = "# <<< RimePulse End <<<"
    private static let processorLine = "\"engine/processors/@before 0\": lua_processor@*rimepulse_logger"

    /// 生成 `lua/rimepulse_logger.lua` 脚本内容
    public static func luaScriptContent(logFilePath: String) -> String {
        """
        -- RimePulse 自动生成的中文上屏记录脚本（可在偏好设置中一键卸载）
        local log_path = "\(logFilePath)"

        local function init(env)
            env.rimepulse_conn = env.engine.context.commit_notifier:connect(function(ctx)
                local text = ctx:get_commit_text()
                if not text or #text == 0 then return end
                local f = io.open(log_path, "a")
                if f then
                    f:write(string.format("%.3f\\t%s\\n", os.time(), text))
                    f:close()
                end
            end)
        end

        local function fini(env)
            if env.rimepulse_conn then
                env.rimepulse_conn:disconnect()
            end
        end

        local function func(key, env)
            return 2 -- kNoop：不拦截任何按键
        end

        return { init = init, func = func, fini = fini }
        """
    }

    /// 扫描 Rime 目录下的所有 `*.schema.yaml` 方案及其安装状态
    public static func scanSchemas(in rimeDirectory: URL) -> [RimeSchemaInfo] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: rimeDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let luaFileExists = fm.fileExists(
            atPath: rimeDirectory
                .appendingPathComponent("lua/rimepulse_logger.lua")
                .path
        )

        var schemas: [RimeSchemaInfo] = []
        for url in items {
            let fileName = url.lastPathComponent
            guard fileName.hasSuffix(".schema.yaml") else { continue }
            let schemaID = String(fileName.dropLast(".schema.yaml".count))
            guard !schemaID.isEmpty else { continue }

            let displayName = extractSchemaName(from: url) ?? schemaID
            let customURL = rimeDirectory.appendingPathComponent("\(schemaID).custom.yaml")
            let isPatched = luaFileExists && isCustomFilePatched(at: customURL)

            schemas.append(
                RimeSchemaInfo(
                    schemaID: schemaID,
                    displayName: displayName,
                    isLuaLoggerInstalled: isPatched
                )
            )
        }

        return schemas.sorted { lhs, rhs in
            // 优先把已安装或常见五笔方案排前面
            if lhs.isLuaLoggerInstalled != rhs.isLuaLoggerInstalled {
                return lhs.isLuaLoggerInstalled
            }
            return lhs.schemaID.localizedStandardCompare(rhs.schemaID) == .orderedAscending
        }
    }

    /// 一键安装 Lua 脚本并安全挂载到指定方案的 `<schemaID>.custom.yaml`（幂等、不破坏原有配置）
    public static func install(
        schemaID: String,
        in rimeDirectory: URL,
        logFilePath: String
    ) throws {
        let fm = FileManager.default
        let luaDir = rimeDirectory.appendingPathComponent("lua", isDirectory: true)
        try fm.createDirectory(at: luaDir, withIntermediateDirectories: true)

        let luaFileURL = luaDir.appendingPathComponent("rimepulse_logger.lua")
        let script = luaScriptContent(logFilePath: logFilePath)
        try script.write(to: luaFileURL, atomically: true, encoding: .utf8)

        let customURL = rimeDirectory.appendingPathComponent("\(schemaID).custom.yaml")
        let existing = (try? String(contentsOf: customURL, encoding: .utf8)) ?? ""
        let updated = applyPatchBlock(to: existing)
        try updated.write(to: customURL, atomically: true, encoding: .utf8)
    }

    /// 一键从指定方案无损卸载配置块；若所有方案均已卸载，则同步清理 `lua/rimepulse_logger.lua`
    public static func uninstall(
        schemaID: String,
        in rimeDirectory: URL
    ) throws {
        let fm = FileManager.default
        let customURL = rimeDirectory.appendingPathComponent("\(schemaID).custom.yaml")

        if let existing = try? String(contentsOf: customURL, encoding: .utf8) {
            let cleaned = removePatchBlock(from: existing)
            let meaningful = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if meaningful.isEmpty || meaningful == "patch:" {
                // 若文件本来是 RimePulse 新建且移除后已无用户内容，直接删除文件
                try? fm.removeItem(at: customURL)
            } else {
                try cleaned.write(to: customURL, atomically: true, encoding: .utf8)
            }
        }

        // 若再无任何方案引用本脚本，一并清理 lua 文件
        let remainingInstalled = scanSchemas(in: rimeDirectory).contains(where: \.isLuaLoggerInstalled)
        if !remainingInstalled {
            let luaFileURL = rimeDirectory.appendingPathComponent("lua/rimepulse_logger.lua")
            if fm.fileExists(atPath: luaFileURL.path) {
                try? fm.removeItem(at: luaFileURL)
            }
        }
    }

    // MARK: - YAML 标记块安全增删（纯函数，便于单测）

    static func applyPatchBlock(to rawText: String) -> String {
        // 先移除可能已存在的旧标记块，保证幂等
        let base = removePatchBlock(from: rawText)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let blockLines = [
            "  \(startMarker)",
            "  \(processorLine)",
            "  \(endMarker)"
        ]

        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (["patch:"] + blockLines).joined(separator: "\n") + "\n"
        }

        var lines = base.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let patchIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "patch:" }) {
            lines.insert(contentsOf: blockLines, at: patchIndex + 1)
            return lines.joined(separator: "\n")
        } else {
            // 原文件无 patch: 根键，安全追加在末尾
            var result = base
            if !result.hasSuffix("\n") { result += "\n" }
            result += "\npatch:\n" + blockLines.joined(separator: "\n") + "\n"
            return result
        }
    }

    static func removePatchBlock(from rawText: String) -> String {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        var output: [Substring] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == startMarker {
                skipping = true
                continue
            }
            if trimmed == endMarker {
                skipping = false
                continue
            }
            if !skipping {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func isCustomFilePatched(at url: URL) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains(startMarker) && text.contains("rimepulse_logger")
    }

    /// 从 `*.schema.yaml` 头部轻量读取 `name:` 字段作为展示名
    private static func extractSchemaName(from url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        var inSchemaBlock = false
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "schema:" {
                inSchemaBlock = true
                continue
            }
            if inSchemaBlock {
                if !line.hasPrefix(" ") && !line.hasPrefix("\t") && !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                    break
                }
                if trimmed.hasPrefix("name:") {
                    let value = trimmed.dropFirst("name:".count)
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if !value.isEmpty { return value }
                }
            }
        }
        return nil
    }
}
