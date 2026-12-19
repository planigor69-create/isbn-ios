import Foundation

/// 三源联网查书：主源 m.nlc.cn -> 国图 OPAC -> 文津搜索 find.nlc.cn
final class BookSources {
    static let shared = BookSources()

    private let apiURL = "https://m.nlc.cn/nlc-api/api/nlc/alephSearch/params"
    private let opacURL = "http://opac.nlc.cn/F?func=find-b&find_code=ISB&local_base=NLC01&request="
    private let findURL = "http://find.nlc.cn/search/doSearch"
    private let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private let navTitles: Set<String> = [
        "首页", "上一页", "下一页", "末页", "尾页", "登录", "注册", "更多", "返回", "搜索",
        "全部", "中文", "外文", "图书", "高级检索", "我的图书馆"
    ]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 9
        cfg.timeoutIntervalForResource = 12
        cfg.httpShouldSetCookies = true
        return URLSession(configuration: cfg)
    }()

    func query(isbn: String, pick: SourcePick, findCookie: String) async -> FetchResult {
        let t0 = Date()
        switch pick {
        case .mainOnly:
            return await queryMain(isbn: isbn, t0: t0)
        case .opacOnly:
            return await queryOpac(isbn: isbn, t0: t0, mainErr: "")
        case .findOnly:
            return await queryFind(isbn: isbn, cookie: findCookie, t0: t0, prevErr: "")
        case .auto:
            let m = await queryMain(isbn: isbn, t0: t0)
            if m.status == "HIT" || m.status == "MISS" {
                return m
            }
            let op = await queryOpac(isbn: isbn, t0: t0, mainErr: m.note)
            if op.status == "HIT" || op.status == "MISS" {
                return op
            }
            return await queryFind(isbn: isbn, cookie: findCookie, t0: t0, prevErr: m.note)
        }
    }

    // MARK: - 主源 m.nlc.cn
    private func queryMain(isbn: String, t0: Date) async -> FetchResult {
        var res = FetchResult(isbn: isbn)
        guard let url = URL(string: apiURL) else {
            res.note = "接口地址无效"
            return res
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.nlc.cn/", forHTTPHeaderField: "Referer")
        req.setValue("https://m.nlc.cn", forHTTPHeaderField: "Origin")
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in Sign.headers(isbn: isbn) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = Data(Sign.postBody(isbn: isbn).utf8)

        do {
            let (data, response) = try await session.data(for: req)
            res.seconds = Date().timeIntervalSince(t0)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""

            if code == 403 || code == 429 {
                res.status = "ERR"
                res.note = "主源拒绝：HTTP \(code)"
                return res
            }
            if isMaintenance(text) {
                res.status = "ERR"
                res.note = "主源 503 维护页"
                return res
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                res.status = "ERR"
                res.note = "主源空响应(HTTP \(code))"
                return res
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                res.status = "ERR"
                res.note = "主源返回非 JSON(HTTP \(code))"
                return res
            }
            // v1.1：服务端偶尔把 code 当字符串返回（"200"），两种都要认，否则会被误判成 code=-1
            let bizCode: Int = {
                if let n = obj["code"] as? NSNumber { return n.intValue }
                if let s = obj["code"] as? String, let n = Int(s) { return n }
                return -1
            }()
            if bizCode == 1008 {
                res.status = "MISS"
                res.note = "国图主源查无"
                return res
            }
            if bizCode == 1003 {
                res.status = "SIGN"
                res.note = (obj["msg"] as? String) ?? "签名校验失败"
                return res
            }
            if bizCode != 200 {
                res.status = "ERR"
                res.note = "主源 code=\(bizCode)"
                return res
            }
            let dataObj = obj["data"] as? [String: Any]
            let content = dataObj?["content"] as? [[String: Any]] ?? []
            if content.isEmpty {
                res.status = "MISS"
                res.note = "国图主源查无"
                return res
            }
            let want = Isbn.forms(isbn)
            var matched: [String: Any]?
            for item in content {
                if let arr = item["isbn"] as? [String] {
                    if arr.contains(where: { !want.isDisjoint(with: Isbn.forms($0)) }) {
                        matched = item
                        break
                    }
                } else if let single = item["isbn"] as? String {
                    if !want.isDisjoint(with: Isbn.forms(single)) {
                        matched = item
                        break
                    }
                }
            }
            guard let rec = matched else {
                res.status = "MISS"
                res.note = "返回书号与所查书号不一致"
                return res
            }
            res.status = "HIT"
            res.title = (rec["title"] as? String) ?? ""
            res.author = (rec["author"] as? String) ?? ""
            res.publisher = (rec["publishHouse"] as? String) ?? ""
            res.pubdate = (rec["publishYear"] as? String) ?? ""
            res.category = (rec["code"] as? String) ?? ""
            res.docNumber = (rec["docNumber"] as? String) ?? ""
            res.summary = (rec["summary"] as? String) ?? ""
            res.note = "主源命中（共\(content.count)条）"
            if let rawData = try? JSONSerialization.data(withJSONObject: rec),
               let rawStr = String(data: rawData, encoding: .utf8) {
                res.raw = String(rawStr.prefix(4000))
            }
            return res
        } catch {
            res.seconds = Date().timeIntervalSince(t0)
            res.status = "ERR"
            res.note = "主源超时/连接失败"
            return res
        }
    }

    // MARK: - 国图 OPAC
    private func queryOpac(isbn: String, t0: Date, mainErr: String) async -> FetchResult {
        var res = FetchResult(isbn: isbn, fallback: "opac")
        let q = isbn.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: opacURL + q) else {
            res.note = "OPAC 地址无效"
            return res
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 7
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("http://opac.nlc.cn/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: req)
            res.seconds = Date().timeIntervalSince(t0)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                res.status = "ERR"
                res.note = "OPAC:HTTP \(code)"
                return res
            }
            let html = decodeHTML(data)
            if html.isEmpty {
                res.status = "ERR"
                res.note = "OPAC 空响应"
                return res
            }
            if html.contains("数据库里没有这条请求记录") {
                res.status = "MISS"
                res.note = mainErr.isEmpty ? "国图OPAC 查无" : "主源不通；国图OPAC 查无"
                return res
            }
            let blocks = regexAll(pattern: "FMT:\\s*(.*?)(?:-->|SET-FORMAT|FIND-BASE)", in: html, dotMatchesAll: true)
            for blk in blocks {
                let isbnRaw = opacField(blk, name: "ISBN")
                let digits = isbnRaw.filter { $0.isASCII && $0.isNumber }
                guard digits.count >= 13, String(digits.prefix(13)) == String(q.prefix(13)) else { continue }
                let title = cleanOpacTitle(opacField(blk, name: "TITLE"))
                guard title.count >= 2 else { continue }
                let author = cleanOpacAuthor(opacField(blk, name: "AUTHOR"))
                let imprint = opacField(blk, name: "IMPRINT")
                var year = regexFirst(pattern: "&nbsp;:&nbsp;[^<]{0,80}?,&nbsp;?(\\d{4})", in: html) ?? ""
                if year.isEmpty {
                    year = regexFirst(pattern: "((?:19|20)\\d{2})", in: imprint) ?? ""
                }
                let docNum = opacField(blk, name: "DOC-NUMBER")
                res.status = "HIT"
                res.title = title
                res.author = author
                res.publisher = imprint
                res.pubdate = year
                res.docNumber = docNum
                res.note = mainErr.isEmpty ? "国图OPAC 命中" : "国图OPAC 命中（主源不通）"
                res.raw = "OPAC doc=\(docNum)"
                return res
            }
            res.status = "MISS"
            res.note = "国图OPAC 查无"
            return res
        } catch {
            res.seconds = Date().timeIntervalSince(t0)
            res.status = "ERR"
            res.note = "OPAC 连接失败"
            return res
        }
    }

    // MARK: - 文津搜索 find.nlc.cn
    private func queryFind(isbn: String, cookie: String, t0: Date, prevErr: String) async -> FetchResult {
        var res = FetchResult(isbn: isbn, fallback: "find")
        let hq = Isbn.hyphen(isbn)
        guard !hq.isEmpty else {
            res.note = "ISBN 无法分段"
            return res
        }
        let plain = isbn.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let queries: [[(String, String)]] = [
            [
                ("query", hq), ("secQuery", ""), ("actualQuery", hq), ("searchType", "2"),
                ("docType", "全部"), ("isGroup", "isGroup"), ("targetFieldLog", "全部字段"), ("orderBy", "RELATIVE")
            ],
            [
                ("query", plain), ("secQuery", ""),
                ("actualQuery", "\(plain) mediatype:(0 OR 1 OR 2)  identifer:(\(plain)) "),
                ("searchType", "2"), ("docType", "图书"), ("mediaTypes", "0,1,2"),
                ("targetField", "identifer"), ("isGroup", "isGroup"),
                ("targetFieldLog", "ISBN"), ("orderBy", "RELATIVE"), ("fromHome", "true")
            ]
        ]

        for params in queries {
            var comps = URLComponents(string: findURL)
            comps?.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
            guard let url = comps?.url else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue("http://find.nlc.cn/", forHTTPHeaderField: "Referer")
            if !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                req.setValue(cookie.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Cookie")
            }
            do {
                let (data, _) = try await session.data(for: req)
                let html = decodeHTML(data)
                guard html.contains("class=\"article_item\"") else { continue }
                let items = parseFindHTML(html)
                if let r0 = items.first {
                    res.seconds = Date().timeIntervalSince(t0)
                    res.status = "HIT"
                    res.title = r0.title
                    res.author = r0.author
                    res.publisher = r0.publisher
                    res.pubdate = r0.pubdate
                    res.docNumber = r0.docid
                    res.note = "文津回退源命中（共\(items.count)条）"
                    if let rawData = try? JSONEncoder().encode(items),
                       let rawStr = String(data: rawData, encoding: .utf8) {
                        res.raw = String(rawStr.prefix(4000))
                    }
                    return res
                }
            } catch {
                res.seconds = Date().timeIntervalSince(t0)
                res.status = "ERR"
                res.note = prevErr.isEmpty ? "文津连接失败" : "\(prevErr)；文津连接失败"
                return res
            }
        }

        res.seconds = Date().timeIntervalSince(t0)
        res.status = "MISS"
        if cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            res.note = "文津返回 0 条（可在设置中填写文津 Cookie）"
        } else {
            res.note = "文津回退源查无"
        }
        return res
    }

    // MARK: - 解析辅助
    private func parseFindHTML(_ html: String) -> [FindItem] {
        let marker = "<div class=\"article_item\""
        var ranges: [Range<String.Index>] = []
        var searchStart = html.startIndex
        while let r = html.range(of: marker, range: searchStart..<html.endIndex) {
            ranges.append(r)
            searchStart = r.upperBound
        }
        var out: [FindItem] = []
        for i in 0..<ranges.count {
            let start = ranges[i].lowerBound
            let end = (i + 1 < ranges.count) ? ranges[i + 1].lowerBound : html.endIndex
            let seg = String(html[start..<end])
            guard let title = extractFindTitle(seg) else { continue }
            out.append(FindItem(
                title: title,
                author: regexFirst(pattern: "著者：\\s*<span\\s+class=\"book_val\">\\s*([^<]{1,60})\\s*</span>", in: seg) ?? "",
                publisher: regexFirst(pattern: "出版社\\s*<span\\s+class=\"book_val\">\\s*([^<]{1,60})\\s*</span>", in: seg) ?? "",
                pubdate: regexFirst(pattern: "出版年份：<span\\s+class=\"book_val\">\\s*([^<]{1,12})\\s*</span>", in: seg) ?? "",
                type: regexFirst(pattern: "文献类型：\\s*<span\\s+class=\"book_val\">\\s*([^<]{1,20})\\s*</span>", in: seg) ?? "",
                source: regexFirst(pattern: "来源数据库：\\s*<span\\s+class=\"book_val\">\\s*([^<]{1,30})\\s*</span>", in: seg) ?? "",
                docid: regexFirst(pattern: "makeDetailUrl\\(this,\\s*'/search/showDocDetails\\?',\\s*'(\\d+)'", in: seg) ?? "",
                isbn: regexFirst(pattern: "'(\\d{3}-\\d{1,6}-\\d{1,6}-[\\dX]{1,7}-[\\dX])'\\)", in: seg) ?? ""
            ))
        }
        return out
    }

    private func extractFindTitle(_ seg: String) -> String? {
        guard let blk = regexFirst(pattern: "class=\"book_name\">(.*?)</a>", in: seg, dotMatchesAll: true) else {
            return nil
        }
        let fromAttr = regexFirst(pattern: "\\btitle=\"([^\"]{1,160})\"", in: blk) ?? ""
        let stripped = regexReplace(pattern: "<[^>]+>", in: blk, with: " ")
        let fromText = regexReplace(pattern: "\\s+", in: stripped, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        for cand in [fromAttr, fromText] {
            let v = cand.trimmingCharacters(in: CharacterSet(charactersIn: ".… 。\n\r\t"))
            if v.count < 2 || v.count > 120 || navTitles.contains(v) { continue }
            return v
        }
        return nil
    }

    private func opacField(_ blk: String, name: String) -> String {
        regexFirst(pattern: "(?m)^\\s*\(name):\\s*(.+?)\\s*$", in: blk) ?? ""
    }

    private func cleanOpacTitle(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var t = raw
        if let re = try? NSRegularExpression(pattern: "\\s+(?:专著|编著|主编|编著者|著者|编|著)\\s") {
            let ns = t as NSString
            if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) {
                t = ns.substring(to: m.range.location)
            }
        }
        t = regexReplace(pattern: "\\s+[A-Za-z][A-Za-z0-9'\\-: ]*$", in: t, with: "")
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " :：,，-—\n\r\t"))
    }

    private func cleanOpacAuthor(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var a = regexReplace(pattern: "\\s+[A-Za-z][A-Za-z0-9'\\-: ]*$", in: raw, with: "")
        a = regexReplace(pattern: "\\s+(?:著|编|译|等)\\s*$", in: a, with: "")
        return a.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isMaintenance(_ text: String) -> Bool {
        let head = String(text.prefix(4000))
        return head.contains("Service Unavailable") || head.contains("503 Service") ||
            head.contains("系统繁忙") || head.contains("维护中")
    }

    private func decodeHTML(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gbk = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: gbk)) ?? ""
    }

    private func regexFirst(pattern: String, in text: String, dotMatchesAll: Bool = false) -> String? {
        let opts: NSRegularExpression.Options = dotMatchesAll ? [.dotMatchesLineSeparators] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func regexAll(pattern: String, in text: String, dotMatchesAll: Bool = false) -> [String] {
        let opts: NSRegularExpression.Options = dotMatchesAll ? [.dotMatchesLineSeparators] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
    }

    private func regexReplace(pattern: String, in text: String, with replacement: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: replacement)
    }
}
