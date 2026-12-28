import SwiftUI
import UniformTypeIdentifiers
import RecallContracts

struct PluginSettings: View {
    let model: Workbench
    @State private var selection: String?
    @State private var query = ""
    @State private var preview: Preview?
    @State private var busy = false
    @State private var failure: String?

    private struct Preview {
        let manifest: PluginManifest
        let package: PluginPackage?
        let previous: InstalledPlugin?
    }

    private var matches: [InstalledPlugin] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.pluginLibrary.filter {
            term.isEmpty || $0.manifest.displayName.localizedStandardContains(term) || $0.id.localizedStandardContains(term)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
            if let error = model.pluginLoadFailure {
                SettingRow(L10n.text("插件列表"), error) {
                    RecallButton(L10n.text("重试")) { Task { await model.refreshPlugins() } }.buttonStyle(Pill())
                }
            } else if let preview {
                review(preview)
            } else if let plugin = model.pluginLibrary.first(where: { $0.id == selection }),
                      let host = model.workspace.externalPlugins {
                PluginManagement(model: model, host: host, plugin: plugin) { selection = nil }
                    .id(plugin.revision)
            } else {
                library
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
        }
        .disabled(busy)
        .onAppear { selection = model.activePluginID }
        .task { await model.refreshPlugins() }
    }

    @ViewBuilder private var library: some View {
        HStack {
            RecallButton { inspect(package: true) } label: {
                RecallLabel(L10n.text("添加插件文件…"), symbol: "Plus")
            }
            .buttonStyle(PrimaryButton())
            .disabled(model.workspace.externalPlugins == nil)
            if busy { RecallLoading(L10n.text("正在检查文件")).controlSize(.mini) }
            Spacer()
            RecallButton(L10n.text("预览清单…")) { inspect(package: false) }.buttonStyle(Pill())
        }
        if model.pluginLibrary.isEmpty {
            Text(model.workspace.externalPlugins == nil
                 ? L10n.text("请在本地工作台中添加插件。")
                 : L10n.text("尚未安装插件。选择 .recallplugin 文件，核对权限后即可安装。"))
                .foregroundStyle(Palette.muted)
        } else {
            RecallSearchField(L10n.text("搜索插件名称或标识符"), text: $query)
            if matches.isEmpty {
                SettingRow(L10n.text("没有匹配的插件")) {
                    RecallButton(L10n.text("清空搜索")) { query = "" }.buttonStyle(Pill())
                }
            } else {
                SettingsGroup(L10n.text("已安装")) {
                    ForEach(matches) { plugin in
                        let status = plugin.enabled ? L10n.text("已启用") : L10n.text("已停用")
                        SettingRow(plugin.manifest.displayName, "v\(plugin.manifest.version) · \(status)") {
                            if plugin.enabled {
                                RecallButton(L10n.text("打开")) { model.openPlugin(plugin) }.buttonStyle(Pill())
                            }
                            RecallButton(L10n.text("设置")) {
                                failure = nil
                                selection = plugin.id
                            }.buttonStyle(Pill())
                        }
                    }
                }
            }
        }
    }

    private func inspect(package: Bool) {
        let title = package ? L10n.text("选择 .recallplugin 插件文件") : L10n.text("选择 JSON 清单")
        let types: [UTType] = package ? [UTType(filenameExtension: "recallplugin") ?? .data] : [.json]
        guard let url = RecallFilePanel.open(title: title, prompt: package ? L10n.text("检查插件") : L10n.text("预览"),
                                            resolveAliases: false, types: types).first else { return }
        failure = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                if package, let host = model.workspace.externalPlugins {
                    let file = try await host.inspect(url)
                    let previous = model.pluginLibrary.first { $0.id == file.manifest.id }
                    if let previous, previous.manifest.version.compare(file.manifest.version, options: .numeric) != .orderedAscending {
                        throw WorkspaceError.invalid(L10n.text("已安装 %@ %@，请选择更新的版本。", "\(previous.manifest.displayName)", "\(previous.manifest.version)"))
                    }
                    preview = Preview(manifest: file.manifest, package: file, previous: previous)
                } else {
                    preview = Preview(manifest: try await PluginManifest.read(url), package: nil, previous: nil)
                }
            } catch {
                failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("无法读取文件，请检查文件和访问权限。")
            }
        }
    }

    @ViewBuilder private func review(_ item: Preview) -> some View {
        let manifest = item.manifest
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            Text(manifest.displayName).font(ContentFont.title)
            Text("\(manifest.id) · v\(manifest.version)").font(ContentFont.caption).foregroundStyle(Palette.muted)
            if item.package == nil {
                Text(L10n.text("此清单仅供预览。安装时请选择 .recallplugin 文件。"))
            } else if let previous = item.previous {
                Text(L10n.text("将从 %@ 更新至 %@，更新后需要重新授权可选权限。", "\(previous.manifest.version)", "\(manifest.version)"))
            }
        }
        SettingsGroup(L10n.text("权限")) {
            SettingRow(L10n.text("必需权限"), permissionList(manifest.permissions)) { EmptyView() }
            if !manifest.optionalPermissions.isEmpty {
                SettingRow(L10n.text("可选权限 · 默认关闭"), permissionList(manifest.optionalPermissions)) { EmptyView() }
            }
        }
        if item.package == nil {
            SettingsGroup(L10n.text("清单声明")) {
                ForEach(manifest.pages) { item in SettingRow(manifest.hostPlugin == nil ? item.title : manifest.displayName, L10n.text("页面")) { EmptyView() } }
                ForEach(manifest.commands) { item in SettingRow(item.title, L10n.text("命令")) { EmptyView() } }
                ForEach(manifest.actions) { item in
                    SettingRow(item.title, item.placement == "project.action" ? L10n.text("项目文档") : L10n.text("记录")) { EmptyView() }
                }
            }
        }
        HStack {
            RecallButton(L10n.text("返回")) { preview = nil; failure = nil }.buttonStyle(Pill())
            Spacer()
            if busy { RecallLoading(L10n.text("正在安装插件")).controlSize(.mini) }
            if let package = item.package {
                RecallButton(item.previous == nil ? L10n.text("同意必需权限并安装") : L10n.text("确认更新")) {
                    install(package, replacing: item.previous?.revision)
                }.buttonStyle(PrimaryButton())
            }
        }
    }

    private func permissionList(_ keys: [String]) -> String {
        keys.isEmpty ? L10n.text("无") : keys.compactMap { PluginManifest.permissionLabels[$0] }.joined(separator: "、")
    }

    private func install(_ package: PluginPackage, replacing revision: UUID?) {
        guard !busy, let host = model.workspace.externalPlugins else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                let plugin = try await host.install(package, replacing: revision)
                model.replacePlugin(plugin.id, with: plugin)
                query = ""
                preview = nil
                selection = plugin.id
                model.notice = revision == nil ? L10n.text("已安装 %@", "\(plugin.manifest.displayName)") : L10n.text("已更新 %@", "\(plugin.manifest.displayName)")
            } catch {
                failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("安装失败，请重新选择插件文件。")
                if case WorkspaceError.conflict = error { await model.refreshPlugins() }
            }
        }
    }
}
