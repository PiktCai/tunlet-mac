import SwiftUI
import UniformTypeIdentifiers

final class DiagnosticsPresentation: ObservableObject {
    @Published var confirmDiscard = false
    @Published var exportError = false
}

struct NetworkDiagnostics: View {
    @ObservedObject var model: ConnectionModel
    @StateObject private var presentation = DiagnosticsPresentation()

    // Only export allow-listed state labels. Never read VM logs, accounts,
    // proxy addresses, network names, file paths, or the helper token here.
    private var rows: [(String, String)] {
        [
            ("运行环境", model.runtimeReady ? "已就绪" : "未就绪"),
            ("虚拟机", model.monitor.uncertain ? "待确认" : (model.running ? "运行中" : "已停止")),
            ("连接", model.status),
            ("系统代理", model.proxyState.label),
            ("恢复记录", model.proxyState == .invalid ? "不可读" : (model.proxyPending ? "可读" : "无"))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if model.proxyState == .invalid || model.proxyState == .conflict {
                Text("请在系统设置的网络代理中核对各服务。若仍指向 127.0.0.1:11080，请先手动恢复。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if model.monitor.uncertain {
                Text("暂时无法确认隧道状态。可以重新检查，或停止当前会话后重新连接。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("停止当前会话") { model.disconnect() }.disabled(model.busy)
            }
            if !model.proxyMessage.isEmpty { Text(model.proxyMessage).foregroundStyle(.orange) }
            if presentation.exportError { Text("无法保存诊断摘要。").foregroundStyle(.red) }
            HStack {
                Button("重新检查") { model.refresh() }.disabled(model.refreshing)
                Button("导出摘要…") { export() }
                Spacer()
                if model.proxyState == .invalid {
                    Button("清理损坏记录…") { presentation.confirmDiscard = true }
                } else if model.proxyPending {
                    Button("恢复原代理") { model.restoreProxy() }
                } else if model.connected && !model.monitor.uncertain {
                    Button("启用系统代理") { model.enableProxy() }
                }
            }.disabled(model.busy)
        }
        .padding(20).frame(width: 410)
        .onAppear { model.refresh() }
        .alert("清理损坏的恢复记录？", isPresented: $presentation.confirmDiscard) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) { model.discardInvalidRecord() }
        } message: {
            Text("仅在所有网络服务均未使用 Tunlet 代理时清理记录。此操作不会修改系统代理。")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Tunlet-Diagnostics.txt"
        let text = rows.map { "\($0.0)　\($0.1)" }.joined(separator: "\n")
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8); presentation.exportError = false }
            catch { presentation.exportError = true }
        }
    }
}
