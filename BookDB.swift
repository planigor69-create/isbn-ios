import Foundation
import SQLite3

struct DBStats {
    var books: Int64 = 0
    var recordsHit: Int64 = 0
    var recordsTotal: Int64 = 0
    var seen: Int64 = 0
    var fileSizeBytes: Int64 = 0
}

/// 本地 SQLite 数据库（与安卓端 isbn.db / 电脑端表结构完全兼容）
final class BookDB {
    static let shared = BookDB()

    private let queue = DispatchQueue(label: "com.dumate.isbnlookup.db")
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    var dbURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("isbn.db")
    }

    private init() {
        queue.sync {
            openLocked()
        }
    }

    private func openLocked() {
        if db != nil { return }
        let path = dbURL.path
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            execLocked("PRAGMA journal_mode=WAL;")
            execLocked("PRAGMA busy_timeout=5000;")
            ensureSchemaLocked()
        }
    }

    private func closeLocked() {
        if let ptr = db {
            execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
            sqlite3_close(ptr)
            db = nil
        }
    }

    private func ensureSchemaLocked() {
        let stmts = [
            """
            CREATE TABLE IF NOT EXISTS books(
                isbn TEXT PRIMARY KEY, title TEXT, author TEXT, publisher TEXT,
                pubdate TEXT, price TEXT, summary TEXT, category TEXT, raw TEXT)
            """,
            """
            CREATE TABLE IF NOT EXISTS records(
                isbn TEXT PRIMARY KEY, raw_isbn TEXT, status TEXT, title TEXT, author TEXT,
                publisher TEXT, pubdate TEXT, category TEXT, docNumber TEXT, pub_map TEXT,
                note TEXT, seconds REAL, summary TEXT, source TEXT, sources TEXT, collected_at TEXT)
            """,
            "CREATE INDEX IF NOT EXISTS idx_rec_status ON records(status)",
            "CREATE TABLE IF NOT EXISTS seen(isbn TEXT PRIMARY KEY)",
            "CREATE TABLE IF NOT EXISTS miss(isbn TEXT PRIMARY KEY)",
            "CREATE TABLE IF NOT EXISTS progress(k TEXT PRIMARY KEY, v TEXT)",
            "CREATE TABLE IF NOT EXISTS failed(isbn TEXT PRIMARY KEY, err TEXT)",
            """
            CREATE TABLE IF NOT EXISTS hot_blocks(
                block_start INTEGER PRIMARY KEY, size INTEGER, pub_code TEXT,
                hits INTEGER, next_idx INTEGER, status TEXT, name TEXT)
            """,
            """
            CREATE TABLE IF NOT EXISTS book_items(
                isbn TEXT, title TEXT, author TEXT, publisher TEXT, pubdate TEXT,
                type TEXT, source TEXT, docid TEXT, raw TEXT, PRIMARY KEY(isbn, title))
            """
        ]
        for s in stmts { execLocked(s) }
    }

    @discardableResult
    private func execLocked(_ sql: String) -> Bool {
        guard let ptr = db else { return false }
        return sqlite3_exec(ptr, sql, nil, nil, nil) == SQLITE_OK
    }

    private func colString(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    // MARK: - 本地检索（records HIT 优先 + books 补缺）
    func searchLocal(column: String, keyword: String, limit: Int = 200) async -> [Book] {
        let allowed = Set(["isbn", "title", "author", "pubdate", "publisher"])
        let col = allowed.contains(column) ? column : "title"
        let cleanKw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: "_", with: "")
        guard !cleanKw.isEmpty else { return [] }
        let like = "%\(cleanKw)%"

        return await withCheckedContinuation { cont in
            queue.async {
                self.openLocked()
                guard let ptr = self.db else {
                    cont.resume(returning: [])
                    return
                }
                var out: [Book] = []
                var seenKeys = Set<String>()

                // 1. records (HIT)
                let sql1 = "SELECT isbn,title,author,publisher,pubdate,category,summary FROM records WHERE status='HIT' AND isbn IS NOT NULL AND TRIM(isbn)<>'' AND \(col) LIKE ? LIMIT ?"
                var stmt1: OpaquePointer?
                if sqlite3_prepare_v2(ptr, sql1, -1, &stmt1, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt1, 1, like, -1, self.transient)
                    sqlite3_bind_int(stmt1, 2, Int32(limit))
                    while sqlite3_step(stmt1) == SQLITE_ROW && out.count < limit {
                        let isbn = self.colString(stmt1, 0)
                        if isbn.isEmpty || seenKeys.contains(isbn) { continue }
                        seenKeys.insert(isbn)
                        out.append(Book(
                            isbn: isbn,
                            title: self.colString(stmt1, 1),
                            author: self.colString(stmt1, 2),
                            publisher: self.colString(stmt1, 3),
                            pubdate: self.colString(stmt1, 4),
                            summary: self.colString(stmt1, 6),
                            category: self.colString(stmt1, 5)
                        ))
                    }
                }
                sqlite3_finalize(stmt1)

                // 2. books 补缺
                if out.count < limit {
                    let sql2 = "SELECT isbn,title,author,publisher,pubdate,price,category,summary FROM books WHERE isbn IS NOT NULL AND TRIM(isbn)<>'' AND \(col) LIKE ? LIMIT ?"
                    var stmt2: OpaquePointer?
                    if sqlite3_prepare_v2(ptr, sql2, -1, &stmt2, nil) == SQLITE_OK {
                        sqlite3_bind_text(stmt2, 1, like, -1, self.transient)
                        sqlite3_bind_int(stmt2, 2, Int32(limit))
                        while sqlite3_step(stmt2) == SQLITE_ROW && out.count < limit {
                            let isbn = self.colString(stmt2, 0)
                            if isbn.isEmpty || seenKeys.contains(isbn) { continue }
                            seenKeys.insert(isbn)
                            out.append(Book(
                                isbn: isbn,
                                title: self.colString(stmt2, 1),
                                author: self.colString(stmt2, 2),
                                publisher: self.colString(stmt2, 3),
                                pubdate: self.colString(stmt2, 4),
                                price: self.colString(stmt2, 5),
                                summary: self.colString(stmt2, 7),
                                category: self.colString(stmt2, 6)
                            ))
                        }
                    }
                    sqlite3_finalize(stmt2)
                }

                cont.resume(returning: out)
            }
        }
    }

    // MARK: - 保存入库（books + records + seen）
    func saveBook(_ book: Book) async -> Bool {
        let canon = Isbn.canon(book.isbn)
        guard !canon.isEmpty else { return false }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let nowStr = df.string(from: Date())

        return await withCheckedContinuation { cont in
            queue.async {
                self.openLocked()
                guard let ptr = self.db else {
                    cont.resume(returning: false)
                    return
                }
                self.execLocked("BEGIN IMMEDIATE;")
                var ok = true

                // 1. books
                let s1 = "INSERT OR REPLACE INTO books(isbn,title,author,publisher,pubdate,price,summary,category,raw) VALUES(?,?,?,?,?,?,?,?,?)"
                var st1: OpaquePointer?
                if sqlite3_prepare_v2(ptr, s1, -1, &st1, nil) == SQLITE_OK {
                    sqlite3_bind_text(st1, 1, canon, -1, self.transient)
                    sqlite3_bind_text(st1, 2, book.title, -1, self.transient)
                    sqlite3_bind_text(st1, 3, book.author, -1, self.transient)
                    sqlite3_bind_text(st1, 4, book.publisher, -1, self.transient)
                    sqlite3_bind_text(st1, 5, book.pubdate, -1, self.transient)
                    sqlite3_bind_text(st1, 6, book.price, -1, self.transient)
                    sqlite3_bind_text(st1, 7, book.summary, -1, self.transient)
                    sqlite3_bind_text(st1, 8, book.category, -1, self.transient)
                    sqlite3_bind_text(st1, 9, book.raw, -1, self.transient)
                    if sqlite3_step(st1) != SQLITE_DONE { ok = false }
                } else {
                    ok = false
                }
                sqlite3_finalize(st1)

                // 2. records (HIT)
                let s2 = "INSERT OR REPLACE INTO records(isbn,raw_isbn,status,title,author,publisher,pubdate,category,docNumber,pub_map,note,seconds,summary,source,sources,collected_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
                var st2: OpaquePointer?
                if sqlite3_prepare_v2(ptr, s2, -1, &st2, nil) == SQLITE_OK {
                    sqlite3_bind_text(st2, 1, canon, -1, self.transient)
                    sqlite3_bind_text(st2, 2, book.isbn, -1, self.transient)
                    sqlite3_bind_text(st2, 3, "HIT", -1, self.transient)
                    sqlite3_bind_text(st2, 4, book.title, -1, self.transient)
                    sqlite3_bind_text(st2, 5, book.author, -1, self.transient)
                    sqlite3_bind_text(st2, 6, book.publisher, -1, self.transient)
                    sqlite3_bind_text(st2, 7, book.pubdate, -1, self.transient)
                    sqlite3_bind_text(st2, 8, book.category, -1, self.transient)
                    sqlite3_bind_text(st2, 9, "", -1, self.transient)
                    sqlite3_bind_text(st2, 10, "", -1, self.transient)
                    sqlite3_bind_text(st2, 11, "iOS手动入库", -1, self.transient)
                    sqlite3_bind_double(st2, 12, 0.0)
                    sqlite3_bind_text(st2, 13, book.summary, -1, self.transient)
                    sqlite3_bind_text(st2, 14, "iOS", -1, self.transient)
                    sqlite3_bind_text(st2, 15, "iOS", -1, self.transient)
                    sqlite3_bind_text(st2, 16, nowStr, -1, self.transient)
                    if sqlite3_step(st2) != SQLITE_DONE { ok = false }
                } else {
                    ok = false
                }
                sqlite3_finalize(st2)

                // 3. seen & miss
                var st3: OpaquePointer?
                if sqlite3_prepare_v2(ptr, "INSERT OR IGNORE INTO seen(isbn) VALUES(?)", -1, &st3, nil) == SQLITE_OK {
                    sqlite3_bind_text(st3, 1, canon, -1, self.transient)
                    sqlite3_step(st3)
                }
                sqlite3_finalize(st3)

                var st4: OpaquePointer?
                if sqlite3_prepare_v2(ptr, "DELETE FROM miss WHERE isbn=?", -1, &st4, nil) == SQLITE_OK {
                    sqlite3_bind_text(st4, 1, canon, -1, self.transient)
                    sqlite3_step(st4)
                }
                sqlite3_finalize(st4)

                self.execLocked(ok ? "COMMIT;" : "ROLLBACK;")
                cont.resume(returning: ok)
            }
        }
    }

    // MARK: - 统计
    func fetchStats() async -> DBStats {
        await withCheckedContinuation { cont in
            queue.async {
                self.openLocked()
                var st = DBStats()
                st.books = self.countLocked("SELECT COUNT(*) FROM books")
                st.recordsTotal = self.countLocked("SELECT COUNT(*) FROM records")
                st.recordsHit = self.countLocked("SELECT COUNT(*) FROM records WHERE UPPER(TRIM(status))='HIT' AND isbn IS NOT NULL AND TRIM(isbn)<>''")
                st.seen = self.countLocked("SELECT COUNT(*) FROM seen")
                if let attrs = try? FileManager.default.attributesOfItem(atPath: self.dbURL.path),
                   let sz = attrs[.size] as? NSNumber {
                    st.fileSizeBytes = sz.int64Value
                }
                cont.resume(returning: st)
            }
        }
    }

    private func countLocked(_ sql: String) -> Int64 {
        guard let ptr = db else { return 0 }
        var stmt: OpaquePointer?
        var val: Int64 = 0
        if sqlite3_prepare_v2(ptr, sql, -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                val = sqlite3_column_int64(stmt, 0)
            }
        }
        sqlite3_finalize(stmt)
        return val
    }

    // MARK: - 导入 / 导出
    func replaceDatabase(from sourceURL: URL) async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                self.closeLocked()
                let fm = FileManager.default
                let dst = self.dbURL
                let wal = URL(fileURLWithPath: dst.path + "-wal")
                let shm = URL(fileURLWithPath: dst.path + "-shm")
                do {
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    if fm.fileExists(atPath: wal.path) { try fm.removeItem(at: wal) }
                    if fm.fileExists(atPath: shm.path) { try fm.removeItem(at: shm) }
                    try fm.copyItem(at: sourceURL, to: dst)
                    // v1.1：安卓/电脑端导出的库可能还带着 -wal，不一起拷会丢掉最后那批写入
                    for suffix in ["-wal", "-shm"] {
                        let s = URL(fileURLWithPath: sourceURL.path + suffix)
                        if fm.fileExists(atPath: s.path) {
                            try? fm.copyItem(at: s, to: URL(fileURLWithPath: dst.path + suffix))
                        }
                    }
                    self.openLocked()
                    cont.resume(returning: "替换成功：已加载新数据库。")
                } catch {
                    self.openLocked()
                    cont.resume(returning: "替换失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func mergeDatabase(from sourceURL: URL) async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                self.openLocked()
                guard let ptr = self.db else {
                    cont.resume(returning: "本地库未打开")
                    return
                }
                // 先拷到临时目录再 ATTACH，避免沙盒权限问题
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("merge_src.db")
                try? FileManager.default.removeItem(at: tmp)
                do {
                    try FileManager.default.copyItem(at: sourceURL, to: tmp)
                } catch {
                    cont.resume(returning: "拷贝源库失败：\(error.localizedDescription)")
                    return
                }
                defer { try? FileManager.default.removeItem(at: tmp) }

                let attachSQL = "ATTACH DATABASE '\(tmp.path.replacingOccurrences(of: "'", with: "''"))' AS src;"
                guard self.execLocked(attachSQL) else {
                    cont.resume(returning: "无法挂载源库（不是有效的 SQLite 数据库？）")
                    return
                }
                defer { _ = self.execLocked("DETACH DATABASE src;") }

                var tables = Set<String>()
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(ptr, "SELECT name FROM src.sqlite_master WHERE type='table'", -1, &stmt, nil) == SQLITE_OK {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        tables.insert(self.colString(stmt, 0))
                    }
                }
                sqlite3_finalize(stmt)

                var logs: [String] = ["源库包含表：\(tables.sorted().joined(separator: "、"))"]
                if tables.contains("books") {
                    let ok = self.execLocked("INSERT OR REPLACE INTO main.books(isbn,title,author,publisher,pubdate,price,summary,category,raw) SELECT isbn,title,author,publisher,pubdate,price,summary,category,raw FROM src.books;")
                    logs.append("books：\(ok ? "已合并" : "跳过")")
                }
                if tables.contains("records") {
                    let ok1 = self.execLocked("INSERT OR REPLACE INTO main.records SELECT * FROM src.records WHERE UPPER(TRIM(status))='HIT';")
                    let ok2 = self.execLocked("INSERT OR IGNORE INTO main.records SELECT * FROM src.records WHERE status IS NULL OR UPPER(TRIM(status))!='HIT';")
                    logs.append("records：\((ok1 && ok2) ? "已合并" : "部分跳过（列结构不一致时建议用“直接替换”）")")
                }
                if tables.contains("seen") {
                    let ok = self.execLocked("INSERT OR IGNORE INTO main.seen(isbn) SELECT isbn FROM src.seen;")
                    logs.append("seen：\(ok ? "已合并" : "跳过")")
                }
                if tables.contains("miss") {
                    let ok = self.execLocked("INSERT OR IGNORE INTO main.miss(isbn) SELECT isbn FROM src.miss;")
                    logs.append("miss：\(ok ? "已合并" : "跳过")")
                }
                self.execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
                cont.resume(returning: logs.joined(separator: "\n"))
            }
        }
    }

    func prepareExportURL() async -> URL {
        await withCheckedContinuation { cont in
            queue.async {
                self.openLocked()
                self.execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
                cont.resume(returning: self.dbURL)
            }
        }
    }
}
