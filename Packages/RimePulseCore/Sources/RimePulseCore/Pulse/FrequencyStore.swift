import Foundation
import SQLite3

/// 线程安全托管 SQLite 连接句柄，避免 Swift 6 Actor nonisolated deinit 访问限制
private final class SQLiteHandle: @unchecked Sendable {
    let raw: OpaquePointer
    init(_ raw: OpaquePointer) {
        self.raw = raw
    }
    deinit {
        sqlite3_close(raw)
    }
}

/// 基于系统原生 SQLite3 的轻量级本地词频存储（零第三方依赖，并发安全 Actor）
public actor FrequencyStore {
    private let handle: SQLiteHandle
    private var db: OpaquePointer? { handle.raw }
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 默认数据库路径：`~/Library/Application Support/RimePulse/frequency.sqlite`
    public static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return appSupport
            .appendingPathComponent("RimePulse", isDirectory: true)
            .appendingPathComponent("frequency.sqlite")
    }

    /// 打开或创建本地 SQLite 数据库（传入 `":memory:"` 可用于内存单元测试）
    public init(path: String) throws {
        if path != ":memory:" {
            let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(
            path,
            &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            if let handle { sqlite3_close(handle) }
            throw RimePulseError.fileWriteFailed(path: path, reason: msg)
        }

        self.handle = SQLiteHandle(handle)
        try Self.bootstrapSchema(db: handle, path: path)
    }

    // MARK: - 写入与状态变更

    /// 记录一次词条出现（若已标记为 ignored/added 则不重新激活）
    public func record(word: String, kind: CandidateWordKind, at date: Date = Date()) throws {
        guard let db else { return }
        let ts = date.timeIntervalSince1970

        let sql = """
        INSERT INTO candidates (word, kind, count, first_seen, last_seen, status)
        VALUES (?, ?, 1, ?, ?, 'active')
        ON CONFLICT(word) DO UPDATE SET
            count = CASE WHEN status = 'active' THEN count + 1 ELSE count END,
            last_seen = CASE WHEN status = 'active' THEN excluded.last_seen ELSE last_seen END;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, word, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, kind.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_double(stmt, 3, ts)
        sqlite3_bind_double(stmt, 4, ts)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw makeSQLiteError(db)
        }

        try incrementDailyStat(kind: kind, at: date)
    }

    /// 批量记录多个词条（在同一事务中提交，减少磁盘刷盘次数）
    public func recordBatch(_ items: [(word: String, kind: CandidateWordKind)], at date: Date = Date()) throws {
        guard !items.isEmpty, let db else { return }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            for item in items {
                try record(word: item.word, kind: item.kind, at: date)
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
        _ = db
    }

    /// 更新词条处理状态（如标记已加入词库、忽略、或恢复为待处理）
    public func markStatus(word: String, status: CandidateWordStatus) throws {
        guard let db else { return }
        let sql = "UPDATE candidates SET status = ? WHERE word = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, status.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, word, -1, Self.sqliteTransient)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw makeSQLiteError(db)
        }
    }

    /// 清理陈旧的低频噪音词（例如超过 14 天仍仅出现 1 次的随机拼错词）
    @discardableResult
    public func pruneStaleLowFrequency(
        olderThanDays days: Int = 14,
        maxCount: Int = 1,
        now: Date = Date()
    ) throws -> Int {
        guard let db else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970
        let sql = "DELETE FROM candidates WHERE status = 'active' AND count <= ? AND last_seen < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(maxCount))
        sqlite3_bind_double(stmt, 2, cutoff)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw makeSQLiteError(db)
        }
        return Int(sqlite3_changes(db))
    }

    // MARK: - 查询

    /// 查询达到阈值的待处理候选新词，按频次降序、最近出现时间降序排列
    public func fetchActiveCandidates(
        minCount: Int = 3,
        kind: CandidateWordKind? = nil,
        limit: Int = 200
    ) throws -> [CandidateWord] {
        guard let db else { return [] }

        let sql: String
        if kind != nil {
            sql = """
            SELECT word, kind, count, first_seen, last_seen, status
            FROM candidates
            WHERE status = 'active' AND count >= ? AND kind = ?
            ORDER BY count DESC, last_seen DESC
            LIMIT ?;
            """
        } else {
            sql = """
            SELECT word, kind, count, first_seen, last_seen, status
            FROM candidates
            WHERE status = 'active' AND count >= ?
            ORDER BY count DESC, last_seen DESC
            LIMIT ?;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(max(1, minCount)))
        if let kind {
            sqlite3_bind_text(stmt, 2, kind.rawValue, -1, Self.sqliteTransient)
            sqlite3_bind_int(stmt, 3, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }

        var results: [CandidateWord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let word = String(cString: sqlite3_column_text(stmt, 0))
            let kindRaw = String(cString: sqlite3_column_text(stmt, 1))
            let count = Int(sqlite3_column_int(stmt, 2))
            let firstSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            let lastSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            let statusRaw = String(cString: sqlite3_column_text(stmt, 5))

            results.append(
                CandidateWord(
                    word: word,
                    kind: CandidateWordKind(rawValue: kindRaw) ?? .english,
                    count: count,
                    firstSeen: firstSeen,
                    lastSeen: lastSeen,
                    status: CandidateWordStatus(rawValue: statusRaw) ?? .active
                )
            )
        }
        return results
    }

    /// 获取已忽略词条列表（便于用户在设置中恢复）
    public func fetchIgnoredWords(limit: Int = 200) throws -> [CandidateWord] {
        guard let db else { return [] }
        let sql = """
        SELECT word, kind, count, first_seen, last_seen, status
        FROM candidates
        WHERE status = 'ignored'
        ORDER BY last_seen DESC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(limit))
        var results: [CandidateWord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let word = String(cString: sqlite3_column_text(stmt, 0))
            let kindRaw = String(cString: sqlite3_column_text(stmt, 1))
            let count = Int(sqlite3_column_int(stmt, 2))
            let firstSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            let lastSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            results.append(
                CandidateWord(
                    word: word,
                    kind: CandidateWordKind(rawValue: kindRaw) ?? .english,
                    count: count,
                    firstSeen: firstSeen,
                    lastSeen: lastSeen,
                    status: .ignored
                )
            )
        }
        return results
    }

    /// 获取近 N 天每日捕获统计（自动补齐无数据日期，便于 Swift Charts 绘制连续折线/柱图）
    public func fetchDailyStats(days: Int = 7, now: Date = Date()) throws -> [DailyCaptureStat] {
        guard let db, days > 0 else { return [] }

        let calendar = Calendar(identifier: .gregorian)
        let todayStart = calendar.startOfDay(for: now)
        let dates: [(dayKey: String, date: Date)] = (0..<days).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            return (Self.dayFormatter.string(from: d), d)
        }
        guard let firstKey = dates.first?.dayKey else { return [] }

        let sql = """
        SELECT day, chinese_count, english_count
        FROM daily_stats
        WHERE day >= ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, firstKey, -1, Self.sqliteTransient)

        var map: [String: (Int, Int)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let day = String(cString: sqlite3_column_text(stmt, 0))
            let cn = Int(sqlite3_column_int(stmt, 1))
            let en = Int(sqlite3_column_int(stmt, 2))
            map[day] = (cn, en)
        }

        return dates.map { item in
            let counts = map[item.dayKey] ?? (0, 0)
            return DailyCaptureStat(
                dateString: item.dayKey,
                date: item.date,
                chineseCount: counts.0,
                englishCount: counts.1
            )
        }
    }

    // MARK: - 首页看板统计（输入速度、输入数量、全量高频词）

    /// 记录一次真实输入活动（同一事务更新每日总量/速度与全量高频词）
    public func recordInputActivity(
        words: [String],
        charCount: Int,
        wordCount: Int,
        activeSeconds: Double,
        peakCPM: Double,
        at date: Date = Date()
    ) throws {
        guard let db, charCount > 0 || wordCount > 0 || !words.isEmpty else { return }
        let dayKey = Self.dayFormatter.string(from: date)
        let hour = Calendar.current.component(.hour, from: date)
        let ts = date.timeIntervalSince1970

        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let metricSQL = """
            INSERT INTO input_daily_metrics (day, char_count, word_count, active_seconds, peak_cpm)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(day) DO UPDATE SET
                char_count = char_count + excluded.char_count,
                word_count = word_count + excluded.word_count,
                active_seconds = active_seconds + excluded.active_seconds,
                peak_cpm = MAX(peak_cpm, excluded.peak_cpm);
            """
            var metricStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, metricSQL, -1, &metricStmt, nil) == SQLITE_OK else {
                throw makeSQLiteError(db)
            }
            defer { sqlite3_finalize(metricStmt) }

            sqlite3_bind_text(metricStmt, 1, dayKey, -1, Self.sqliteTransient)
            sqlite3_bind_int(metricStmt, 2, Int32(max(0, charCount)))
            sqlite3_bind_int(metricStmt, 3, Int32(max(0, wordCount)))
            sqlite3_bind_double(metricStmt, 4, max(0, activeSeconds))
            sqlite3_bind_double(metricStmt, 5, max(0, peakCPM))
            guard sqlite3_step(metricStmt) == SQLITE_DONE else {
                throw makeSQLiteError(db)
            }

            let hourlySQL = """
            INSERT INTO input_hourly_metrics (day, hour, char_count, word_count, active_seconds, peak_cpm)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(day, hour) DO UPDATE SET
                char_count = char_count + excluded.char_count,
                word_count = word_count + excluded.word_count,
                active_seconds = active_seconds + excluded.active_seconds,
                peak_cpm = MAX(peak_cpm, excluded.peak_cpm);
            """
            var hourlyStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, hourlySQL, -1, &hourlyStmt, nil) == SQLITE_OK else {
                throw makeSQLiteError(db)
            }
            defer { sqlite3_finalize(hourlyStmt) }

            sqlite3_bind_text(hourlyStmt, 1, dayKey, -1, Self.sqliteTransient)
            sqlite3_bind_int(hourlyStmt, 2, Int32(hour))
            sqlite3_bind_int(hourlyStmt, 3, Int32(max(0, charCount)))
            sqlite3_bind_int(hourlyStmt, 4, Int32(max(0, wordCount)))
            sqlite3_bind_double(hourlyStmt, 5, max(0, activeSeconds))
            sqlite3_bind_double(hourlyStmt, 6, max(0, peakCPM))
            guard sqlite3_step(hourlyStmt) == SQLITE_DONE else {
                throw makeSQLiteError(db)
            }

            if !words.isEmpty {
                let wordSQL = """
                INSERT INTO input_usage_words (word, day, count, last_used)
                VALUES (?, ?, 1, ?)
                ON CONFLICT(word, day) DO UPDATE SET
                    count = count + 1,
                    last_used = MAX(last_used, excluded.last_used);
                """
                var wordStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, wordSQL, -1, &wordStmt, nil) == SQLITE_OK else {
                    throw makeSQLiteError(db)
                }
                defer { sqlite3_finalize(wordStmt) }

                for rawWord in words {
                    let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    sqlite3_reset(wordStmt)
                    sqlite3_clear_bindings(wordStmt)
                    sqlite3_bind_text(wordStmt, 1, trimmed, -1, Self.sqliteTransient)
                    sqlite3_bind_text(wordStmt, 2, dayKey, -1, Self.sqliteTransient)
                    sqlite3_bind_double(wordStmt, 3, ts)
                    guard sqlite3_step(wordStmt) == SQLITE_DONE else {
                        throw makeSQLiteError(db)
                    }
                }
            }

            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    /// 获取近 N 天每日输入量与速度趋势（自动补齐空日期）
    public func fetchDailyInputMetrics(days: Int = 7, now: Date = Date()) throws -> [DailyInputMetric] {
        guard let db, days > 0 else { return [] }

        let calendar = Calendar(identifier: .gregorian)
        let todayStart = calendar.startOfDay(for: now)
        let dates: [(dayKey: String, date: Date)] = (0..<days).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            return (Self.dayFormatter.string(from: d), d)
        }
        guard let firstKey = dates.first?.dayKey else { return [] }

        let sql = """
        SELECT day, char_count, word_count, active_seconds, peak_cpm
        FROM input_daily_metrics
        WHERE day >= ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, firstKey, -1, Self.sqliteTransient)

        var map: [String: (Int, Int, Double, Double)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let day = String(cString: sqlite3_column_text(stmt, 0))
            let chars = Int(sqlite3_column_int(stmt, 1))
            let words = Int(sqlite3_column_int(stmt, 2))
            let active = sqlite3_column_double(stmt, 3)
            let peak = sqlite3_column_double(stmt, 4)
            map[day] = (chars, words, active, peak)
        }

        return dates.map { item in
            let row = map[item.dayKey] ?? (0, 0, 0, 0)
            return DailyInputMetric(
                dateString: item.dayKey,
                date: item.date,
                charCount: row.0,
                wordCount: row.1,
                activeSeconds: row.2,
                peakCPM: row.3
            )
        }
    }

    /// 获取当日 0..23 时分时段输入统计（自动补齐 24 小时）
    public func fetchTodayHourlyMetrics(now: Date = Date()) throws -> [HourlyInputMetric] {
        guard let db else { return [] }
        let dayKey = Self.dayFormatter.string(from: now)

        let sql = """
        SELECT hour, char_count, word_count, active_seconds, peak_cpm
        FROM input_hourly_metrics
        WHERE day = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, dayKey, -1, Self.sqliteTransient)

        var map: [Int: (Int, Int, Double, Double)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let hour = Int(sqlite3_column_int(stmt, 0))
            let chars = Int(sqlite3_column_int(stmt, 1))
            let words = Int(sqlite3_column_int(stmt, 2))
            let active = sqlite3_column_double(stmt, 3)
            let peak = sqlite3_column_double(stmt, 4)
            map[hour] = (chars, words, active, peak)
        }

        return (0..<24).map { hour in
            let row = map[hour] ?? (0, 0, 0, 0)
            return HourlyInputMetric(
                hour: hour,
                charCount: row.0,
                wordCount: row.1,
                activeSeconds: row.2,
                peakCPM: row.3
            )
        }
    }

    /// 获取指定时间范围的汇总指标（days 为 nil 表示全部历史，days == 1 表示今日）
    public func fetchDashboardSummary(days: Int?, now: Date = Date()) throws -> DashboardSummary {
        guard let db else { return DashboardSummary() }
        let startKey = startDayKey(days: days, now: now)

        let sql: String
        if startKey != nil {
            sql = """
            SELECT COALESCE(SUM(char_count), 0),
                   COALESCE(SUM(word_count), 0),
                   COALESCE(SUM(active_seconds), 0),
                   COALESCE(MAX(peak_cpm), 0)
            FROM input_daily_metrics
            WHERE day >= ?;
            """
        } else {
            sql = """
            SELECT COALESCE(SUM(char_count), 0),
                   COALESCE(SUM(word_count), 0),
                   COALESCE(SUM(active_seconds), 0),
                   COALESCE(MAX(peak_cpm), 0)
            FROM input_daily_metrics;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }
        if let startKey {
            sqlite3_bind_text(stmt, 1, startKey, -1, Self.sqliteTransient)
        }

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return DashboardSummary()
        }
        return DashboardSummary(
            totalChars: Int(sqlite3_column_int64(stmt, 0)),
            totalWords: Int(sqlite3_column_int64(stmt, 1)),
            totalActiveSeconds: sqlite3_column_double(stmt, 2),
            peakCPM: sqlite3_column_double(stmt, 3)
        )
    }

    /// 获取指定时间范围内的全量高频词 Top 榜（不区分中英文）
    public func fetchTopFrequentWords(
        days: Int?,
        limit: Int = 50,
        now: Date = Date()
    ) throws -> [FrequentWordStat] {
        guard let db else { return [] }
        let startKey = startDayKey(days: days, now: now)

        let sql: String
        if startKey != nil {
            sql = """
            SELECT word, SUM(count) AS total_count, MAX(last_used) AS latest_used
            FROM input_usage_words
            WHERE day >= ?
            GROUP BY word
            ORDER BY total_count DESC, latest_used DESC
            LIMIT ?;
            """
        } else {
            sql = """
            SELECT word, SUM(count) AS total_count, MAX(last_used) AS latest_used
            FROM input_usage_words
            GROUP BY word
            ORDER BY total_count DESC, latest_used DESC
            LIMIT ?;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        if let startKey {
            sqlite3_bind_text(stmt, 1, startKey, -1, Self.sqliteTransient)
            sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))
        } else {
            sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))
        }

        var results: [FrequentWordStat] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let word = String(cString: sqlite3_column_text(stmt, 0))
            let count = Int(sqlite3_column_int64(stmt, 1))
            let lastUsed = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            results.append(FrequentWordStat(word: word, count: count, lastUsed: lastUsed))
        }
        return results
    }

    /// 一次性查询今日、近 7 天、近 30 天、近 365 天四个时间跨度的累计输入字数
    public func fetchInputHorizonOverview(now: Date = Date()) throws -> InputHorizonOverview {
        guard let db,
              let dayKey = startDayKey(days: 1, now: now),
              let weekKey = startDayKey(days: 7, now: now),
              let monthKey = startDayKey(days: 30, now: now),
              let yearKey = startDayKey(days: 365, now: now) else {
            return InputHorizonOverview()
        }

        let sql = """
        SELECT COALESCE(SUM(CASE WHEN day >= ? THEN char_count ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN day >= ? THEN char_count ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN day >= ? THEN char_count ELSE 0 END), 0),
               COALESCE(SUM(char_count), 0)
        FROM input_daily_metrics
        WHERE day >= ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, dayKey, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, weekKey, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 3, monthKey, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 4, yearKey, -1, Self.sqliteTransient)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return InputHorizonOverview()
        }
        return InputHorizonOverview(
            dayChars: Int(sqlite3_column_int64(stmt, 0)),
            weekChars: Int(sqlite3_column_int64(stmt, 1)),
            monthChars: Int(sqlite3_column_int64(stmt, 2)),
            yearChars: Int(sqlite3_column_int64(stmt, 3))
        )
    }

    /// 查询候选新词池各状态数量汇总（用于计算新词处理率）
    public func fetchCandidateStatusSummary(minCount: Int = 3) throws -> CandidateStatusSummary {
        guard let db else { return CandidateStatusSummary() }

        let sql = """
        SELECT COALESCE(SUM(CASE WHEN status = 'active' AND count >= ? THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN status = 'added' THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN status = 'ignored' THEN 1 ELSE 0 END), 0)
        FROM candidates;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, minCount)))

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return CandidateStatusSummary()
        }
        return CandidateStatusSummary(
            activeCount: Int(sqlite3_column_int64(stmt, 0)),
            addedCount: Int(sqlite3_column_int64(stmt, 1)),
            ignoredCount: Int(sqlite3_column_int64(stmt, 2))
        )
    }

    private func startDayKey(days: Int?, now: Date) -> String? {
        guard let days, days > 0 else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let todayStart = calendar.startOfDay(for: now)
        guard let startDate = calendar.date(byAdding: .day, value: -(days - 1), to: todayStart) else {
            return nil
        }
        return Self.dayFormatter.string(from: startDate)
    }

    /// 清空首页输入统计数据（不影响「新词发现」候选词与已忽略列表）
    public func clearDashboardStats() throws {
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try exec("DELETE FROM input_daily_metrics;")
            try exec("DELETE FROM input_hourly_metrics;")
            try exec("DELETE FROM input_usage_words;")
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    // MARK: - 内部 SQLite 辅助

    private static func bootstrapSchema(db: OpaquePointer, path: String) throws {
        let schemaSQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS candidates (
            word TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            count INTEGER NOT NULL DEFAULT 1,
            first_seen REAL NOT NULL,
            last_seen REAL NOT NULL,
            status TEXT NOT NULL DEFAULT 'active'
        );
        CREATE INDEX IF NOT EXISTS idx_candidates_active
            ON candidates(status, count DESC, last_seen DESC);
        CREATE TABLE IF NOT EXISTS daily_stats (
            day TEXT PRIMARY KEY,
            chinese_count INTEGER NOT NULL DEFAULT 0,
            english_count INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS input_daily_metrics (
            day TEXT PRIMARY KEY,
            char_count INTEGER NOT NULL DEFAULT 0,
            word_count INTEGER NOT NULL DEFAULT 0,
            active_seconds REAL NOT NULL DEFAULT 0,
            peak_cpm REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS input_hourly_metrics (
            day TEXT NOT NULL,
            hour INTEGER NOT NULL,
            char_count INTEGER NOT NULL DEFAULT 0,
            word_count INTEGER NOT NULL DEFAULT 0,
            active_seconds REAL NOT NULL DEFAULT 0,
            peak_cpm REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (day, hour)
        );
        CREATE TABLE IF NOT EXISTS input_usage_words (
            word TEXT NOT NULL,
            day TEXT NOT NULL,
            count INTEGER NOT NULL DEFAULT 1,
            last_used REAL NOT NULL,
            PRIMARY KEY (word, day)
        );
        CREATE INDEX IF NOT EXISTS idx_input_usage_day
            ON input_usage_words(day, count DESC);
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, schemaSQL, nil, nil, &errMsg) != SQLITE_OK {
            let reason = errMsg.map { String(cString: $0) } ?? "初始化表结构失败"
            sqlite3_free(errMsg)
            throw RimePulseError.fileWriteFailed(path: path, reason: reason)
        }
    }

    private func incrementDailyStat(kind: CandidateWordKind, at date: Date) throws {
        guard let db else { return }
        let dayKey = Self.dayFormatter.string(from: date)
        let cnDelta: Int32 = kind == .chinese ? 1 : 0
        let enDelta: Int32 = kind == .english ? 1 : 0

        let sql = """
        INSERT INTO daily_stats (day, chinese_count, english_count)
        VALUES (?, ?, ?)
        ON CONFLICT(day) DO UPDATE SET
            chinese_count = chinese_count + excluded.chinese_count,
            english_count = english_count + excluded.english_count;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw makeSQLiteError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, dayKey, -1, Self.sqliteTransient)
        sqlite3_bind_int(stmt, 2, cnDelta)
        sqlite3_bind_int(stmt, 3, enDelta)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw makeSQLiteError(db)
        }
    }

    private func exec(_ sql: String) throws {
        guard let db else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let reason = errMsg.map { String(cString: $0) } ?? "SQL 执行失败"
            sqlite3_free(errMsg)
            throw RimePulseError.fileWriteFailed(path: "frequency.sqlite", reason: reason)
        }
    }

    private func makeSQLiteError(_ db: OpaquePointer) -> RimePulseError {
        let reason = String(cString: sqlite3_errmsg(db))
        return RimePulseError.fileWriteFailed(path: "frequency.sqlite", reason: reason)
    }
}
