import Foundation
import RimePulseCore

/// 通道 1：监听 Rime librime-lua 追加写入的上屏日志文件，增量提取中文 N-gram 候选词（零系统权限）
final class RimeStreamWatcher: @unchecked Sendable {
    /// 默认上屏日志文件路径：`~/Library/Application Support/RimePulse/commit_stream.log`
    static var defaultLogURL: URL {
        FrequencyStore.defaultDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("commit_stream.log")
    }

    /// 供用户复制到 Rime 配置中的极简 librime-lua 脚本
    static var luaInstallGuide: String {
        let logPath = defaultLogURL.path
        return """
        -- 将以下内容保存为 ~/Library/Rime/lua/rimepulse_logger.lua
        -- 并在你的方案 *.custom.yaml 中注册 processor 或在 rime.lua 引入：
        local log_path = "\(logPath)"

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

    private let logURL: URL
    private let onWordsCaptured: @Sendable ([(word: String, kind: CandidateWordKind)]) -> Void
    private let onCommitsObserved: (@Sendable ([(text: String, timestamp: Date)]) -> Void)?
    private let queue = DispatchQueue(label: "com.rimepulse.stream-watcher", qos: .utility)

    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var lastOffset: UInt64 = 0
    private var extractor = ChineseNGramExtractor()
    private var flushTimer: DispatchSourceTimer?

    /// 日志超过 1MB 时自动截断轮转，防止文件膨胀
    private let maxFileBytes: UInt64 = 1_048_576

    init(
        logURL: URL = defaultLogURL,
        onWordsCaptured: @escaping @Sendable ([(word: String, kind: CandidateWordKind)]) -> Void,
        onCommitsObserved: (@Sendable ([(text: String, timestamp: Date)]) -> Void)? = nil
    ) {
        self.logURL = logURL
        self.onWordsCaptured = onWordsCaptured
        self.onCommitsObserved = onCommitsObserved
    }

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.sync {
            cleanupOnQueue()
        }
    }

    // MARK: - 内部监听逻辑

    private func startOnQueue() {
        guard source == nil else { return }

        let parent = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        let fd = open(logURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        // 启动时从文件末尾开始增量消费，避免重复计算历史日志
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64 {
            lastOffset = size
        } else {
            lastOffset = 0
        }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.handleFileEvent()
        }
        src.setCancelHandler { [fd] in
            close(fd)
        }
        source = src
        src.resume()
    }

    private func cleanupOnQueue() {
        flushTimer?.cancel()
        flushTimer = nil
        source?.cancel()
        source = nil
        fileDescriptor = -1
    }

    private func handleFileEvent() {
        guard let src = source else { return }
        let flags = src.data

        // 若外部删除或重建了日志文件，自动重连监听
        if flags.contains(.delete) || flags.contains(.rename) {
            cleanupOnQueue()
            startOnQueue()
            return
        }

        readAppendedLines()
    }

    private func readAppendedLines() {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        if fileSize < lastOffset {
            // 文件被外部截断过，重置偏移量
            lastOffset = 0
        }
        guard fileSize > lastOffset else { return }

        do {
            try handle.seek(toOffset: lastOffset)
            let data = try handle.readToEnd() ?? Data()
            lastOffset = fileSize

            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
            consumeLogChunk(text)

            // 超过体积上限时自动轮转截断
            if fileSize >= maxFileBytes {
                try? Data().write(to: logURL, options: .atomic)
                lastOffset = 0
            }
        } catch {
            return
        }
    }

    private func consumeLogChunk(_ chunk: String) {
        var collected: [(word: String, kind: CandidateWordKind)] = []
        var observedCommits: [(text: String, timestamp: Date)] = []
        let lines = chunk.split(whereSeparator: \.isNewline)

        for line in lines {
            let parts = line.split(separator: "\t", maxSplits: 1)
            let timestamp: Date
            let commitText: String

            if parts.count == 2, let ts = Double(parts[0]) {
                timestamp = Date(timeIntervalSince1970: ts)
                commitText = String(parts[1])
            } else {
                timestamp = Date()
                commitText = String(line)
            }

            if !commitText.isEmpty {
                observedCommits.append((commitText, timestamp))
            }

            // 1. 提取中文 N-gram
            let chineseWords = extractor.ingest(text: commitText, at: timestamp)
            for w in chineseWords {
                collected.append((w, .chinese))
            }

            // 2. 同步提取用户通过 Rime 直接回车上屏的英文词
            let englishWords = EnglishWordBuffer.extractEnglishWords(from: commitText)
            for w in englishWords {
                collected.append((w, .english))
            }
        }

        if !observedCommits.isEmpty {
            onCommitsObserved?(observedCommits)
        }

        if !collected.isEmpty {
            onWordsCaptured(collected)
        }

        // 2 秒无新上屏时自动结算尾段缓冲
        scheduleTailFlush()
    }

    private func scheduleTailFlush() {
        flushTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let tail = self.extractor.flush()
            if !tail.isEmpty {
                self.onWordsCaptured(tail.map { ($0, .chinese) })
            }
            self.flushTimer?.cancel()
            self.flushTimer = nil
        }
        flushTimer = timer
        timer.resume()
    }
}
