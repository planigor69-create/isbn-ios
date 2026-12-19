import Foundation

struct Book: Identifiable, Hashable {
    var id: String { isbn }
    let isbn: String
    var title: String = ""
    var author: String = ""
    var publisher: String = ""
    var pubdate: String = ""
    var price: String = ""
    var summary: String = ""
    var category: String = ""
    var raw: String = ""

    func formattedText(withSummary: Bool = false) -> String {
        var lines: [String] = []
        lines.append("书名：\(title.isEmpty ? "（无书名）" : title)")
        if !author.isEmpty { lines.append("作者：\(author)") }
        if !publisher.isEmpty { lines.append("出版社：\(publisher)") }
        if !pubdate.isEmpty { lines.append("出版年：\(pubdate)") }
        lines.append("ISBN：\(isbn)")
        if !category.isEmpty { lines.append("分类号：\(category)") }
        if withSummary && !summary.isEmpty {
            lines.append("简介：\(String(summary.prefix(900)))")
        }
        return lines.joined(separator: "\n")
    }
}

struct FindItem: Codable {
    var title: String = ""
    var author: String = ""
    var publisher: String = ""
    var pubdate: String = ""
    var type: String = ""
    var source: String = ""
    var docid: String = ""
    var isbn: String = ""
}

struct FetchResult {
    var isbn: String
    var status: String = "ERR" // HIT / MISS / ERR / SIGN
    var title: String = ""
    var author: String = ""
    var publisher: String = ""
    var pubdate: String = ""
    var category: String = ""
    var docNumber: String = ""
    var summary: String = ""
    var note: String = ""
    var seconds: Double = 0
    var fallback: String = "" // "" = main, "opac", "find"
    var raw: String = ""

    var sourceDisplayName: String {
        switch fallback {
        case "opac": return "国图OPAC"
        case "find": return "文津回退源"
        default: return "国图主源"
        }
    }

    func toBook() -> Book {
        Book(
            isbn: Isbn.clean(isbn) ?? isbn,
            title: title,
            author: author,
            publisher: publisher,
            pubdate: pubdate,
            price: "",
            summary: summary,
            category: category,
            raw: raw
        )
    }
}

enum SearchMode: Int, CaseIterable, Identifiable {
    case onlineIsbn = 0
    case localTitle = 1
    case localAuthor = 2
    case localYear = 3
    case localPublisher = 4
    case localIsbn = 5

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .onlineIsbn: return "书号(联网)"
        case .localTitle: return "书名"
        case .localAuthor: return "作者"
        case .localYear: return "出版年"
        case .localPublisher: return "出版社"
        case .localIsbn: return "本地书号"
        }
    }

    var shortLabel: String {
        switch self {
        case .onlineIsbn: return "书号"
        default: return label
        }
    }

    var dbColumn: String {
        switch self {
        case .localTitle: return "title"
        case .localAuthor: return "author"
        case .localYear: return "pubdate"
        case .localPublisher: return "publisher"
        case .onlineIsbn, .localIsbn: return "isbn"
        }
    }

    var placeholder: String {
        switch self {
        case .onlineIsbn: return "输入 10/13 位书号 · 联网查国图"
        case .localTitle: return "输入书名关键词 · 搜本地库"
        case .localAuthor: return "输入作者名 · 搜本地库"
        case .localYear: return "输入出版年（如 2019）"
        case .localPublisher: return "输入出版社名 · 搜本地库"
        case .localIsbn: return "输入书号 · 只搜本地库"
        }
    }
}

enum SourcePick: Int, CaseIterable, Identifiable {
    case auto = 0
    case mainOnly = 1
    case opacOnly = 2
    case findOnly = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动（主源→OPAC→文津）"
        case .mainOnly: return "只用主源"
        case .opacOnly: return "只用国图OPAC"
        case .findOnly: return "只用文津"
        }
    }
}
