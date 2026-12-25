import SwiftUI
import UIKit

@main
struct SourceDownloaderApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

// MARK: - Models

struct SourceItem: Identifiable, Codable, Hashable {
    var id: String { url }
    var name: String
    var url: String
}

struct RepoApp: Identifiable, Hashable {
    var id: String { bundleID + "|" + name + "|" + downloadURL }
    var name: String
    var bundleID: String
    var version: String
    var size: Int64
    var downloadURL: String
    var iconURL: String
    var desc: String
    var developer: String

    var sizeText: String {
        guard size > 0 else { return "大小未知" }
        let mb = Double(size) / 1048576.0
        return mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.1f MB", mb)
    }
}

func parseSource(_ data: Data) throws -> (name: String, apps: [RepoApp]) {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw NSError(domain: "源格式不对", code: 1)
    }
    let sourceName = obj["name"] as? String ?? "未命名源"
    let rawApps = obj["apps"] as? [[String: Any]] ?? []
    var apps: [RepoApp] = []
    for a in rawApps {
        let versions = a["versions"] as? [[String: Any]] ?? []
        let v = versions.first ?? [:]
        let download = (v["downloadURL"] as? String) ?? (a["downloadURL"] as? String) ?? ""
        guard !download.isEmpty else { continue }
        let sizeNum = (v["size"] as? NSNumber) ?? (a["size"] as? NSNumber)
        apps.append(RepoApp(
            name: a["name"] as? String ?? "未知",
            bundleID: a["bundleIdentifier"] as? String ?? "",
            version: (v["version"] as? String) ?? (a["version"] as? String) ?? "",
            size: sizeNum?.int64Value ?? 0,
            downloadURL: download,
            iconURL: a["iconURL"] as? String ?? "",
            desc: a["localizedDescription"] as? String ?? "",
            developer: a["developerName"] as? String ?? ""
        ))
    }
    return (sourceName, apps)
}

// MARK: - 大陆加速通道

let mirrorPrefixes = ["https://gh-proxy.com/", "https://ghproxy.net/", "https://mirror.ghproxy.com/"]

func acceleratedCandidates(_ urlString: String, useMirror: Bool) -> [String] {
    guard useMirror, let host = URL(string: urlString)?.host?.lowercased() else {
        return [urlString]
    }
    let mirrorHosts = ["github.com", "raw.githubusercontent.com", "objects.githubusercontent.com", "githubusercontent.com", "archive.org"]
    let canMirror = mirrorHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    guard canMirror else { return [urlString] }
    return mirrorPrefixes.map { $0 + urlString } + [urlString]
}

// MARK: - Download manager

final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: [String: Double] = [:]
    @Published var finishedFile: URL?
    @Published var errorText: String?
    @Published var useMirror: Bool = UserDefaults.standard.object(forKey: "useMirror") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useMirror, forKey: "useMirror") }
    }
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var names: [String: String] = [:]
    private var candidates: [String: [String]] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    static var downloadDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func download(_ app: RepoApp) {
        guard let url = URL(string: app.downloadURL) else {
            errorText = "下载地址不对"
            return
        }
        let key = app.id
        if tasks[key] != nil { return }
        var fileName = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if !fileName.lowercased().hasSuffix(".ipa") {
            fileName = app.name.replacingOccurrences(of: "/", with: "-") + ".ipa"
        }
        names[key] = fileName
        candidates[key] = acceleratedCandidates(app.downloadURL, useMirror: useMirror)
        DispatchQueue.main.async { self.progress[key] = 0 }
        startNext(key)
    }

    func startNext(_ key: String) {
        guard var list = candidates[key], !list.isEmpty else {
            DispatchQueue.main.async {
                self.errorText = "下载失败：所有通道都试过了，开代理再试"
                self.progress[key] = nil
                self.tasks[key] = nil
            }
            return
        }
        let next = list.removeFirst()
        candidates[key] = list
        guard let url = URL(string: next) else {
            startNext(key)
            return
        }
        DispatchQueue.main.async { self.progress[key] = 0 }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        task.taskDescription = key
        tasks[key] = task
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async { self.progress[key] = p }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription else { return }
        let head = (try? FileHandle(forReadingFrom: location).read(upToCount: 2)) ?? nil
        let isPK = head?.count == 2 && head?[0] == 0x50 && head?[1] == 0x4B
        guard isPK else {
            startNext(key)
            return
        }
        let fileName = names[key] ?? "app.ipa"
        var dest = Self.downloadDir.appendingPathComponent(fileName)
        var i = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = (fileName as NSString).deletingPathExtension
            dest = Self.downloadDir.appendingPathComponent("\(base)-\(i).ipa")
            i += 1
        }
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            DispatchQueue.main.async {
                self.progress[key] = 1
                self.tasks[key] = nil
                self.finishedFile = dest
            }
        } catch {
            DispatchQueue.main.async {
                self.errorText = "保存失败：\(error.localizedDescription)"
                self.progress[key] = nil
                self.tasks[key] = nil
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let key = task.taskDescription else { return }
        _ = error
        if let remaining = candidates[key], !remaining.isEmpty {
            startNext(key)
        } else {
            DispatchQueue.main.async {
                self.errorText = "下载失败：所有通道都试过了，开代理再试"
                self.progress[key] = nil
                self.tasks[key] = nil
            }
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var downloader = DownloadManager()
    @State private var sources: [SourceItem] = ContentView.loadSources()
    @State private var selected: SourceItem?
    @State private var apps: [RepoApp] = []
    @State private var loading = false
    @State private var status = "选一个源，或者添加新源"
    @State private var search = ""
    @State private var showAdd = false
    @State private var newURL = ""
    @State private var shareFile: URL?

    static let preset: [SourceItem] = [
        SourceItem(name: "Accretion", url: "https://getaccretion.github.io/source.json"),
        SourceItem(name: "AppTesters", url: "https://repository.apptesters.org"),
    ]

    static func loadSources() -> [SourceItem] {
        if let data = UserDefaults.standard.data(forKey: "sources"),
           let list = try? JSONDecoder().decode([SourceItem].self, from: data), !list.isEmpty {
            return list
        }
        return preset
    }

    func saveSources() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: "sources")
        }
    }

    var filtered: [RepoApp] {
        if search.isEmpty { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        TabView {
            NavigationStack {
                VStack(spacing: 0) {
                    sourceBar
                    Divider()
                    if loading {
                        Spacer()
                        ProgressView("正在读取源…")
                        Spacer()
                    } else if apps.isEmpty {
                        Spacer()
                        Text(status).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                        Spacer()
                    } else {
                        List(filtered) { app in
                            AppRow(app: app, progress: downloader.progress[app.id]) {
                                downloader.download(app)
                            }
                        }
                        .listStyle(.plain)
                        .searchable(text: $search, prompt: "搜索 App 名字")
                    }
                }
                .navigationTitle("源下载")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Toggle("大陆加速", isOn: $downloader.useMirror)
                            .toggleStyle(.button)
                            .font(.caption)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showAdd = true } label: { Image(systemName: "plus") }
                    }
                }
            }
            .tabItem { Label("应用源", systemImage: "square.grid.2x2") }

            DownloadedView()
                .tabItem { Label("已下载", systemImage: "arrow.down.circle") }
        }
        .alert("添加应用源", isPresented: $showAdd) {
            TextField("源地址 https://…/source.json", text: $newURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("添加并打开") { addSource() }
            Button("取消", role: .cancel) {}
        }
        .alert("提示", isPresented: Binding(
            get: { downloader.errorText != nil },
            set: { if !$0 { downloader.errorText = nil } }
        )) {
            Button("好") { downloader.errorText = nil }
        } message: {
            Text(downloader.errorText ?? "")
        }
        .onChange(of: downloader.finishedFile) { _, file in
            if let file { shareFile = file }
        }
        .sheet(item: Binding(
            get: { shareFile.map { ShareItem(url: $0) } },
            set: { shareFile = $0?.url }
        )) { item in
            ShareSheet(url: item.url)
        }
        .task {
            if selected == nil, let first = sources.first {
                await load(first)
            }
        }
    }

    private var sourceBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sources) { s in
                    Button {
                        Task { await load(s) }
                    } label: {
                        Text(s.name)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(selected == s ? Color.accentColor : Color.gray.opacity(0.18))
                            .foregroundStyle(selected == s ? .white : .primary)
                            .clipShape(Capsule())
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            sources.removeAll { $0 == s }
                            saveSources()
                            if selected == s { selected = nil; apps = [] }
                        } label: { Label("删除这个源", systemImage: "trash") }
                    }
                }
            }
            .padding(.horizontal).padding(.vertical, 10)
        }
    }

    func addSource() {
        var url = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        newURL = ""
        guard !url.isEmpty else { return }
        if !url.hasPrefix("http") { url = "https://" + url }
        let item = SourceItem(name: URL(string: url)?.host ?? "新源", url: url)
        if !sources.contains(item) {
            sources.append(item)
            saveSources()
        }
        Task { await load(item) }
    }

    func load(_ source: SourceItem) async {
        selected = source
        loading = true
        search = ""
        status = "正在读取…"
        defer { loading = false }
        guard URL(string: source.url) != nil else {
            status = "源地址不对"
            return
        }
        var lastError: Error?
        for candidate in acceleratedCandidates(source.url, useMirror: downloader.useMirror) {
            guard let url = URL(string: candidate) else { continue }
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 20
                req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await URLSession.shared.data(for: req)
                let parsed = try parseSource(data)
                apps = parsed.apps
                status = "\(parsed.name)：共 \(parsed.apps.count) 个"
                if let idx = sources.firstIndex(of: source), sources[idx].name != parsed.name {
                    sources[idx].name = parsed.name
                    selected = sources[idx]
                    saveSources()
                }
                return
            } catch {
                lastError = error
                continue
            }
        }
        apps = []
        status = "读取失败：\(lastError?.localizedDescription ?? "未知错误")\n检查网络，或开代理再试"
    }
}

struct AppRow: View {
    let app: RepoApp
    let progress: Double?
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: app.iconURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "app.fill").foregroundStyle(.secondary)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text("版本 \(app.version.isEmpty ? "?" : app.version) · \(app.sizeText)")
                    .font(.caption).foregroundStyle(.secondary)
                if !app.desc.isEmpty {
                    Text(app.desc).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if let p = progress, p < 1 {
                VStack(spacing: 4) {
                    ProgressView(value: p).frame(width: 54)
                    Text("\(Int(p * 100))%").font(.caption2).foregroundStyle(.secondary)
                }
            } else if progress == 1 {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button(action: onDownload) {
                    Image(systemName: "arrow.down.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}

struct DownloadedView: View {
    @State private var files: [URL] = []
    @State private var shareFile: URL?

    var body: some View {
        NavigationStack {
            Group {
                if files.isEmpty {
                    Text("还没有下载的 IPA\n下载完会放在这里，点一下就能分享到签名工具")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                } else {
                    List {
                        ForEach(files, id: \.path) { file in
                            Button { shareFile = file } label: {
                                HStack {
                                    Image(systemName: "shippingbox.fill").foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading) {
                                        Text(file.lastPathComponent).lineLimit(2).foregroundStyle(.primary)
                                        Text(sizeText(file)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { idx in
                            for i in idx { try? FileManager.default.removeItem(at: files[i]) }
                            reload()
                        }
                    }
                }
            }
            .navigationTitle("已下载")
            .onAppear { reload() }
            .refreshable { reload() }
            .sheet(item: Binding(
                get: { shareFile.map { ShareItem(url: $0) } },
                set: { shareFile = $0?.url }
            )) { item in
                ShareSheet(url: item.url)
            }
        }
    }

    func reload() {
        let dir = DownloadManager.downloadDir
        let list = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        files = list.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    func sizeText(_ file: URL) -> String {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return String(format: "%.1f MB", Double(size) / 1048576.0)
    }
}

struct ShareItem: Identifiable {
    var id: String { url.path }
    var url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
