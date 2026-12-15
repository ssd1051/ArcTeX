import SwiftUI
import AppKit

struct DiagnosticPanelSelection {
    enum Mode: Hashable { case all, errors, warnings, raw }
    var history: UUID? = nil
    var mode: Mode = .all
    var change: DiagnosticPanelChange? = nil
}

struct DiagnosticPanelList {
    let errors: [TeXDiagnostic]
    let warnings: [TeXDiagnostic]

    init(_ items: [TeXDiagnostic]) {
        errors = items.filter { $0.severity == .error }
        warnings = items.filter { $0.severity == .warning }
    }

    func rows(_ mode: DiagnosticPanelSelection.Mode) -> [TeXDiagnostic] {
        switch mode {
        case .all: return errors + warnings
        case .errors: return errors
        case .warnings: return warnings
        case .raw: return []
        }
    }
}

enum DiagnosticPanelActivity: Equatable {
    case current, compiling, pending, manual, blocked

    @MainActor init(_ studio: Studio) {
        if studio.compiling { self = .compiling }
        else if studio.diagnosticRevision == studio.revision { self = .current }
        else if studio.saveError != nil { self = .blocked }
        else if !studio.autoCompile { self = .manual }
        else if studio.dirty || !studio.diagnosticHistory.isEmpty || !studio.log.isEmpty { self = .pending }
        else { self = .current }
    }
}

struct DiagnosticsPanel: View {
    @ObservedObject var studio: Studio
    @State private var selection: DiagnosticPanelSelection

    init(studio: Studio, selection: DiagnosticPanelSelection = .init()) {
        self.studio = studio
        _selection = State(initialValue: selection)
    }

    private var historical: Bool { selection.history != nil }

    private var batch: DiagnosticBatch? {
        guard let id = selection.history else { return nil }
        return studio.diagnosticHistory.first { $0.id == id }
    }

    var body: some View {
        let record = batch
        let activity = DiagnosticPanelActivity(studio)
        let diagnostics = historical ? (record?.diagnostics ?? []) : studio.diagnostics
        let log = historical ? (record?.log ?? "") : studio.log
        let list = DiagnosticPanelList(diagnostics)
        VStack(spacing: 0) {
            Hairline()
            header
            if let change = selection.change {
                DiagnosticComparison(studio: studio, change: change, historical: historical) {
                    selection.change = nil
                }
            } else if !historical && activity != .current {
                waiting(activity)
            } else if historical && record == nil {
                placeholder(L("This entry was cleared", "此记录已清除"), symbol: "clock.arrow.circlepath")
            } else {
                filters(list)
                Hairline()
                if selection.mode == .raw {
                    rawLog(log)
                } else {
                    cards(list, log: log)
                }
            }
        }
        .background(Color.sheet).foregroundStyle(Color.ink).tint(.folio)
        .onChange(of: studio.focusedDiagnostic) { _, id in if id != nil { selection = .init() } }
        .onChange(of: studio.main) { _, _ in selection = .init() }
        .onChange(of: studio.diagnostics) { _, _ in
            if !historical && selection.mode != .raw { selection.mode = .all }
        }
    }

    private func waiting(_ activity: DiagnosticPanelActivity) -> some View {
        VStack(spacing: 12) {
            switch activity {
            case .compiling:
                ProgressView().controlSize(.small)
                Text(L("Diagnostics will appear when compilation finishes.", "正在编译，完成后将显示最新诊断。"))
            case .pending:
                Label(L("Source changed. Waiting to compile.", "源码已修改，正在等待编译。"), systemImage: "clock")
            case .manual:
                Text(L("Live Compile is off. Compile to update diagnostics.", "实时编译已关闭。编译后可查看最新诊断。"))
                Button(L("Compile Now", "立即编译")) { studio.compile() }.controlSize(.small)
            case .blocked:
                Label(L("Resolve the save warning in the editor before compiling.", "暂时无法编译，请先处理编辑器中的保存提示。"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.ppt)
            case .current: EmptyView()
            }
            if let last = studio.diagnosticHistory.first {
                Button { selection = .init(history: last.id) } label: {
                    Label(L("View Previous Errors", "查看上次错误"), systemImage: "clock.arrow.circlepath")
                }.buttonStyle(.link)
            }
        }
        .font(.callout).multilineTextAlignment(.center).foregroundStyle(Color.muted)
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.rail)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Label(L("Diagnostics", "编译诊断"), systemImage: "stethoscope")
                .font(.system(size: 12.5, weight: .semibold)).fixedSize()
            Spacer(minLength: 1)
            if selection.change == nil {
                historyMenu
                if historical {
                    Text(L("Read-only", "只读")).font(.caption).foregroundStyle(Color.muted).fixedSize()
                } else {
                    Button { studio.showAISettings = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                            Text(studio.autoDiagnose ? L("AI Auto", "AI 自动") : L("AI Manual", "AI 手动"))
                        }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 5).frame(height: 24)
                    }.buttonStyle(SoftButton(tone: studio.autoDiagnose ? .folio : .muted))
                        .help(L("Configure \(studio.provider.title) and automatic diagnostics", "配置 \(studio.provider.title) 和自动诊断"))
                }
            }
            Tool("xmark", L("Close diagnostics", "关闭编译诊断"), size: 23) { studio.showLog = false }
        }.lineLimit(1).minimumScaleFactor(0.88).frame(height: 36).padding(.leading, 10).padding(.trailing, 6)
    }

    private var historyMenu: some View {
        Menu {
            Button {
                selection = .init()
            } label: {
                Label(L("Current Build", "本次编译"), systemImage: historical ? "doc" : "checkmark")
            }
            if !studio.diagnosticHistory.isEmpty {
                Divider()
                Section(L("Recent Failures", "最近失败")) {
                    ForEach(studio.diagnosticHistory) { record in
                        let time = record.date.formatted(.dateTime.year().month().day().hour().minute().second()
                            .locale(Locale(identifier: InterfaceLanguage.current.rawValue)))
                        let errors = record.diagnostics.filter { $0.severity == .error }.count
                        Button { selection = .init(history: record.id) } label: {
                            Label(L("\(time) · \(errors) \(errors == 1 ? "error" : "errors")", "\(time) · \(errors) 个错误"),
                                  systemImage: record.id == selection.history ? "checkmark" : "clock")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                if let record = batch { Text(record.date, style: .time).monospacedDigit() }
                else { Text(historical ? L("History", "历史") : L("Current", "本次")) }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(historical ? Color.folio : Color.ink)
                .frame(height: 24).padding(.horizontal, 4)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(L("Current build and recent failures", "本次编译与最近失败的记录"))
    }

    private func filters(_ list: DiagnosticPanelList) -> some View {
        HStack(spacing: 4) {
            filter(.all, L("All", "全部"), symbol: nil, tone: .folio)
            filter(.errors, L("Errors \(list.errors.count)", "错误 \(list.errors.count)"), symbol: "xmark.circle.fill", tone: .red)
            filter(.warnings, L("Warnings \(list.warnings.count)", "警告 \(list.warnings.count)"), symbol: "exclamationmark.triangle.fill", tone: .orange)
            Spacer(minLength: 1)
            filter(.raw, L("Log", "日志"), symbol: "terminal", tone: .folio)
        }.padding(.horizontal, 9).padding(.bottom, 7)
    }

    private func filter(_ mode: DiagnosticPanelSelection.Mode, _ title: String,
                        symbol: String?, tone: Color) -> some View {
        let active = selection.mode == mode
        return Button {
            selection.mode = active ? .all : mode
        } label: {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).foregroundStyle(tone) }
                Text(title).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 5).frame(height: 24)
                .background(tone.opacity(active ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(SoftButton(tone: active ? .ink : .muted))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private func cards(_ list: DiagnosticPanelList, log: String) -> some View {
        let items = list.rows(selection.mode)
        if items.isEmpty {
            if selection.mode == .errors { placeholder(L("No errors", "没有错误"), symbol: "checkmark.circle") }
            else if selection.mode == .warnings { placeholder(L("No warnings", "没有警告"), symbol: "checkmark.circle") }
            else if historical || studio.buildError { rawLog(log) }
            else if studio.compiling { placeholder(L("Compiling…", "正在编译…"), symbol: "clock") }
            else if log.isEmpty { placeholder(L("Waiting for the first build", "等待首次编译"), symbol: "doc.text") }
            else { placeholder(L("No issues in this build", "本次编译没有发现问题"), symbol: "checkmark.circle") }
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { item in
                            DiagnosticPanelCard(studio: studio, item: item, historical: historical) { selection.change = $0 }
                                .id(item.id)
                        }
                    }.padding(10)
                }
                .onAppear {
                    if !historical, let id = studio.focusedDiagnostic { reader.scrollTo(id, anchor:.top) }
                }
                .onChange(of:studio.focusedDiagnostic) { _, id in
                    if let id { reader.scrollTo(id, anchor:.top) }
                }
            }
            .background(Color.rail)
            .id(ListID(batch: selection.history, mode: selection.mode, first: items.first?.id))
        }
    }

    private struct ListID: Hashable {
        let batch: UUID?
        let mode: DiagnosticPanelSelection.Mode
        let first: String?
    }

    private func rawLog(_ log: String) -> some View {
        ScrollView {
            Text(verbatim: log.isEmpty ? L("No build log yet", "暂无编译日志") : log)
                .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }.background(Color.rail).id(selection.history)
    }

    private func placeholder(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.callout).foregroundStyle(Color.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.rail)
    }
}
