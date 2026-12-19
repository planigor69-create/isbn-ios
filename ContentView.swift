import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

@MainActor
final class AppStore: ObservableObject {
    @Published var stats = DBStats()
    @Published var isLoadingStats = false
    @Published var recentSearches: [String] = []
    @Published var sourcePick: SourcePick {
        didSet { UserDefaults.standard.set(sourcePick.rawValue, forKey: "srcPick") }
    }
    @Published var findCookie: String {
        didSet { UserDefaults.standard.set(findCookie, forKey: "findCookie") }
    }
    @Published var appearanceMode: Int {
        didSet { UserDefaults.standard.set(appearanceMode, forKey: "appearanceMode") }
    }

    init() {
        let p = UserDefaults.standard.integer(forKey: "srcPick")
        sourcePick = SourcePick(rawValue: p) ?? .auto
        findCookie = UserDefaults.standard.string(forKey: "findCookie") ?? ""
        appearanceMode = UserDefaults.standard.integer(forKey: "appearanceMode")
        let saved = UserDefaults.standard.string(forKey: "recentSearches") ?? ""
        recentSearches = saved.split(separator: "|").map(String.init).filter { !$0.isEmpty }
        refreshStats()
    }

    var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    func pushRecent(_ kw: String) {
        let t = kw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        recentSearches.removeAll { $0 == t }
        recentSearches.insert(t, at: 0)
        if recentSearches.count > 10 { recentSearches = Array(recentSearches.prefix(10)) }
        UserDefaults.standard.set(recentSearches.joined(separator: "|"), forKey: "recentSearches")
    }

    func refreshStats() {
        guard !isLoadingStats else { return }
        isLoadingStats = true
        Task {
            let s = await BookDB.shared.fetchStats()
            self.stats = s
            self.isLoadingStats = false
        }
    }
}

struct ContentView: View {
    @StateObject private var store = AppStore()

    var body: some View {
        TabView {
            SearchView(store: store)
                .tabItem {
                    Label("查书", systemImage: "magnifyingglass")
                }

            LibrarySettingsView(store: store)
                .tabItem {
                    Label("书库与设置", systemImage: "books.vertical")
                }
        }
        .tint(Color(red: 0.03, green: 0.76, blue: 0.38))
        .preferredColorScheme(store.preferredColorScheme)
    }
}

// MARK: - Tab 1: 查书与本地检索
struct SearchView: View {
    @ObservedObject var store: AppStore

    @State private var mode: SearchMode = .onlineIsbn
    @State private var queryText = ""
    @State private var statusText = "书号＝联网查国图（不通自动走 OPAC/文津）；书名/作者/年份/出版社＝搜本地库。"
    @State private var isSearching = false
    @State private var onlineResult: FetchResult?
    @State private var localResults: [Book] = []
    @State private var savedThisBook = false
    @State private var showScanner = false
    @State private var photoItem: PhotosPickerItem?
    @State private var toastMsg = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // 搜索栏
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(SearchMode.allCases) { m in
                                Button(m.label) { mode = m }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(mode.shortLabel)
                                    .font(.subheadline)
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(8)
                        }

                        HStack {
                            TextField(mode.placeholder, text: $queryText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit { runSearch() }

                            if !queryText.isEmpty {
                                Button {
                                    queryText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)

                        Button("搜索") { runSearch() }
                            .buttonStyle(.borderedProminent)
                            .disabled(isSearching)
                    }

                    // 扫码与选图识别按钮
                    HStack(spacing: 10) {
                        Button {
                            showScanner = true
                        } label: {
                            Label("相机扫码", systemImage: "barcode.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("相册识码", systemImage: "photo")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        if onlineResult != nil || !localResults.isEmpty {
                            Button("清空") { clearResults() }
                                .buttonStyle(.bordered)
                        }
                    }

                    // 最近搜索历史
                    if !store.recentSearches.isEmpty && onlineResult == nil && localResults.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(store.recentSearches, id: \.self) { item in
                                    Button(item) {
                                        queryText = item
                                        runSearch()
                                    }
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color(.secondarySystemBackground))
                                    .cornerRadius(14)
                                }
                            }
                        }
                    }

                    // 状态行
                    HStack {
                        if isSearching {
                            ProgressView().scaleEffect(0.85)
                        }
                        Text(statusText)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }

                    // 联网单条结果卡片
                    if let r = onlineResult, r.status == "HIT" {
                        let book = r.toBook()
                        VStack(alignment: .leading, spacing: 10) {
                            Text(book.title.isEmpty ? "（源未返回书名）" : book.title)
                                .font(.title3.bold())
                                .onTapGesture {
                                    copyText(book.title, tip: "已复制书名")
                                }

                            VStack(alignment: .leading, spacing: 6) {
                                if !book.author.isEmpty { fieldRow("作者", book.author) }
                                if !book.publisher.isEmpty { fieldRow("出版社", book.publisher) }
                                if !book.pubdate.isEmpty { fieldRow("出版年", book.pubdate) }
                                fieldRow("ISBN", book.isbn)
                                if !book.category.isEmpty { fieldRow("分类号", book.category) }
                                Text("数据源：\(r.sourceDisplayName)　耗时 \(String(format: "%.2f", r.seconds)) 秒")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Divider()

                            Text(book.summary.isEmpty ? "（该源未返回内容简介）" : String(book.summary.prefix(900)))
                                .font(.subheadline)
                                .foregroundColor(.primary)

                            HStack(spacing: 10) {
                                Button {
                                    saveCurrentBook(book)
                                } label: {
                                    Text(savedThisBook ? "已保存入库" : "保存入库")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(savedThisBook)

                                Button {
                                    copyText(book.formattedText(withSummary: true), tip: "已复制整条书目")
                                } label: {
                                    Text("复制全部")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    // 本地检索结果列表
                    if !localResults.isEmpty {
                        HStack {
                            Text("点任意一条即可复制")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("复制全部(\(localResults.count))") {
                                let all = localResults.map { $0.formattedText() }.joined(separator: "\n\n")
                                copyText(all, tip: "已复制 \(localResults.count) 条结果")
                            }
                            .font(.caption)
                        }

                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(localResults) { b in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(b.title.isEmpty ? "（无书名）" : b.title)
                                        .font(.headline)
                                    Text([b.author, b.publisher, b.pubdate, b.isbn].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(10)
                                .onTapGesture {
                                    copyText(b.formattedText(withSummary: true), tip: "已复制：\(b.title.isEmpty ? b.isbn : b.title)")
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("书号查书")
            .overlay(alignment: .bottom) {
                if !toastMsg.isEmpty {
                    Text(toastMsg)
                        .font(.footnote.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 20)
                        .transition(.opacity)
                }
            }
            .sheet(isPresented: $showScanner) {
                CameraScannerSheet { code in
                    handleScannedCode(code)
                }
            }
            .onChange(of: photoItem) { newItem in
                guard let newItem else { return }
                Task {
                    statusText = "正在识别图片里的条码…"
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let code = await BarcodeImageDecoder.decode(imageData: data) {
                        handleScannedCode(code)
                    } else {
                        statusText = "未识别到条码，请换一张清晰照片重试"
                        showToast("未识别到条码")
                    }
                    photoItem = nil
                }
            }
        }
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("\(label)：")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
        }
        .onTapGesture {
            copyText(value, tip: "已复制\(label)")
        }
    }

    private func handleScannedCode(_ code: String) {
        guard let cleaned = Isbn.clean(code) else {
            statusText = "识别到「\(code)」，但不是有效书号"
            showToast("不是有效书号")
            return
        }
        mode = .onlineIsbn
        queryText = cleaned.count == 10 ? Isbn.isbn10To13(cleaned) : cleaned
        showToast("识别到 \(queryText)")
        runSearch()
    }

    private func runSearch() {
        let raw = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            statusText = "请输入要搜索的内容"
            return
        }
        onlineResult = nil
        localResults = []
        savedThisBook = false

        if mode == .onlineIsbn {
            guard let cleaned = Isbn.clean(raw) else {
                statusText = "书号格式不对：请输入 10 位或 13 位书号"
                return
            }
            let isbn13 = cleaned.count == 10 ? Isbn.isbn10To13(cleaned) : cleaned
            store.pushRecent(isbn13)
            isSearching = true
            statusText = "正在查询 \(isbn13)（\(store.sourcePick.label)）…"
            Task {
                let r = await BookSources.shared.query(isbn: isbn13, pick: store.sourcePick, findCookie: store.findCookie)
                isSearching = false
                onlineResult = r
                if r.status == "HIT" {
                    statusText = "命中 1 条（点书名或字段可单项复制）"
                } else {
                    statusText = "\(r.status == "MISS" ? "查无此书" : "查询失败")：\(r.note)"
                }
            }
        } else {
            store.pushRecent(raw)
            isSearching = true
            statusText = "正在本地库检索「\(raw)」…"
            Task {
                let rows = await BookDB.shared.searchLocal(column: mode.dbColumn, keyword: raw, limit: 200)
                isSearching = false
                localResults = rows
                statusText = rows.isEmpty ? "本地库没有匹配「\(raw)」的书目" : "本地库匹配 \(rows.count) 条"
            }
        }
    }

    private func saveCurrentBook(_ book: Book) {
        savedThisBook = true
        Task {
            let ok = await BookDB.shared.saveBook(book)
            if ok {
                statusText = "已入库：\(book.isbn)（books + records + seen）"
                showToast("已保存入库")
                store.refreshStats()
            } else {
                savedThisBook = false
                showToast("入库失败")
            }
        }
    }

    private func clearResults() {
        queryText = ""
        onlineResult = nil
        localResults = []
        savedThisBook = false
        statusText = "书号＝联网查国图；书名/作者/年份/出版社＝搜本地库。"
    }

    private func copyText(_ text: String, tip: String) {
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        showToast(tip)
    }

    private func showToast(_ msg: String) {
        withAnimation { toastMsg = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMsg == msg {
                withAnimation { toastMsg = "" }
            }
        }
    }
}

// MARK: - Tab 2: 书库与设置
struct LibrarySettingsView: View {
    @ObservedObject var store: AppStore

    @State private var showImporter = false
    @State private var importModeReplace = true
    @State private var pendingImportURL: URL?
    @State private var showImportModeAlert = false
    @State private var busyMsg = ""
    @State private var alertTitle = ""
    @State private var alertBody = ""
    @State private var showAlert = false
    @State private var exportURL: URL?
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            Form {
                Section("本地书库统计（isbn.db）") {
                    LabeledContent("号段库 books", value: "\(store.stats.books)")
                    LabeledContent("统一库命中 records(HIT)", value: "\(store.stats.recordsHit)")
                    LabeledContent("去重库 seen", value: "\(store.stats.seen)")
                    LabeledContent("数据库大小", value: ByteCountFormatter.string(fromByteCount: store.stats.fileSizeBytes, countStyle: .file))
                    Button {
                        store.refreshStats()
                    } label: {
                        HStack {
                            Text("刷新统计")
                            if store.isLoadingStats {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                }

                Section {
                    Button {
                        showImporter = true
                    } label: {
                        Label("导入电脑/安卓数据库（.db）…", systemImage: "square.and.arrow.down")
                    }

                    Button {
                        Task {
                            busyMsg = "正在整理数据库…"
                            exportURL = await BookDB.shared.prepareExportURL()
                            busyMsg = ""
                            showShareSheet = true
                        }
                    } label: {
                        Label("导出本机 isbn.db…", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("数据库互通")
                } footer: {
                    Text("也可以在系统「文件」App →「我的 iPhone」→「书号查书」里，直接把电脑/安卓的 isbn.db 拖进来覆盖，然后点上方「刷新统计」。")
                }

                Section("联网数据源") {
                    Picker("检索源", selection: $store.sourcePick) {
                        ForEach(SourcePick.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("文津 Cookie（选填）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("粘贴 find.nlc.cn 登录 Cookie", text: $store.findCookie)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("外观") {
                    Picker("显示模式", selection: $store.appearanceMode) {
                        Text("跟随系统").tag(0)
                        Text("浅色").tag(1)
                        Text("深色").tag(2)
                    }
                    .pickerStyle(.segmented)
                }

                if !busyMsg.isEmpty {
                    Section {
                        HStack {
                            ProgressView()
                            Text(busyMsg).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("书库与设置")
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        pendingImportURL = url
                        showImportModeAlert = true
                    }
                case .failure(let err):
                    alertTitle = "选择文件失败"
                    alertBody = err.localizedDescription
                    showAlert = true
                }
            }
            .confirmationDialog("选择导入方式", isPresented: $showImportModeAlert, titleVisibility: .visible) {
                Button("直接替换本机库（大文件最快，推荐）", role: .destructive) {
                    runImport(replace: true)
                }
                Button("合并进本机库（保留本机已有书目）") {
                    runImport(replace: false)
                }
                Button("取消", role: .cancel) { pendingImportURL = nil }
            } message: {
                Text("如果源库是几百 MB 以上的完整库，建议选「直接替换」。")
            }
            .alert(alertTitle, isPresented: $showAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertBody)
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = exportURL {
                    ActivityShareSheet(items: [url])
                }
            }
        }
    }

    private func runImport(replace: Bool) {
        guard let url = pendingImportURL else { return }
        pendingImportURL = nil
        busyMsg = replace ? "正在替换数据库…" : "正在合并数据库，请稍候…"
        Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let msg = replace
                ? await BookDB.shared.replaceDatabase(from: url)
                : await BookDB.shared.mergeDatabase(from: url)
            busyMsg = ""
            alertTitle = "导入结果"
            alertBody = msg
            showAlert = true
            store.refreshStats()
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
