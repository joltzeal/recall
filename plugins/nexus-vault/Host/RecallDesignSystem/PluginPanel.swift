import SwiftUI
import RecallContracts

/// Short-lived view snapshots belong to one window and one installed plugin revision.
@MainActor final class PluginPageCache {
    typealias Location = PluginPanel.Location
    private(set) var revision: UUID?
    private var entries = [Location]()

    func clear() {
        entries.removeAll()
        revision = nil
    }

    func store(_ value: Location, revision: UUID) {
        guard ["overview", "shared", "stash", "stars", "read-later", "resources", "spaces",
               "online-search", "detail"].contains(value.action.action),
              value.page.submit == nil, value.page.draft == nil, value.page.link == nil,
              value.recentError == nil else { return }
        if self.revision != revision { clear() }
        self.revision = revision
        entries.removeAll { $0.action == value.action || $0.expiry <= .now }
        if entries.count >= 24 { entries.removeFirst() }
        entries.append(value)
    }

    func page(_ action: PluginAction, revision: UUID) -> Location? {
        guard self.revision == revision else { return nil }
        return entries.last { $0.action == action && $0.expiry > .now }
    }

    func invalidateDetails() {
        entries.removeAll { $0.action.action == "detail" }
    }

    func dashboardParent(of action: PluginAction, revision: UUID) -> Location? {
        guard self.revision == revision else { return nil }
        return entries.last {
            !$0.dashboardMenu.isEmpty && $0.expiry > .now &&
                ($0.page.folders.contains(action) || ($0.recent ?? $0.page).actions.contains(action))
        }
    }
}

struct PluginPanel: View {
    let model: Workbench
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let initial: PluginAction?
    let metrics: Metrics
    let preview: (Draft) -> Void

    struct Location {
        let page: PluginPage
        let action: PluginAction
        var query = ""
        var filters: [PluginAction] = []
        var folder: String?
        var folderAction: PluginAction?
        var type = ""
        var order = 0
        var position = PluginScrollPosition()
        var recent: PluginPage?
        var dashboardMenu = [PluginAction]()
        var recentError: String?
        let expiry: ContinuousClock.Instant = .now + .seconds(120)
        var recentRequests = Set<Data>()
        var nextRecent: PluginAction? {
            if let next = recent?.actions.first(where: { $0.action == "recent" }) { return next }
            return page.actions.first { $0.action == "recent" && !recentRequests.contains($0.parameters) }
        }

        var loadMore: PluginAction? {
            recent?.actions.first { $0.action == "load-more" && !recentRequests.contains($0.parameters) }
        }

        mutating func appendRecent(_ result: PluginPage, for action: PluginAction) {
            recentRequests.insert(action.parameters)
            if action.action == "load-more", let previous = recent {
                var seen = Set<Data>()
                let items = (previous.actions + result.actions).filter {
                    $0.action == "detail" && seen.insert($0.parameters).inserted
                }
                let more = result.actions.filter { $0.action == "load-more" }
                recent = PluginPage(title: result.title, text: result.text, fields: [], submit: nil,
                                    actions: items + more, draft: nil, link: nil,
                                    preview: previous.preview.merging(result.preview) { first, _ in first })
            } else if let previous = recent, page.actions.filter({ $0.action == "recent" }).count > 1 {
                // Legacy plugins return independent batches rather than ordered pages.
                var seen = Set<Data>()
                let items = (previous.actions + result.actions)
                    .filter { $0.action == "detail" && seen.insert($0.parameters).inserted }
                    .sorted { ($0.preview["date"] ?? "") > ($1.preview["date"] ?? "") }
                recent = PluginPage(title: result.title, text: result.text ?? previous.text, fields: [], submit: nil,
                                    actions: Array(items.prefix(24)), draft: nil, link: nil)
            } else {
                recent = result
            }
            if let next = recent?.actions.first(where: { ["recent", "load-more"].contains($0.action) }),
               recentRequests.contains(next.parameters) {
                recentError = L10n.text("服务返回了重复的分页，请刷新资源库。")
            }
        }
    }
    @State private var images = PluginImages()
    @State private var lightbox: PluginGallerySelection?
    @State private var slow = false
    @State private var location: Location?
    @State private var history = [Location]()
    @State private var menu = [PluginAction]()
    @State private var input = Values()
    @State private var query = ""
    @State private var selectedBookmark: PluginBookmark?
    @State private var request: PluginAction?
    @State private var confirmation: PluginAction?
    @State private var failure: String?
    @State private var online = true
    @State private var grid = true
    @Environment(\.openURL) private var openURL

    private var home: PluginAction { PluginAction(plugin.manifest.pages.first?.id ?? "home") }
    private var canSend: Bool {
        guard let row = model.current, row.values["url"] != nil,
              model.workspace[row.id.feature]?.layout == .bookmarks else { return false }
        return plugin.grants.contains("record.read") && menu.contains { $0.action == "stash" }
    }

    private func command(_ id: String) -> PluginAction? { menu.first { $0.action == id } }
    private var tabs: [PluginAction] {
        ["overview", "stash", "stars", "read-later", "shared"].compactMap(command)
    }

    private var locked: Bool {
        guard let request else { return false }
        return !["overview", "shared", "stars", "stash", "read-later", "recent", "load-more", "resources", "spaces",
                 "detail", "cached", "search", "online-search"].contains(request.action)
    }

    private var switchingTab: Bool {
        guard let request, tabs.contains(request) else { return false }
        return request != location?.action
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !history.isEmpty || location?.page.preview.isEmpty == false {
                HStack(spacing: 8) {
                    RecallButton {
                        stop()
                        if let previous = history.popLast() {
                            query = previous.query
                            show(previous)
                        } else { run(home) }
                    } label: {
                        HStack {
                            Glyph("ArrowLeft", 14)
                            Text(L10n.text("返回") + (history.last.map { $0.page.folders.isEmpty ? $0.page.title : L10n.text("资源库") } ?? L10n.text("插件首页"))).lineLimit(1)
                        }
                    }.buttonStyle(FlatButton(.compact)).recallShortcut(.cancel)
                    Spacer()
                    if let page = location?.page {
                        ForEach(page.actions.filter { ["star", "later"].contains($0.action) }, id: \.self) { action in
                            RecallButton { choose(action) } label: {
                                RecallLabel(action.title, symbol: action.action == "star" ? "star" : "clock")
                            }.buttonStyle(Pill()).fixedSize()
                        }
                    }
                }.padding(.horizontal, metrics.inset).padding(.top, 10).disabled(locked)
            }
            if let failure, location?.page.submit?.action != "login" {
                HStack {
                    Text(failure).foregroundStyle(Palette.warning).textSelection(.enabled)
                    Spacer()
                    RecallButton(L10n.text("返回首页")) { run(home) }.buttonStyle(Pill())
                }.padding(12)
            }
            if let current = Binding($location) {
                content(current).disabled(locked)
            } else if request != nil {
                VStack(spacing: 0) {
                    if !tabs.isEmpty { collectionHeader }
                    RecallLoading(L10n.text("正在加载插件"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }.padding(.horizontal, metrics.inset)
            } else {
                Spacer()
                RecallButton(L10n.text("重新打开插件")) { run(home) }.buttonStyle(Pill())
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(lightbox != nil)
        .overlay {
            if let lightbox {
                PluginLightbox(images: images, host: host, plugin: plugin, selection: lightbox) {
                    self.lightbox = nil
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if slow, let request, !["recent", "load-more"].contains(request.action) {
                RecallButton { stop() } label: {
                    Text(L10n.text("停止")).padding(9).background(Palette.modal, in: Capsule())
                }.buttonStyle(FlatButton(.fitted)).padding(metrics.inset)
            }
        }
        .task(id: request) { [request] in
            guard request != nil else { return }
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { slow = true }
        }
        .onAppear {
            guard location == nil else { return }
            if let initial, let parent = model.pluginPages.dashboardParent(of: initial, revision: plugin.revision) {
                menu = parent.dashboardMenu
                history = [parent]
            }
            run(initial ?? home)
        }
        .task(id: request) { [request] in
            if let request, !Task.isCancelled { await perform(request) }
        }
        .recallConfirmation(L10n.text("确认操作"), isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { action in
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("确认")) { run(action) }
        } message: { action in
            Text(action.confirm ?? L10n.text("将表单中的内容发送至 %@？", "\(plugin.server)"))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if !metrics.narrow {
                Glyph("puzzlepiece.extension").foregroundStyle(Palette.muted)
                Text(L10n.text("插件")).foregroundStyle(Palette.muted)
                Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
            }
            RecallButton { run(home) } label: {
                HStack {
                    if let request, let location, !switchingTab, location.page.submit?.action != "login",
                       !["recent", "load-more"].contains(request.action),
                       !location.filters.contains(request), !location.page.folders.contains(request) {
                        RecallLoading(L10n.text("正在处理插件请求"))
                            .controlSize(.mini).frame(width: 17, height: 17)
                    } else {
                        Glyph.mark("square.stack.3d.up", 17)
                    }
                    Text(plugin.manifest.name).font(ContentFont.title).lineLimit(1).recallHelp(plugin.manifest.name)
                }
            }.buttonStyle(FlatButton(.quiet))
            Spacer(minLength: 4).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
            if let page = location?.page,
               let destination = plugin.webURL(page.webPath ?? page.preview["webPath"]) {
                RecallButton { openURL(destination) } label: {
                    if metrics.mainWidth < 580 {
                        Glyph("arrow.up.right.square", 14)
                    } else {
                        RecallLabel(L10n.text("在网页中打开"), symbol: "arrow.up.right.square").lineLimit(1)
                    }
                }.buttonStyle(Pill()).fixedSize().recallHelp(L10n.text("在网页中打开")).accessibilityLabel(L10n.text("在网页中打开"))
            }
            if let action = command("capture") {
                RecallButton { choose(action) } label: {
                    RecallLabel(action.title, symbol: "plus").lineLimit(1)
                }.buttonStyle(Pill()).frame(maxWidth: metrics.titleWidth, alignment: .trailing)
                    .recallHelp(action.title)
            }
            RecallMenu(L10n.text("更多")) {
                if canSend {
                    ForEach(plugin.manifest.actions) { action in
                        RecallButton(action.title) { run(PluginAction(action.id)) }
                    }
                }
                ForEach(menu.filter { !tabs.contains($0) && $0.action != "capture" }, id: \.self) { action in
                    RecallButton(action.title) { choose(action) }
                }
                Divider()
                RecallButton(L10n.text("插件设置…")) { model.sheet = .preferences(.plugins) }
            }.fixedSize()
        }
        .workspaceHeader(metrics).disabled(locked)
    }

    @ViewBuilder private func content(_ binding: Binding<Location>) -> some View {
        let current = binding.wrappedValue
        let page = current.page
        if let submit = page.submit, submit.action == "login" {
            PluginLogin(name: plugin.manifest.name, server: plugin.server, input: $input,
                        busy: request != nil, failure: failure,
                        settings: { model.sheet = .preferences(.plugins) }, signIn: { run(submit) })
        } else if ["overview", "shared", "stash", "stars", "read-later", "resources", "spaces", "cached",
            "online-search", "search"].contains(current.action.action), page.submit == nil {
            VStack(spacing: 0) {
                collectionHeader
                let width = metrics.mainWidth - metrics.inset * 2
                if switchingTab {
                    RecallLoading(L10n.text("正在加载资源"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PluginCollection(images: images, host: host, plugin: plugin, location: binding, grid: $grid,
                                     width: width, choose: choose, refresh: { run(current.action, refresh: true) },
                                     pending: request, stop: stop, expand: { lightbox = $0 })
                        .id(current.action)
                }
            }.padding(.horizontal, metrics.inset)
        } else if !page.preview.isEmpty {
            PluginResourceDetail(images: images, host: host, plugin: plugin, page: page, narrow: metrics.mainWidth < 750,
                                 choose: choose, expand: { lightbox = $0 })
                .padding(.horizontal, metrics.inset)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(page.title).font(ContentFont.section)
                    if let text = page.text {
                        Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let submit = page.submit {
                        Text(verbatim: plugin.server).font(ContentFont.caption).foregroundStyle(Palette.nav).textSelection(.enabled)
                        ForEach(page.fields) { field in formField(field) }
                        HStack {
                            Spacer()
                            RecallButton(submit.title) { choose(submit) }.buttonStyle(PrimaryButton())
                                .recallShortcut(.submit)
                                .disabled(page.fields.contains { $0.required && (input[$0.id] ?? "").isEmpty })
                        }
                    }
                    ForEach(Array(page.actions.enumerated()), id: \.offset) { _, action in
                        RecallButton { choose(action) } label: {
                            HStack {
                                Text(action.title).multilineTextAlignment(.leading)
                                Spacer()
                                Glyph("ChevronRight", 13)
                            }.padding(10)
                        }.buttonStyle(FlatButton(.fitted))
                    }
                    if page.submit == nil && page.actions.isEmpty {
                        RecallButton(L10n.text("返回首页")) { run(home) }.buttonStyle(Pill())
                    }
                }.frame(maxWidth: page.fields.isEmpty ? .infinity : 550, alignment: .leading)
                    .padding(metrics.inset)
            }.frame(maxWidth: .infinity)
        }
    }

    private var collectionHeader: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { tabBar.fixedSize(); Spacer(); search.frame(width: 215) }
                VStack(alignment: .leading) { tabBar; search }
            }.padding(.vertical, 10)
            Palette.divider.frame(height: 1)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(tabs, id: \.self) { item in
                let selected = (switchingTab ? request : location?.action)?.action == item.action
                RecallButton {
                    if item == location?.action {
                        if switchingTab { stop() }
                    } else {
                        query = ""
                        run(item)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if metrics.mainWidth > 820 {
                            let icons = ["overview": "square.grid.2x2", "stash": "bolt", "stars": "star",
                                         "read-later": "clock", "shared": "person.2"]
                            Glyph(icons[item.action] ?? "folder", 14)
                                .foregroundStyle(selected ? Palette.tones[2] : Palette.muted)
                        }
                        Text(item.title).lineLimit(1)
                    }
                    .padding(.horizontal, 8).frame(height: 34)
                    .overlay(alignment: .bottom) {
                        if selected { Palette.tones[2].frame(height: 2) }
                    }
                }.buttonStyle(FlatButton(.fitted)).foregroundStyle(selected ? Palette.ink : Palette.secondary)
            }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            RecallSelect(title: L10n.text("搜索范围"), selection: $online, options: [(true, L10n.text("在线")), (false, L10n.text("缓存"))],
                         compact: true).fixedSize()
            RecallSearchField(online ? L10n.text("搜索 ") + plugin.manifest.name : L10n.text("搜索缓存"), text: $query,
                              onClear: { run(home) })
                .onSubmit {
                    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !term.isEmpty, let action = command(online ? "online-search" : "search"),
                          let data = try? JSONEncoder().encode(["query": term]) else { return }
                    run(PluginAction(action.action, title: action.title, parameters: data))
                }
        }
    }

    private func formField(_ field: PluginPage.Input) -> some View {
        let value = Binding(get: { input[field.id] ?? "" }, set: { input[field.id] = $0 })
        return VStack(alignment: .leading, spacing: 5) {
            Text(field.label + (field.required ? "" : L10n.text(" · 选填"))).foregroundStyle(Palette.secondary)
            Group {
                if field.readOnly == true {
                    Text(verbatim: value.wrappedValue).textSelection(.enabled)
                } else if field.kind == "toggle" {
                    RecallToggle(field.label, isOn: Binding(
                        get: { value.wrappedValue == "1" },
                        set: { value.wrappedValue = $0 ? "1" : "0" }
                    )).labelsHidden()
                } else if field.kind == "secret" {
                    RecallSecureField(field.label, text: value)
                } else {
                    RecallTextField(field.label, text: value, axis: .vertical)
                        .lineLimit(field.kind == "multiline" ? 2...5 : 1...2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func choose(_ action: PluginAction) {
        if action.confirm != nil || ["save", "save-bookmark", "save-annotation"].contains(action.action) {
            confirmation = action
        } else if action.action == "detail", !action.preview.isEmpty, let current = location {
            // The selected card already has enough data to open immediately.
            remember(current)
            let page = PluginPage(title: action.title, text: nil, fields: [], submit: nil,
                                  actions: [], draft: nil, link: nil, preview: action.preview)
            show(Location(page: page, action: action, query: query))
            run(action)
        } else { run(action) }
    }

    private func remember(_ current: Location) {
        var previous = current
        if previous.recent == nil { previous.recentError = nil }
        history = Array(history.suffix(15)) + [previous]
    }

    private func stop() {
        request = nil
        slow = false
    }

    private func run(_ action: PluginAction, refresh: Bool = false) {
        guard request != action else { return }
        failure = nil
        slow = false
        if ["login", "logout", "clear-cache", "session", "save", "save-bookmark",
            "save-annotation", "star", "later"].contains(action.action) || refresh {
            model.pluginPages.clear()
        }
        if ["recent", "load-more"].contains(action.action) { location?.recentError = nil }
        let target: PluginAction
        if action.action == "resources", action == location?.filters.first,
           let parent = location?.folderAction {
            target = parent
        } else {
            target = action
        }
        if let cached = model.pluginPages.page(target, revision: plugin.revision) {
            request = nil
            navigate(cached)
            return
        }
        request = target
    }

    private func navigate(_ value: Location) {
        var next = value
        let action = next.action
        if action == location?.action, let current = location {
            next.order = current.order
            next.type = current.type
            next.position = current.position
        }
        if action.action == "spaces" {
            next.folder = next.page.title
            next.folderAction = action
        } else if action.action == "resources", let location {
            next.folder = location.folder
            next.folderAction = location.folderAction
            next.filters = location.filters
        }
        if tabs.contains(action) {
            history.removeAll()
        } else if let location, location.action != action,
                  action != location.folderAction,
                  !(location.filters.contains(action) && action.action == "resources"),
                  !["save", "save-bookmark", "save-annotation", "star", "later"].contains(action.action) {
            remember(location)
        }
        show(next)
    }

    private func show(_ next: Location) {
        input = Dictionary(uniqueKeysWithValues: next.page.fields.map { ($0.id, $0.value ?? "") })
        location = next
        failure = nil
    }

    private func perform(_ action: PluginAction) async {
        defer { if !Task.isCancelled && request == action { request = nil } }
        do {
            let source: PluginBookmark?
            if action.action == "send-bookmark", let current = model.current {
                source = try PluginBookmark(current, workspace: model.workspace)
            } else if action.action == "save-bookmark" { source = selectedBookmark }
            else { source = nil }
            let page = try await host.invoke(plugin, action: action,
                                             input: location?.page.submit == action ? input : [:], bookmark: source)
            try Task.checkCancellation()
            guard request == action else { return }
            // A list read may advance storage revision, invalidating draft actions in older details.
            if ["recent", "load-more", "spaces", "resources", "online-search", "stash", "stars", "read-later"].contains(action.action) {
                model.pluginPages.invalidateDetails()
            }
            if ["recent", "load-more"].contains(action.action) {
                guard var current = location, current.nextRecent == action || current.loadMore == action else { return }
                current.appendRecent(page, for: action)
                location = current
                model.pluginPages.store(current, revision: plugin.revision)
                return
            }
            if action.action == "copy", let text = page.text {
                model.notice = Workbench.copyText(text)
            } else if let draft = page.draft {
                preview(try model.workspace.pluginDraft(draft, context: model.current))
            } else if let link = page.link { openURL(link) }
            else {
                if ["star", "later"].contains(action.action), let current = location {
                    let detail = current.action
                    if detail.action == "detail" {
                        show(Location(page: page, action: detail))
                        run(detail)
                        return
                    }
                }
                if action.action == "save-annotation", let previous = history.last,
                   previous.action.action == "detail" {
                    _ = history.popLast()
                    model.notice = page.text
                    show(previous)
                    run(previous.action)
                    return
                }
                selectedBookmark = action.action == "send-bookmark" ? source : nil
                let next = Location(page: page, action: action, query: query, filters: page.filters)
                if [home.action, "login", "logout", "session", "clear-cache"].contains(action.action) {
                    history = []
                    query = ""
                    menu = page.actions
                    if ["logout", "login", "clear-cache"].contains(action.action) || page.submit != nil {
                        model.pluginPages.clear()
                        images = PluginImages()
                    }
                    if let start = command("overview") {
                        input = [:]
                        location = nil
                        run(start)
                    } else if action.action == "logout" {
                        location = nil
                        run(home)
                    } else { show(next) }
                    return
                }
                model.pluginPages.store(next, revision: plugin.revision)
                navigate(next)
            }
        } catch {
            guard !Task.isCancelled, request == action else { return }
            model.pluginPages.clear()
            if ["recent", "load-more"].contains(action.action) {
                location?.recentError = action.action == "load-more" ? L10n.text("下一页加载失败") : L10n.text("最近添加的资源加载失败")
            } else if ["save", "save-bookmark", "save-annotation", "star", "later"].contains(action.action),
               !(error is WorkspaceError) {
                failure = L10n.text("未收到保存结果，请先刷新核对。")
            } else {
                failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("调用失败，请检查服务地址和网络后重试。")
            }
        }
    }
}

extension InstalledPlugin {
    // The page may point only into the service selected by the user.
    func webURL(_ path: String?) -> URL? {
        guard let path, path.first == "/", !path.hasPrefix("//"),
              path.wholeMatch(of: /\/[a-zA-Z0-9\/_-]+(#[a-zA-Z0-9_-]+)?/) != nil,
              let origin = URL(string: server), origin.scheme?.lowercased() == "https",
              let result = URL(string: path, relativeTo: origin)?.absoluteURL,
              result.host == origin.host, result.port == origin.port else { return nil }
        return result
    }
}
