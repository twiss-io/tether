import SwiftUI
import RemoteCore
import RemoteClient
import UniformTypeIdentifiers

struct TransferDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

@MainActor @Observable final class PhoneExchange {
    var path = [String]()
    var root = ""
    var items = [SharedEntry]()
    var writable = false
    var truncated = false
    var notice = ""
    var progress: Double?
    var exportName = ""
    var document: TransferDocument?
    var exporting = false
    private(set) var waitingForFolder = false
    private(set) var connection = UUID()
    private var reader: Task<Data?, Never>?
    private var savedName: String?
    private var token: UUID?
    private var pending: Exchange?
    private var bytes = Data()
    private var timer: Task<Void, Never>?
    private weak var session: ClientSession?
    private var macID: Data?
    var busy: Bool { token != nil }
    var destination: String { ([root] + path).joined(separator: " / ") }
    var operation: String {
        switch pending {
        case .list: return "Refreshing folder…"
        case .download: return "Downloading…"
        case .upload: return "Uploading…"
        case .readText, .writeText: return "Copying text…"
        default: return "Preparing file…"
        }
    }

    func open(_ client: ClientSession) {
        if session === client, macID == client.mac?.id { return }
        reset()
        session = client
        macID = client.mac?.id
        list([])
    }
    func reset() {
        cancel()
        connection = UUID()
        waitingForFolder = false
        root = ""; path = []; items = []; writable = false; truncated = false
        savedName = nil; document = nil; exporting = false; notice = ""; session = nil; macID = nil
    }
    func list(_ folder: [String]) { start(.list(folder)) }
    func refresh() {
        guard !exporting, document == nil, session?.state == .connected else { return }
        list(path)
    }
    func start(_ request: Exchange, payload: Data = Data()) {
        guard !busy else { return }
        token = UUID(); notice = ""; bytes = payload
        send(request)
    }
    private func send(_ request: Exchange) {
        guard let token, let session, session.state == .connected, macID == session.mac?.id else {
            finish("Reconnect to your Mac."); return
        }
        pending = request
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard !Task.isCancelled, self?.token == token else { return }
            self?.cancel()
            self?.notice = "No response. Check your connection and update Tether on both devices."
        }
        Task { [weak self] in
            guard self?.token == token, self?.macID == session.mac?.id else { return }
            await session.send(.exchange(token, request))
        }
    }
    private func finish(_ message: String = "") {
        reader?.cancel(); reader = nil
        timer?.cancel(); timer = nil; token = nil; pending = nil; progress = nil; bytes = Data()
        notice = message
    }
    func cancel() {
        if pending != nil, let token, let session, let macID {
            Task { if session.mac?.id == macID { await session.send(.exchange(token, .cancel)) } }
        }
        savedName = nil
        finish("Cancelled.")
    }
    func receive(_ id: UUID, _ result: ExchangeResult) {
        guard id == token, macID == session?.mac?.id, let pending else { return }
        switch (pending, result) {
        case (_, .failure(let message)):
            if case .list = pending {
                items = []; writable = false; root = ""; path = []; truncated = false
                waitingForFolder = message.hasPrefix("Choose a shared folder")
                if waitingForFolder { savedName = nil; finish(); return }
            }
            savedName = nil
            finish(message)
        case (.list(let folder), .entries(let name, let entries, let allowed, let limited)):
            waitingForFolder = false
            path = folder; root = name; writable = allowed; truncated = limited
            items = entries.sorted { a, b in
                a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            finish(savedName.map { "Saved “\($0)” on Mac" } ?? "")
            savedName = nil
        case (.download(let file, let offset), .part(let data, let total)):
            guard total <= Exchange.limit, data.count <= Exchange.chunk,
                  offset == bytes.count, total >= offset + data.count,
                  !data.isEmpty || total == 0 else { finish("Invalid transfer."); return }
            bytes.append(data)
            if bytes.count == total {
                exportName = file.last ?? "File"; document = TransferDocument(bytes)
                finish(); exporting = true
            } else {
                progress = Double(bytes.count) / Double(total)
                send(.download(file, offset: bytes.count))
            }
        case (.upload(let file, let offset, let total, let part), .received(let next)):
            guard next == offset + part.count, next <= total else { finish("Invalid transfer."); return }
            if next == total { savedName = file.last; finish(); list(path) }
            else {
                progress = Double(next) / Double(total)
                send(.upload(file, offset: next, total: total, data: bytes.subdata(in: next..<min(next + Exchange.chunk,total))))
            }
        case (.readText, .text(let value)) where value.utf8.count <= Exchange.textLimit:
            UIPasteboard.general.setItems([[UTType.plainText.identifier: value]], options: [.localOnly: true])
            finish("Copied to iPhone")
        case (.writeText, .success): finish("Copied to Mac")
        default: finish("Unexpected response.")
        }
    }
    func nameProblem(_ name: String) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.hasPrefix(".") ||
            name.contains("/") || name.contains("\0") || name.utf8.count > 255 {
            return "Use a shorter, visible filename without a slash or leading dot."
        }
        if items.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return "That name is already in use. Choose another name."
        }
        return nil
    }
    func upload(_ url: URL, as name: String, connection: UUID) async {
        guard connection == self.connection, writable, !busy, nameProblem(name) == nil else { return }
        let selection = UUID()
        notice = ""
        token = selection
        let task = Task.detached { () -> Data? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard !Task.isCancelled, let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, (info.fileSize ?? 0) <= Exchange.limit else { return nil }
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var data = Data()
            do {
                while !Task.isCancelled {
                    guard let part = try handle.read(upToCount: Exchange.chunk), !part.isEmpty else {
                        if let size = info.fileSize, data.count != size { return nil }
                        return data
                    }
                    guard data.count + part.count <= Exchange.limit else { return nil }
                    data.append(part)
                }
            } catch { return nil }
            return nil
        }
        reader = task
        let data = await task.value
        guard token == selection else { return }
        finish()
        guard let data, data.count <= Exchange.limit else { notice = "Choose a readable file up to 32 MB."; return }
        start(.upload(path + [name], offset: 0, total: data.count, data: data.prefix(Exchange.chunk)), payload: data)
    }
}

struct MacFilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scene
    @State private var importing = false
    @State private var pickerConnection: UUID?
    @State private var uploadURL: URL?
    @State private var uploadName = ""
    @State private var query = ""
    private var files: PhoneExchange { model.exchange }
    private var visibleItems: [SharedEntry] {
        files.items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        @Bindable var files = files
        NavigationStack {
            List {
                clipboard
                if !files.notice.isEmpty {
                    Text(files.notice).font(.callout).foregroundStyle(.secondary)
                }
                if files.waitingForFolder {
                    Section("Share a folder") {
                        Label("On your Mac, open Tether → Settings → Phones & Folders. Expand Files, clipboard & automations for this iPhone, then choose a folder.", systemImage: "folder.badge.plus")
                        Button("Check access now", systemImage: "arrow.clockwise") { files.refresh() }
                            .disabled(files.busy)
                    }
                }
                if !files.root.isEmpty { folder }
            }
            .navigationTitle("Mac files")
            .searchable(text: $query, prompt: "Search this folder")
            .refreshable { files.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if files.busy {
                        Button("Cancel") { files.cancel() }.accessibilityIdentifier("cancelTransfer")
                    } else {
                        Button("Refresh", systemImage: "arrow.clockwise") { files.refresh() }
                            .disabled(model.session.state != .connected)
                            .accessibilityIdentifier("refreshMacFiles")
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                if files.busy {
                    HStack {
                        Text(files.operation).font(.subheadline)
                        Spacer()
                        if let progress = files.progress {
                            ProgressView(value: progress)
                            Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        } else { ProgressView() }
                    }
                    .padding().background(.regularMaterial)
                }
            }
            .onChange(of: files.path) { query = "" }
            .onChange(of: model.session.state) {
                if model.session.state == .connected { files.open(model.session) }
                else {
                    uploadURL = nil
                    files.reset()
                    files.notice = "Reconnect to your Mac."
                }
            }
            .onAppear { files.open(model.session) }
            .onDisappear { if !importing && uploadURL == nil && !files.exporting { files.reset() } }
            .onChange(of: scene) {
                if scene == .active && !importing && uploadURL == nil { files.refresh() }
            }
            .task(id: files.waitingForFolder && scene == .active) {
                guard files.waitingForFolder, scene == .active else { return }
                // During Mac setup, check briefly without continually polling a paired Mac.
                for _ in 0..<6 {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard files.waitingForFolder, files.notice.isEmpty else { return }
                    files.refresh()
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                guard pickerConnection == files.connection else { return }
                switch result {
                case .success(let url):
                    uploadName = url.lastPathComponent
                    uploadURL = url
                case .failure(let error): files.notice = error.localizedDescription
                }
            }
            .sheet(isPresented: Binding(get: { uploadURL != nil }, set: { if !$0 { uploadURL = nil } })) {
                if let url = uploadURL, let connection = pickerConnection {
                    uploadConfirmation(url, connection: connection)
                }
            }
            .fileExporter(isPresented: $files.exporting, document: files.document, contentType: .data, defaultFilename: files.exportName) { result in
                files.document = nil
                switch result {
                case .success(let url): files.notice = "Saved “\(url.lastPathComponent)” to Files."
                case .failure(let error): files.notice = error.localizedDescription
                }
            }
            .onChange(of: files.exporting) {
                if !files.exporting { files.document = nil }
            }
        }
    }

    private var clipboard: some View {
        Section {
            Button("Copy Mac text to iPhone", systemImage: "arrow.down.doc") { files.start(.readText) }
            Button("Copy iPhone text to Mac", systemImage: "arrow.up.doc") {
                guard let value = UIPasteboard.general.string, value.utf8.count <= Exchange.textLimit else {
                    files.notice = "Copy plain text up to 64 KB first."; return
                }
                files.start(.writeText(value))
            }
        } header: { Text("Clipboard") } footer: {
            Text("Replaces the destination clipboard once. Allow clipboard text for this iPhone in Phones & Folders on your Mac.")
        }
        .disabled(files.busy || model.session.state != .connected)
    }

    private var folder: some View {
        let entries = visibleItems
        return Section {
            if !files.path.isEmpty {
                Button("Up one folder", systemImage: "arrow.turn.up.left") { files.list(Array(files.path.dropLast())) }
            }
            if files.writable {
                Button("Upload from Files", systemImage: "square.and.arrow.up") {
                    pickerConnection = files.connection
                    importing = true
                }
            }
            ForEach(entries) { item in
                let oversized = !item.folder && item.bytes > Exchange.limit
                Button {
                    if item.folder { files.list(files.path + [item.name]) }
                    else { files.start(.download(files.path + [item.name], offset: 0)) }
                } label: {
                    HStack {
                        Image(systemName: item.folder ? "folder.fill" : "doc").foregroundStyle(.tint)
                        Text(item.name).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        if !item.folder {
                            VStack(alignment: .trailing) {
                                Text(Int64(item.bytes), format: .byteCount(style: .file))
                                if oversized { Text("Over 32 MB") }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        if !oversized {
                            Image(systemName: item.folder ? "chevron.right" : "arrow.down.circle").foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(.plain).disabled(oversized)
            }
            if entries.isEmpty {
                Text(query.isEmpty ? "Empty folder" : "No matching files in this folder").foregroundStyle(.secondary)
            }
        } header: { Text(files.destination) }
        footer: {
            if files.truncated { Text("Showing the first 1,000 items.") }
            if !files.writable { Text("Read only. Allow new uploads in Phones & Folders on your Mac, then pull to refresh.") }
            Text("Tap a file to save it to Files. Up to 32 MB per file.")
        }.disabled(files.busy)
    }

    private func uploadConfirmation(_ url: URL, connection: UUID) -> some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Folder", value: files.destination)
                    TextField("Filename", text: $uploadName).autocorrectionDisabled().textInputAutocapitalization(.never)
                } footer: {
                    if let problem = files.nameProblem(uploadName) { Text(problem).foregroundStyle(.red) }
                    else { Text("Keep the extension to preserve the file type. Existing files won’t be replaced.") }
                }
            }
            .navigationTitle("Upload to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { uploadURL = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        let name = uploadName
                        uploadURL = nil
                        query = ""
                        Task { await files.upload(url, as: name, connection: connection) }
                    }.disabled(files.nameProblem(uploadName) != nil || connection != files.connection)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
