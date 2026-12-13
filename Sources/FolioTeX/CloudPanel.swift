import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CloudPanel: View {
    @ObservedObject var studio: Studio
    @ObservedObject var session: CloudSession
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var task: Task<Void,Never>?
    @State private var applying = false
    @State private var confirm = false
    @State private var comparing: TransferRow?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName:"arrow.triangle.2.circlepath.icloud")
                    .font(.system(size:22, weight:.medium)).foregroundStyle(Color.success)
                Text(L("Overleaf Sync", "Overleaf 同步")).font(.system(size:16,weight:.semibold))
                Spacer()
                if session.busy { ProgressView().controlSize(.small) }
                Button(session.busy && !applying ? L("Cancel Comparison", "取消比较") : L("Close", "关闭")) {
                    if session.busy { task?.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(applying)
            }.padding(18)
            Hairline()
            Group {
                if let result = session.result { success(result) }
                else if let row = comparing { difference(row) }
                else if session.reviewed { review }
                else { setup }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(20)
                .disabled(session.busy)
            if let message = session.message {
                Text(message).foregroundStyle(Color.ppt).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,20).padding(.bottom,12)
            }
            Hairline()
            footer
        }
        .foregroundStyle(Color.ink).tint(.folio).background(Color.sheet)
        .frame(width:665,height:528).interactiveDismissDisabled(session.busy)
        .onAppear {
            if studio.remember { session.address = AppPreferences.shared.string(forKey: CloudSession.addressKey(studio.root)) ?? "" }
        }
        .onDisappear { task?.cancel(); session.close() }
        .alert(L("Apply the selected changes?", "确认应用选定的更改？"),isPresented:$confirm) {
            Button(L("Cancel", "取消"),role:.cancel) {}
            Button(session.online ? L("Sync Selected Files", "同步选定文件") : L("Import Selected Files", "导入选定文件")) { execute() }
        } message: {
            Text(confirmationDetails)
        }
    }

    private var transferSummary: String {
        if session.exporting { return L("\(session.up) selected", "已选择 \(session.up) 项") }
        if session.online {
            return L("\(session.up) to upload · \(session.down) to download", "上传 \(session.up) 项　下载 \(session.down) 项")
        }
        return L("\(session.down) to import", "导入 \(session.down) 项")
    }

    private var confirmationDetails: String {
        let folder = session.location?.path ?? ""
        let compiling = session.down > 0 && studio.autoCompile && session.location == studio.root
        return [
            session.destinationName,
            L("Local folder: \(folder)", "本地目录 \(folder)"),
            transferSummary,
            L("ArcTeX backs up local files before replacing them.", "覆盖前会备份本地文件。"),
            compiling ? L("This project will compile downloads automatically. Only continue if you trust the source.",
                          "当前项目会自动编译下载的内容，请确认来源可信。") : nil,
            session.up > 0 ? L("Uploads may affect Overleaf comments and tracked changes. Check the selected files first.",
                               "推送可能影响 Overleaf 上的批注和修订，请先核对选中的内容。") : nil
        ].compactMap { $0 }.joined(separator: "\n")
    }

    private var setup: some View {
        VStack(alignment:.leading,spacing:15) {
            Picker(L("Transfer method", "方式"),selection:$mode) {
                Text(L("Git Sync", "Git 双向同步")).tag(0)
                Text(L("Import ZIP", "导入 ZIP")).tag(1)
                Text(L("Export ZIP", "导出源码 ZIP")).tag(2)
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: mode) { _,_ in session.message = nil; session.token = "" }
            Text(L("Local project", "本地项目")).font(.headline)
            HStack {
                Image(systemName:"folder").foregroundStyle(Color.folio)
                let folder = mode == 2 ? studio.root : session.alternate ?? studio.root
                Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle).help(folder.path)
                Spacer()
                if mode != 2 {
                    Button(session.alternate == nil ? L("Choose Empty Folder…", "选空目录…") : L("Use Current Project", "使用当前项目")) { selectFolder() }
                }
            }.font(.callout)
            Divider()
            if mode == 0 {
                Text(L("Overleaf project", "Overleaf 项目")).font(.headline)
                TextField(L("Overleaf project URL or project ID", "https://www.overleaf.com/project/… 或项目 ID"),text:$session.address)
                    .textFieldStyle(.roundedBorder)
                SecureField(L("Git access token", "Git 身份验证令牌"),text:$session.token).textFieldStyle(.roundedBorder)
                Text(L("Requires Git access for this project. ArcTeX uses your token for this session only. It compares files in a temporary folder and waits for your approval before syncing.", "项目需有 Git 权限。令牌仅用于本次连接。ArcTeX 会先在临时目录比较文件，等你确认后再同步。"))
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Link(L("Manage tokens on Overleaf", "在 Overleaf 管理令牌"),destination:URL(string:"https://www.overleaf.com/user/settings")!)
                    Spacer()
                    Link(L("Git integration guide", "查看 Git 集成说明"),destination:URL(string:"https://docs.overleaf.com/integrations-and-add-ons/git-integration-and-github-synchronization/git-integration")!)
                }.font(.callout)
            } else {
                Text(mode == 1 ? L("Import a project from Overleaf", "从 Overleaf 导入项目") : L("Prepare a project for Overleaf", "导出适用于 Overleaf 的源码包")).font(.headline)
                Text(mode == 1 ? L("Download your project’s source ZIP from Overleaf. Choose the ZIP here, compare the files and select what to import. You don’t need Git access.", "在 Overleaf 网页下载项目源码 ZIP，然后在这里选择压缩包。先比较、再选择要导入的文件。无需 Git 权限。")
                     : L("Choose source files, references and figures, then save the ZIP. Upload it to create a new Overleaf project. To update an existing project, unzip it and upload the files you want to replace.", "选定需要分享的源文件、参考文献和图片，然后保存 ZIP。可以在网页新建项目时上传它。更新现有项目时，先解压再上传选定的文件。"))
                    .font(.body).fixedSize(horizontal:false,vertical:true)
                Text(L("ZIP transfers work offline. You control what you upload.", "ZIP 模式不会连接账号或自动上传。")).foregroundStyle(Color.muted)
                Link(L("Open Overleaf projects", "打开 Overleaf 项目列表"),destination:URL(string:"https://www.overleaf.com/project")!)
            }
        }
    }

    private var review: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(session.destinationName).font(.headline).lineLimit(1).truncationMode(.middle)
            if let folder = session.location {
                Text(folder.lastPathComponent).font(.caption).foregroundStyle(Color.muted)
                    .lineLimit(1).truncationMode(.middle).help(folder.path)
            }
            HStack {
                Text(L("Files to review (\(session.rows.count))", "待核对文件（\(session.rows.count)）")).fontWeight(.semibold)
                Spacer()
                Button(session.exporting ? L("Select All", "选择全部") : L("Use Suggestions", "采用无冲突建议")) {
                    session.chooseSuggested(clear:false)
                }
                Button(L("Skip All", "全部跳过")) { session.chooseSuggested(clear:true) }
            }
            Hairline()
            if session.rows.isEmpty {
                Text(L("No differences to review.", "可同步文件已一致或没有可处理的文件。")).foregroundStyle(Color.muted)
            } else {
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(session.rows) { row in fileRow(row) }
                    }
                }
            }
            Spacer(minLength:0)
            Text(reviewHint)
                .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
        }
    }

    private var reviewHint: String {
        if session.exporting {
            return L("Click a file name to preview it. Only selected files go into the ZIP. The main preview PDF stays out.",
                     "点击文件名可预览内容。仅选中的文件会加入 ZIP，不包含主文稿的预览 PDF。")
        }
        return L("Click a file name to compare versions. ArcTeX skips conflicts by default. It won’t delete files automatically or upload the main preview PDF.",
                 "两端都改过的文件默认跳过。点击文件名可对照内容。不会自动删除文件，也不会上传主文稿的预览 PDF。")
    }

    private func fileStatus(_ row: TransferRow) -> String {
        if row.conflict { return L("Conflict", "待决定") }
        if row.remote == nil { return L("Local only", "仅本地") }
        if row.local == nil { return session.online ? L("Remote only", "仅远端") : L("ZIP only", "仅 ZIP") }
        return L("Changed", "有改动")
    }

    private func fileRow(_ row: TransferRow) -> some View {
        HStack(spacing:7) {
            Text(fileStatus(row)).font(.caption).foregroundStyle(row.conflict ? .ppt : Color.muted)
                .frame(width:76, alignment: .leading)
            Button { comparing = row } label: {
                Text(row.path).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.vertical,6).padding(.horizontal,4)
            }.buttonStyle(SoftButton(tone:.ink)).help(row.path)
            Picker(L("Direction", "方向"),selection:Binding(get:{session.choices[row.path] ?? .skip},
                                          set:{session.choose($0, path:row.path)})) {
                Text(L("Skip", "跳过")).tag(TransferAction.skip)
                if row.local != nil && (session.online || session.exporting) {
                    Text(session.exporting ? L("Add to ZIP", "加入 ZIP") : L("Upload ↑", "上传 ↑")).tag(TransferAction.upload)
                }
                if row.remote != nil && !session.exporting {
                    Text(session.online ? L("Download ↓", "下载 ↓") : L("Import ↓", "导入 ↓")).tag(TransferAction.download)
                }
            }.labelsHidden().frame(width:112)
        }.font(.system(size:12.5)).padding(.horizontal,4)
    }

    private func difference(_ row: TransferRow) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(row.path).font(.headline).lineLimit(1).truncationMode(.middle)
            HStack(alignment:.top) {
                ForEach([true,false],id:\.self) { here in
                    VStack(alignment:.leading) {
                        Text(here ? L("Local", "本地") : session.online ? "Overleaf" : "ZIP").font(.callout.weight(.semibold))
                        ScrollView {
                            Text(verbatim:session.preview(row,localSide:here)).font(.system(size:11.5,design:.monospaced))
                                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(9)
                        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.rail)
                    }.frame(maxWidth:.infinity)
                }
            }
            Text(L("Preview limited to the first 80,000 characters of each text file.", "仅显示文本文件前 80,000 个字符。")).font(.caption).foregroundStyle(Color.muted)
            fileRow(row)
        }
    }

    private func success(_ value: String) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Label(L("Transfer complete", "操作完成"),systemImage:"checkmark.circle.fill").font(.title2.bold()).foregroundStyle(Color.success)
            Text(value)
            if let backup = session.backup {
                Button(L("Show Backup in Finder", "在访达中查看备份")) { NSWorkspace.shared.open(backup) }
            }
        }
    }

    private var footer: some View {
        HStack {
            if session.busy {
                Text(applying ? L("Applying changes…", "正在应用已确认的更改…") : L("Checking files…", "正在检查文件…")).foregroundStyle(Color.muted)
                Spacer()
            } else if session.result != nil {
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.buttonStyle(AccentButton())
            } else if comparing != nil {
                Button(L("Back to Files", "返回文件列表")) { comparing = nil }
                Spacer()
            } else if session.reviewed {
                Button(L("Compare Again", "重新比较")) { session.reset() }
                Spacer()
                Text(transferSummary).font(.callout).foregroundStyle(Color.muted)
                Button(session.exporting ? L("Save ZIP…", "保存 ZIP…") : session.rows.isEmpty ? L("Mark as Synced", "确认一致") : L("Review Changes…", "确认更改…")) {
                    if session.exporting || session.rows.isEmpty { execute() } else { confirm = true }
                }.buttonStyle(AccentButton()).disabled(!session.canApply)
            } else {
                Text(L("Only approved files will sync.", "仅同步你确认的文件")).foregroundStyle(Color.muted).font(.callout)
                Spacer()
                Button(mode == 0 ? L("Connect and Compare", "连接并比较") : mode == 1 ? L("Choose ZIP…", "选择 ZIP…") : L("Choose Files", "选择文件")) { compare() }
                    .buttonStyle(AccentButton()).disabled(mode == 0 && (session.token.isEmpty || session.address.isEmpty))
            }
        }.padding(.horizontal,20).frame(height:60).background(Color.rail)
    }

    private func selectFolder() {
        if session.alternate != nil { session.alternate = nil; return }
        let panel = NSOpenPanel()
        panel.directoryURL = studio.defaultPanelFolder
        panel.canCreateDirectories = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = L("Choose an empty folder for the new project.", "请选择一个空文件夹，用于下载新项目。")
        if panel.runModal() == .OK { session.alternate = panel.url }
    }

    private func compare() {
        var archive: URL?
        if mode == 1 {
            let panel = NSOpenPanel()
            panel.directoryURL = studio.defaultPanelFolder
            panel.canCreateDirectories = false
            panel.allowedContentTypes = [.zip]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            archive = url
        }
        run(writing:false) {
            let source: CloudSource
            if let archive { source = .archive(archive) }
            else if mode == 2 { source = .package }
            else {
                let id = try ProjectAddress.parse(session.address)
                source = .git(id,try OverleafGit(id:id,token:session.token))
            }
            try await session.compare(studio:studio,source:source)
        }
    }

    private func execute() {
        var target: URL?
        if session.exporting {
            let panel = NSSavePanel()
            panel.directoryURL = studio.defaultPanelFolder
            panel.canCreateDirectories = false
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = studio.root.lastPathComponent + "-source.zip"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url
        }
        run(writing:true) { try await session.commit(studio:studio, destination:target) }
    }

    private func run(writing: Bool, _ work: @escaping @MainActor () async throws -> Void) {
        applying = writing
        session.busy = true
        session.message = nil
        task = Task { @MainActor in
            defer { session.busy = false; applying = false }
            do { try await work() }
            catch is CancellationError { session.message = L("Canceled.", "已取消。") }
            catch { session.message = error.localizedDescription }
        }
    }
}
