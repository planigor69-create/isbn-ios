# 书号查书 iOS v1.1（源码工程，需在 macOS 上编译或用 GitHub 云端编译）

## 先说清楚一件事

iOS App 的 `.ipa` **必须在 macOS + Xcode 环境里编译**，Windows 上编不出来（苹果的编译器不接受 Windows）。
所以这个包里给的是**完整可编译工程 + 云端自动编译脚本**：
  你用 Windows 也能出包 —— 把工程推到 GitHub，云端免费 macOS 机器 3～5 分钟给你编出 ipa。

## 目录

```
IsbnLookup_iOS_v1.1/
    project.yml                  XcodeGen 工程描述（iOS 16.0+，bundle id com.dumate.isbnlookup）
    Info.plist                   相机/相册权限、文件共享（用于把 isbn.db 拖进 App）
    Sources/
        IsbnLookupApp.swift      入口
        ContentView.swift        两个 Tab：查书、书库与设置
        Models.swift             数据模型（Book / FetchResult / SourcePick / SearchMode）
        Isbn.swift               书号校验、10/13 位互转、连字符分段（与安卓/电脑端同一套规则）
        Sign.swift               m.nlc.cn 请求体与签名（MD5 大写 + 毫秒时间戳）
        Sources.swift            三源查询：主源 → 国图OPAC → 文津
        BookDB.swift             直接读写与安卓/电脑端同结构的 isbn.db（books/records/seen/miss…）
        ScannerView.swift        相机扫码（AVFoundation）+ 相册识码（Vision）
    .github/workflows/build-ipa.yml   GitHub Actions 云端编译脚本
```

## 三步出包（Windows 上就能做完）

1. **推代码**：GitHub 新建仓库（公开私有都行），把本文件夹里的全部内容推到 `main` 分支。
   **`.github` 文件夹要一起推**（Windows 资源管理器默认隐藏点开头的文件夹，用 `git add -A` 就不会漏）。
2. **等云端编译**：仓库顶部 `Actions` → `Build iOS IPA` → 等它跑完（约 3～5 分钟），
   在页面底部 `Artifacts` 下载 `IsbnLookup-iOS-v1.1.zip`，解压得到 `IsbnLookup-iOS-v1.1.ipa`。
3. **装到 iPhone**：用 Sideloadly（配合官网版 iTunes）把 ipa 拖进去，填普通 Apple ID 签名；
   手机上先开 `设置 → 隐私与安全性 → 开发者模式`，装完在 `设置 → 通用 → VPN与设备管理` 信任证书。
   免费账号 **7 天要续签一次**；不想插线可用 SideStore。

## 功能

- 查书：输入 10/13 位书号 → 主源（m.nlc.cn）→ 国图 OPAC → 文津，三源可选（自动/只用主源/只用OPAC/只用文津）；
  文津需要登录 Cookie 时可填。
- 扫码：相机实时扫书背条码（含手电筒、震动反馈）；相册照片用系统 Vision 离线识别。
- 本地库：直接读写安卓/电脑端同结构的 `isbn.db`，支持按书名/作者/出版年/出版社/书号搜；
  导入支持「直接替换」或「合并」，也可以在系统「文件」App → 我的 iPhone → 书号查书 里直接拖库文件进去。
- 复制：点书名只复制书名，点字段只复制该项值，「复制全部」复制整条书目；结果可保存入库。
- 外观：跟随系统 / 浅色 / 深色三档。

## v1.1 改了什么

1. 主源业务码兼容字符串（服务端把 `code` 返回成 `"200"` 时不再被误判成失败）。
2. 导入「直接替换」时，源库若带 `-wal/-shm` 一并拷贝，避免丢掉最后一批写入。
3. 版本号 1.1（build 2），云端产物名同步改成 `IsbnLookup-iOS-v1.1`。

## 已知限制（写清楚，别到用的时候才发现）

- 没有真机验证：这份工程在本机（Windows）**无法编译**，Swift 代码只做了人工复核（签名算法、书号分段规则、
  SQLite 表结构与安卓/电脑端逐列对过），首次云端编译若有报错，把 Actions 日志发我，我直接改。
- iOS 版没有「号段采集/清单批量采集」——那是安卓和电脑端干的事；iOS 定位是随身查书 + 本地库检索。
- 签名、安装、续签走的是你自己的 Apple ID，我这边不涉及任何账号凭据。
