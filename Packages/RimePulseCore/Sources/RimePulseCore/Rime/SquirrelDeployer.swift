import Foundation

/// 鼠须管热部署执行结果
public struct DeployResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let duration: TimeInterval

    public init(exitCode: Int32, stdout: String, stderr: String, duration: TimeInterval) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.duration = duration
    }
}

/// 鼠须管（Squirrel）热部署执行器
public enum SquirrelDeployer {
    /// macOS 鼠须管默认可执行文件路径
    public static let defaultExecutableURL = URL(
        fileURLWithPath: "/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
    )

    /// 异步执行 `Squirrel --reload`（支持在测试中注入自定义可执行文件与参数）
    public static func deploy(
        executableURL: URL = defaultExecutableURL,
        arguments: [String] = ["--reload"]
    ) async throws -> DeployResult {
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw RimePulseError.squirrelNotFound(path: executableURL.path)
        }

        let start = Date()
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { proc in
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                let duration = Date().timeIntervalSince(start)

                if proc.terminationStatus == 0 {
                    continuation.resume(returning: DeployResult(
                        exitCode: proc.terminationStatus,
                        stdout: stdout,
                        stderr: stderr,
                        duration: duration
                    ))
                } else {
                    continuation.resume(throwing: RimePulseError.deployFailed(
                        exitCode: proc.terminationStatus,
                        stderr: stderr
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: RimePulseError.deployFailed(
                    exitCode: -1,
                    stderr: error.localizedDescription
                ))
            }
        }
    }
}
