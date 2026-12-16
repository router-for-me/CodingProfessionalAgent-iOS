import SwiftUI

enum DeviceFilter: Hashable {
    case all
    case device(UUID)
}

// A conversation addressed through the desktop that hosts it.
struct ThreadTarget: Identifiable, Hashable {
    let clientId: UUID
    let sessionId: String

    var id: String {
        "\(clientId.uuidString)/\(sessionId)"
    }
}

// A project addressed through the desktop that hosts it.
struct ProjectTarget: Identifiable, Hashable {
    let clientId: UUID
    let projectId: String

    var id: String {
        "\(clientId.uuidString)/\(projectId)"
    }
}

// A conversation with its desktop, for lists that mix desktops.
private struct ClientThread: Identifiable {
    let client: DesktopClient
    let thread: RemoteSession

    var id: String {
        "\(client.id.uuidString)/\(thread.id)"
    }
}

// A Bot addressed through the desktop that hosts it.
struct BotTarget: Identifiable, Hashable {
    let clientId: UUID
    let botId: String

    var id: String {
        "\(clientId.uuidString)/\(botId)"
    }
}

// A Bot with its desktop, for lists that mix desktops.
private struct ClientBot: Identifiable {
    let client: DesktopClient
    let bot: RemoteBot

    var id: String {
        "\(client.id.uuidString)/\(bot.id)"
    }
}

private enum BotFormTarget: Identifiable, Equatable {
    case create(defaultClientId: UUID?)
    case edit(clientId: UUID, botId: String)

    var id: String {
        switch self {
        case .create(let clientId):
            "create-\(clientId?.uuidString ?? "any")"
        case .edit(let clientId, let botId):
            "edit-\(clientId.uuidString)/\(botId)"
        }
    }
}

struct HomeView: View {
    @Environment(Router.self) private var router
    @Environment(ConnectionStore.self) private var store
    @Environment(\.locale) private var locale
    @State private var filter: DeviceFilter = .all
    @State private var draft = ComposerDraft()
    // Speed chosen with the "/" menu for the thread started from the home composer.
    @State private var composerSpeed: SpeedMode?
    @State private var notice: String?
    @State private var showsSettings = false
    @State private var showsSearch = false
    @State private var editor: ConnectionEditorTarget?
    @State private var showsAddConnectionDialog = false
    @State private var showsTunnelSheet = false
    @State private var expandedGroups: Set<String> = []
    // Project groups folded by tapping their row, kept across launches (newline separated keys).
    @AppStorage("home.collapsedGroups") private var collapsedGroupsStorage = ""
    @State private var renameTarget: ThreadTarget?
    @State private var renameText = ""
    @State private var removalTarget: ProjectTarget?
    @State private var editingProject: ProjectTarget?
    @State private var worktreeTarget: ThreadTarget?
    @State private var botFormTarget: BotFormTarget?
    @State private var deletingBotTarget: BotTarget?
    // Thread opened once a sheet (search, worktree fork, or Bot creation) has been dismissed.
    @State private var pendingRoute: Route?
    @State private var errorMessage: String?
    @State private var navigationWidth: CGFloat = 0

    private let collapsedThreadLimit = 5
    private static let botsCollapseKey = "__cpa_bots_section__"

    private var clients: [DesktopClient] {
        store.enabledClients
    }

    private var visibleClients: [DesktopClient] {
        switch filter {
        case .all:
            clients
        case .device(let id):
            clients.filter { $0.id == id }
        }
    }

    // Desktop and project a thread started from the home composer goes to (as on the new thread screen).
    private var composerClient: DesktopClient? {
        visibleClients.first { $0.isConnected } ?? visibleClients.first
    }

    private var composerProjectPath: String? {
        guard let client = composerClient else { return nil }
        return (client.projects.first(where: \.pinned) ?? client.projects.first)?.primaryPath
    }

    private var composerSkills: [RemoteSkill] {
        composerClient?.skills(forProjectPath: composerProjectPath) ?? []
    }

    private var composerSkillTrigger: SkillTrigger {
        composerClient?.defaults.skillTrigger ?? .dollar
    }

    private var composerSkillsKey: String {
        "\(composerClient?.id.uuidString ?? "")|\(composerClient?.isConnected ?? false)|\(composerProjectPath ?? "")"
    }

    private var composerCommands: [SlashCommand] {
        guard let client = composerClient, client.isConnected else { return [] }
        // Same default model as the new thread screen, which opens on the pinned or first project.
        let model = client.preferredModel(projectId: (client.projects.first(where: \.pinned) ?? client.projects.first)?.id)
        let defaultSpeed: SpeedMode = client.defaults.speed == SpeedMode.fast.rawValue ? .fast : .standard
        let speed = composerSpeed ?? defaultSpeed
        var commands: [SlashCommand] = []
        if model?.supportsFast == true {
            commands.append(.fast(isOn: speed == .fast) {
                composerSpeed = speed == .fast ? .standard : .fast
                notice = composerSpeed == .fast ? L10n.Composer.fastModeEnabledNotice : L10n.Composer.fastModeDisabledNotice
            })
        }
        commands.append(.model(current: model?.label) {
            router.push(.newThread(NewThreadContext(
                connectionId: client.id,
                speed: composerSpeed,
                opensModelSettings: true
            )))
        })
        return commands
    }

    var body: some View {
        @Bindable var router = router
        let _ = locale

        NavigationStack(path: $router.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !clients.isEmpty {
                        filterBar
                            .padding(.bottom, 14)
                    }
                    content
                }
                .padding(.top, 13)
            }
            .refreshable {
                for client in visibleClients {
                    await client.resync()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !clients.isEmpty {
                    ComposerBar(
                        draft: $draft,
                        placeholder: L10n.Composer.askPlaceholder,
                        commands: composerCommands,
                        skills: composerSkills,
                        skillTrigger: composerSkillTrigger,
                        onRefreshSkills: {
                            composerClient?.refreshSkillSettings()
                        },
                        onSubmit: startThreadFromComposer
                    )
                        .padding(.horizontal, 38)
                        .padding(.bottom, 4)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .thread(let connectionId, let sessionId):
                    ThreadView(connectionId: connectionId, sessionId: sessionId)
                case .newThread(let context):
                    NewThreadView(context: context)
                case .subAgent(let connectionId, let parentSessionId, let agentId, let sessionId):
                    SubAgentView(connectionId: connectionId, parentSessionId: parentSessionId, agentId: agentId, sessionId: sessionId)
                }
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showsSearch, onDismiss: openPendingRoute) {
                ChatSearchView(clients: clients) { route in
                    pendingRoute = route
                }
            }
            .sheet(item: $editor) { target in
                ConnectionEditorSheet(target: target)
            }
            .sheet(isPresented: $showsTunnelSheet) {
                TunnelConnectionSheet()
            }
            .confirmationDialog(L10n.Connection.addDialogTitle, isPresented: $showsAddConnectionDialog, titleVisibility: .visible) {
                Button(L10n.Connection.addDirect) {
                    editor = .add
                }
                Button(L10n.Connection.addTunnel) {
                    showsTunnelSheet = true
                }
                Button(L10n.Common.cancel, role: .cancel) {}
            }
            .sheet(item: $editingProject) { target in
                if let client = store.client(for: target.clientId), let project = client.project(id: target.projectId) {
                    ProjectEditSheet(client: client, project: project)
                }
            }
            .sheet(item: $worktreeTarget, onDismiss: openPendingRoute) { target in
                if let client = store.client(for: target.clientId), let thread = client.session(id: target.sessionId) {
                    WorktreeForkSheet(client: client, session: thread) { newId in
                        // Only the sheet still on screen may open its copy once it closes.
                        guard worktreeTarget == target else { return }
                        pendingRoute = .thread(connectionId: client.id, sessionId: newId)
                        worktreeTarget = nil
                    }
                }
            }
            .sheet(item: $botFormTarget, onDismiss: openPendingRoute) { target in
                switch target {
                case .create(let defaultClientId):
                    let navRevision = router.externalNavigationRevision
                    BotFormSheet(mode: .create(
                        clients: botCapableClients,
                        defaultClientId: defaultClientId
                    ) { clientId, sessionId in
                        // Only navigate to the newly created Bot if this sheet is still active
                        // and no external navigation (e.g. notification tap) superseded it.
                        guard botFormTarget == target,
                              router.externalNavigationRevision == navRevision,
                              router.path.isEmpty
                        else { return }
                        pendingRoute = .thread(connectionId: clientId, sessionId: sessionId)
                        botFormTarget = nil
                    })
                case .edit(let clientId, let botId):
                    if let client = store.client(for: clientId), let bot = client.bot(id: botId) {
                        BotFormSheet(mode: .edit(client: client, bot: bot))
                    }
                }
            }
            .alert(L10n.Bot.deleteTitle, isPresented: isPresented($deletingBotTarget), presenting: deletingBotTarget) { target in
                Button(L10n.Common.cancel, role: .cancel) {}
                Button(L10n.Bot.deleteConfirm, role: .destructive) {
                    deleteBot(target)
                }
            } message: { target in
                let botName = store.client(for: target.clientId)?.bot(id: target.botId)?.name ?? ""
                Text(L10n.Bot.deleteDescription(botName))
            }
            .alert(L10n.Home.renameChat, isPresented: isPresented($renameTarget), presenting: renameTarget) { target in
                TextField(L10n.Common.title, text: $renameText)
                Button(L10n.Common.cancel, role: .cancel) {}
                Button(L10n.Common.save) {
                    rename(target)
                }
            }
            .alert(removalTitle, isPresented: isPresented($removalTarget), presenting: removalTarget) { target in
                Button(L10n.Common.cancel, role: .cancel) {}
                Button(L10n.Project.remove, role: .destructive) {
                    removeProject(target)
                }
            } message: { _ in
                Text(L10n.Project.removeConfirmMessage)
            }
            .alert(L10n.Common.actionFailed, isPresented: isPresented($errorMessage)) {
                Button(L10n.Common.ok, role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onChange(of: clients.map(\.id)) { _, ids in
                if case .device(let id) = filter, !ids.contains(id) {
                    filter = .all
                }
            }
            .onChange(of: router.externalNavigationRevision) { _, _ in
                pendingRoute = nil
                showsSettings = false
                showsSearch = false
                editor = nil
                showsTunnelSheet = false
                showsAddConnectionDialog = false
                editingProject = nil
                worktreeTarget = nil
                botFormTarget = nil
                deletingBotTarget = nil
                renameTarget = nil
                removalTarget = nil
                errorMessage = nil
            }
            .task(id: composerSkillsKey) {
                await composerClient?.loadSkills(projectPath: composerProjectPath)
            }
            .transientNotice($notice)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            navigationWidth = width
        }
        .environment(\.navigationWidth, navigationWidth)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showsSettings = true
            } label: {
                // Template vector asset: tinted like an SF Symbol in every appearance.
                Image("MenuIcon")
            }
            .accessibilityLabel(L10n.Home.settingsAccessibility)
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button {
                pendingRoute = nil
                showsSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel(L10n.Home.searchChatsAccessibility)
            .disabled(clients.isEmpty)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.connections.isEmpty {
            EmptyStateView(
                systemImage: "display",
                title: L10n.Home.emptyNoDesktopTitle,
                message: L10n.Home.emptyNoDesktopMessage,
                actionTitle: L10n.Home.emptyNoDesktopAction
            ) {
                showsAddConnectionDialog = true
            }
        } else if clients.isEmpty {
            EmptyStateView(
                systemImage: "bolt.horizontal.circle",
                title: L10n.Home.emptyAllDisconnectedTitle,
                message: L10n.Home.emptyAllDisconnectedMessage,
                actionTitle: L10n.Home.emptyAllDisconnectedAction
            ) {
                showsSettings = true
            }
        } else {
            if !botCapableClients.isEmpty {
                botSection
            }

            // Pinned conversations leave their projects for a section of their own, as on the desktop.
            let pinned = pinnedThreads
            if !pinned.isEmpty {
                sectionTitle(L10n.Home.pinnedSection)
                ForEach(pinned) { item in
                    threadRow(
                        client: item.client,
                        thread: item.thread,
                        detail: showsDevice ? item.client.connection.displayName : nil,
                        leading: 0
                    )
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 5)
            }

            sectionTitle(L10n.Home.projectsSection)

            ForEach(visibleClients) { client in
                clientContent(client)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            .frame(height: 48)
            .padding(.horizontal, 20)
    }

    private var showsDevice: Bool {
        filter == .all && visibleClients.count > 1
    }

    private var botCapableClients: [DesktopClient] {
        visibleClients.filter { $0.isConnected && $0.isBotSectionVisible }
    }

    private var visibleBots: [ClientBot] {
        botCapableClients
            .flatMap { client in
                client.bots.map { ClientBot(client: client, bot: $0) }
            }
            .sorted { lhs, rhs in
                if lhs.bot.createdAt != rhs.bot.createdAt {
                    return lhs.bot.createdAt > rhs.bot.createdAt
                }
                return lhs.bot.id < rhs.bot.id
            }
    }

    @ViewBuilder
    private var botSection: some View {
        let isCollapsed = collapsedGroups.contains(Self.botsCollapseKey)
        let bots = visibleBots
        let defaultClientId: UUID? = {
            if case .device(let id) = filter {
                return id
            }
            return botCapableClients.first?.id
        }()

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy) {
                        toggleCollapsed(Self.botsCollapseKey)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(L10n.Bot.sidebarTitle)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                        if !bots.isEmpty {
                            Text("\(bots.count)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Theme.chipBackground, in: Capsule())
                        }
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isCollapsed ? L10n.Home.collapsed : L10n.Home.expanded)

                Button {
                    pendingRoute = nil
                    botFormTarget = .create(defaultClientId: defaultClientId)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -10)
                .accessibilityLabel(L10n.Bot.createAction)
            }
            .frame(height: 48)
            .padding(.horizontal, 20)

            if !isCollapsed {
                if bots.isEmpty {
                    Button {
                        pendingRoute = nil
                        botFormTarget = .create(defaultClientId: defaultClientId)
                    } label: {
                        Text(L10n.Bot.emptyCta)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                    .foregroundStyle(Color(.separator))
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                } else {
                    ForEach(bots) { item in
                        botRow(
                            client: item.client,
                            bot: item.bot,
                            detail: showsDevice ? item.client.connection.displayName : nil
                        )
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func botRow(client: DesktopClient, bot: RemoteBot, detail: String?) -> some View {
        let session = client.session(id: bot.sessionId)
        let unread = session?.unread ?? .read
        let isUnread = unread != .read
        let statusAccessibility: String? = {
            if bot.isPausedByFailure {
                return L10n.Bot.statusPausedFailure
            }
            if bot.isPaused {
                return L10n.Bot.statusPaused
            }
            return nil
        }()
        let accessibilityLabel = [
            bot.name,
            detail,
            statusAccessibility,
            isUnread ? (unread == .error ? L10n.Home.unreadError : L10n.Home.unread) : nil,
        ]
        .compactMap { $0 }
        .joined(separator: L10n.Home.accessibilityListSeparator)

        return HStack(spacing: 10) {
            if bot.isPausedByFailure {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.orange)
                    .frame(width: 20)
            } else if bot.isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
            }
            Text(bot.name)
                .font(.system(size: 17))
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isUnread {
                Circle()
                    .fill(unread == .error ? Color.red : Color.blue)
                    .frame(width: 8, height: 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .padding(.horizontal, 20)
        .rowMenu(accessibilityLabel) {
            router.push(.thread(connectionId: client.id, sessionId: bot.sessionId))
        } menu: {
            botMenu(client: client, bot: bot)
        }
    }

    @ViewBuilder
    private func botMenu(client: DesktopClient, bot: RemoteBot) -> some View {
        Button(
            bot.isPaused ? L10n.Bot.resume : L10n.Bot.pause,
            systemImage: bot.isPaused ? "play.circle" : "pause.circle"
        ) {
            perform {
                if bot.isPaused {
                    _ = try await client.resumeBot(id: bot.id)
                } else {
                    _ = try await client.pauseBot(id: bot.id)
                }
            }
        }
        Button(L10n.Bot.edit, systemImage: "pencil") {
            botFormTarget = .edit(clientId: client.id, botId: bot.id)
        }
        Section {
            Button(L10n.Bot.delete, systemImage: "trash", role: .destructive) {
                deletingBotTarget = BotTarget(clientId: client.id, botId: bot.id)
            }
        }
    }

    private var pinnedThreads: [ClientThread] {
        visibleClients
            .flatMap { client in
                client.sessions
                    .filter { $0.isVisibleInList && $0.pinned }
                    .map { ClientThread(client: client, thread: $0) }
            }
            .sorted { $0.thread.updatedAt > $1.thread.updatedAt }
    }

    @ViewBuilder
    private func clientContent(_ client: DesktopClient) -> some View {
        if !client.isConnected {
            ClientStatusRow(client: client)
        } else if !client.hasSynced && client.projects.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text(L10n.Home.syncing(client.connection.displayName))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 15))
            .frame(height: 48)
            .padding(.horizontal, 20)
        }

        ForEach(sortedProjects(of: client)) { project in
            projectSection(
                client: client,
                project: project,
                threads: threads(of: client, projectId: project.id),
                showsDevice: showsDevice
            )
        }

        let orphans = orphanThreads(of: client)
        if !orphans.isEmpty {
            projectSection(client: client, project: nil, threads: orphans, showsDevice: showsDevice)
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: L10n.Home.filterAll, isSelected: filter == .all) {
                    filter = .all
                }
                ForEach(clients) { client in
                    FilterChip(
                        title: client.connection.displayName,
                        systemImage: client.connection.icon.systemImage,
                        dotColor: statusColor(client.state),
                        isSelected: filter == .device(client.id)
                    ) {
                        filter = .device(client.id)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func projectSection(
        client: DesktopClient,
        project: RemoteProject?,
        threads: [RemoteSession],
        showsDevice: Bool
    ) -> some View {
        let groupKey = "\(client.id.uuidString)/\(project?.id ?? "-")"
        let isCollapsed = collapsedGroups.contains(groupKey)
        let isExpanded = expandedGroups.contains(groupKey)
        let attentionCount = threads.filter { client.isRunning($0.id) || $0.isUnread }.count
        let visibleLimit = max(collapsedThreadLimit, attentionCount)
        let shownThreads = isExpanded ? threads : Array(threads.prefix(visibleLimit))

        let title = project?.name ?? L10n.Home.chatsTitle
        // Tapping the project row folds its conversations, like the desktop sidebar.
        let toggle = {
            withAnimation(.snappy) {
                toggleCollapsed(groupKey)
            }
        }
        let header = HStack(spacing: 14) {
            Image(systemName: project == nil ? "bubble.left.and.bubble.right" : "folder")
                .font(.system(size: 18))
                .frame(width: 22)
            Text(title)
                .font(.system(size: 17))
                .lineLimit(1)
            if showsDevice {
                Text(client.connection.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .frame(maxHeight: .infinity)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                header
                    .rowMenu(
                        showsDevice ? "\(title)\(L10n.Home.accessibilityListSeparator)\(client.connection.displayName)" : title,
                        value: isCollapsed ? L10n.Home.collapsed : L10n.Home.expanded,
                        action: toggle
                    ) {
                        if let project {
                            projectMenu(client: client, project: project)
                        } else {
                            uncategorizedMenu(client: client)
                        }
                    }

                Button {
                    router.push(.newThread(NewThreadContext(connectionId: client.id, projectId: project?.id)))
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
            }
            .frame(height: 52)

            if !isCollapsed {
                ForEach(shownThreads) { thread in
                    threadRow(client: client, thread: thread, detail: nil, leading: 36)
                }
            }

            if !isCollapsed, threads.count > visibleLimit {
                Button {
                    withAnimation(.snappy) {
                        if isExpanded {
                            expandedGroups.remove(groupKey)
                        } else {
                            expandedGroups.insert(groupKey)
                        }
                    }
                } label: {
                    Text(isExpanded ? L10n.Home.showLess : L10n.Home.showAll(threads.count))
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.leading, 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 5)
    }

    private func threadRow(client: DesktopClient, thread: RemoteSession, detail: String?, leading: CGFloat) -> some View {
        let title = thread.title.isEmpty ? L10n.Home.newChat : thread.title
        let accessibilityLabel = [
            title,
            detail,
            client.isRunning(thread.id) ? L10n.Home.running : nil,
            thread.isUnread ? (thread.unread == .error ? L10n.Home.unreadError : L10n.Home.unread) : nil,
        ]
        .compactMap { $0 }
        .joined(separator: L10n.Home.accessibilityListSeparator)
        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 17))
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if client.isRunning(thread.id) {
                ProgressView()
                    .controlSize(.small)
            }
            if thread.isUnread {
                Circle()
                    .fill(thread.unread == .error ? Color.red : Color.blue)
                    .frame(width: 8, height: 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .padding(.leading, leading)
        .rowMenu(accessibilityLabel) {
            router.push(.thread(connectionId: client.id, sessionId: thread.id))
        } menu: {
            threadMenu(client: client, thread: thread)
        }
    }

    // Long-press menu of a project row (desktop project context menu).
    @ViewBuilder
    private func projectMenu(client: DesktopClient, project: RemoteProject) -> some View {
        let target = ProjectTarget(clientId: client.id, projectId: project.id)
        let hasActiveSessions = !client.activeGroupSessions(projectId: project.id).isEmpty
        Button(project.pinned ? L10n.Project.unpin : L10n.Project.pin, systemImage: project.pinned ? "pin.slash" : "pin") {
            perform {
                try await client.setProjectPinned(id: project.id, pinned: !project.pinned)
            }
        }
        Button(L10n.Project.archiveAllCompleted, systemImage: "archivebox") {
            archiveAllCompleted(client: client, projectId: project.id)
        }
        .disabled(!hasActiveSessions)
        Button(L10n.Project.edit, systemImage: "gearshape") {
            editingProject = target
        }
        Button(L10n.Project.remove, systemImage: "xmark", role: .destructive) {
            removalTarget = target
        }
    }

    // Long-press menu of the uncategorized group (mirrors desktop `SidebarSessionList`).
    @ViewBuilder
    private func uncategorizedMenu(client: DesktopClient) -> some View {
        let hasActiveSessions = !client.activeGroupSessions(projectId: nil).isEmpty
        Button(L10n.Project.archiveAllCompleted, systemImage: "archivebox") {
            archiveAllCompleted(client: client, projectId: nil)
        }
        .disabled(!hasActiveSessions)
    }

    // Long-press menu of a conversation row (desktop conversation context menu).
    @ViewBuilder
    private func threadMenu(client: DesktopClient, thread: RemoteSession) -> some View {
        let project = client.project(id: thread.projectId)
        let projectPath = project?.primaryPath
        let target = ThreadTarget(clientId: client.id, sessionId: thread.id)
        Section {
            Button(thread.pinned ? L10n.Home.unpin : L10n.Home.pinChat, systemImage: thread.pinned ? "pin.slash" : "pin") {
                perform {
                    try await client.setSessionPinned(id: thread.id, pinned: !thread.pinned)
                }
            }
            Menu(L10n.Home.moveToProject, systemImage: "folder") {
                moveButton(L10n.Home.noProject, projectId: nil, client: client, thread: thread)
                ForEach(sortedProjects(of: client)) { candidate in
                    moveButton(candidate.name, projectId: candidate.id, client: client, thread: thread)
                }
            }
            if project != nil {
                Button(L10n.Home.removeFromProject, systemImage: "folder.badge.minus") {
                    perform {
                        try await client.moveSession(id: thread.id, toProject: nil)
                    }
                }
            }
            Button(L10n.Home.renameChat, systemImage: "pencil") {
                renameText = thread.title
                renameTarget = target
            }
            Button(thread.isUnread ? L10n.Home.markRead : L10n.Home.markUnread, systemImage: thread.isUnread ? "envelope.open" : "envelope.badge") {
                perform {
                    try await client.setSessionUnread(id: thread.id, unread: !thread.isUnread)
                }
            }
            Button(L10n.Home.archiveChat, systemImage: "archivebox", role: .destructive) {
                perform {
                    try await client.archiveSession(id: thread.id)
                }
            }
        }
        Section {
            Button(L10n.Home.copyWorkingDirectory, systemImage: "doc.on.doc") {
                copy(projectPath)
            }
            .disabled(projectPath == nil)
            Button(L10n.Home.copySessionId, systemImage: "number") {
                copy(thread.id)
            }
            Button(L10n.Home.copyDeepLink, systemImage: "link") {
                copy(client.deepLink(sessionId: thread.id))
            }
            .disabled(client.deepLink(sessionId: thread.id) == nil)
        }
        Section {
            Button(L10n.Home.continueInNewChat, systemImage: "plus.bubble") {
                perform(failure: L10n.Home.forkFailed) {
                    let newId = try await client.forkSession(id: thread.id)
                    router.push(.thread(connectionId: client.id, sessionId: newId))
                }
            }
            Button(L10n.Home.continueInNewWorktree, systemImage: "arrow.triangle.branch") {
                worktreeTarget = target
            }
        }
    }

    private func moveButton(_ title: String, projectId: String?, client: DesktopClient, thread: RemoteSession) -> some View {
        Button {
            guard thread.projectId != projectId else { return }
            perform {
                try await client.moveSession(id: thread.id, toProject: projectId)
            }
        } label: {
            if thread.projectId == projectId {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    // MARK: - Actions

    private var collapsedGroups: Set<String> {
        Set(collapsedGroupsStorage.split(separator: "\n").map(String.init))
    }

    private func toggleCollapsed(_ groupKey: String) {
        var groups = collapsedGroups
        if groups.contains(groupKey) {
            groups.remove(groupKey)
        } else {
            groups.insert(groupKey)
            // Folding resets "show all", as the desktop resets its page size.
            expandedGroups.remove(groupKey)
        }
        collapsedGroupsStorage = groups.sorted().joined(separator: "\n")
    }

    private func perform(failure: String? = nil, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                let message = error.localizedDescription
                errorMessage = failure.map { L10n.Common.errorWithDetail($0, message) } ?? message
            }
        }
    }

    private func copy(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        UIPasteboard.general.string = text
        notice = L10n.Common.copiedToClipboard
    }

    private func rename(_ target: ThreadTarget) {
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let client = store.client(for: target.clientId) else { return }
        guard client.session(id: target.sessionId)?.title != title else { return }
        perform {
            try await client.renameSession(id: target.sessionId, title: title)
        }
    }

    private var removalTitle: String {
        guard let target = removalTarget,
              let project = store.client(for: target.clientId)?.project(id: target.projectId)
        else {
            return L10n.Project.removeConfirmGeneric
        }
        return L10n.Project.removeConfirmNamed(project.name)
    }

    private func removeProject(_ target: ProjectTarget) {
        guard let client = store.client(for: target.clientId) else { return }
        perform(failure: L10n.Project.removeFailed) {
            try await client.removeProject(id: target.projectId)
        }
    }

    private func archiveAllCompleted(client: DesktopClient, projectId: String?) {
        Task {
            let result = await client.archiveAllCompletedSessions(projectId: projectId)
            if result.succeededIds.isEmpty {
                notice = projectId != nil
                    ? L10n.Project.archiveAllCompletedNone
                    : L10n.Project.archiveAllCompletedNoneUncategorized
            } else {
                notice = L10n.Project.archiveAllCompletedSuccess(result.succeededIds.count)
            }
        }
    }

    private func deleteBot(_ target: BotTarget) {
        guard let client = store.client(for: target.clientId) else { return }
        perform {
            try await client.deleteBot(id: target.botId)
        }
    }

    private func openPendingRoute() {
        guard let route = pendingRoute else { return }
        pendingRoute = nil
        router.push(route)
    }

    // Presents an alert or sheet while the optional value is set.
    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // Pinned projects first, like the desktop sidebar.
    private func sortedProjects(of client: DesktopClient) -> [RemoteProject] {
        client.projects.filter(\.pinned) + client.projects.filter { !$0.pinned }
    }

    // Pinned conversations are listed in their own section instead of under their project.
    private func threads(of client: DesktopClient, projectId: String) -> [RemoteSession] {
        sortThreads(client.sessions.filter { $0.isVisibleInList && !$0.pinned && $0.projectId == projectId }, of: client)
    }

    // Conversations without a (known) project.
    private func orphanThreads(of client: DesktopClient) -> [RemoteSession] {
        let projectIds = Set(client.projects.map(\.id))
        return sortThreads(client.sessions.filter { session in
            guard session.isVisibleInList, !session.pinned else { return false }
            guard let projectId = session.projectId else { return true }
            return !projectIds.contains(projectId)
        }, of: client)
    }

    // Running tasks stay pinned at the top of their project, followed by unviewed completed tasks, then read tasks.
    private func sortThreads(_ sessions: [RemoteSession], of client: DesktopClient) -> [RemoteSession] {
        sessions.sorted { lhs, rhs in
            let leftRank = threadPriorityRank(lhs, of: client)
            let rightRank = threadPriorityRank(rhs, of: client)
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }

    private func threadPriorityRank(_ session: RemoteSession, of client: DesktopClient) -> Int {
        if client.isRunning(session.id) {
            return 0
        }
        if session.isUnread {
            return 1
        }
        return 2
    }

    private func startThreadFromComposer() {
        let payload = draft.payload(knownSkills: composerSkills, trigger: composerSkillTrigger)
        guard !payload.text.isEmpty else { return }
        draft = ComposerDraft()
        router.push(.newThread(NewThreadContext(
            connectionId: composerClient?.id,
            prompt: payload.text,
            skillReferences: payload.references,
            speed: composerSpeed
        )))
    }
}

func statusColor(_ state: ConnectionState) -> Color {
    switch state {
    case .connected: Theme.online
    case .connecting: .orange
    case .failed: .red
    case .disconnected: Color(.systemGray3)
    }
}

// Shown in place of a desktop's projects while it is not connected.
private struct ClientStatusRow: View {
    @Environment(\.locale) private var locale
    let client: DesktopClient

    var body: some View {
        let _ = locale
        HStack(spacing: 10) {
            switch client.state {
            case .connecting:
                ProgressView()
                    .controlSize(.small)
                Text(L10n.Home.clientConnecting(client.connection.displayName))
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(L10n.Common.errorWithDetail(client.connection.displayName, message))
                    .lineLimit(2)
                Spacer()
                Button(L10n.Common.retry) {
                    client.wake()
                }
                .font(.system(size: 15, weight: .medium))
            case .connected, .disconnected:
                Text(L10n.Home.clientNotConnected(client.connection.displayName))
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
    }
}

private struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.secondary, Color.clear)
            Text(title)
                .font(.system(size: 20, weight: .semibold))
            Text(message)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                .padding(.top, 6)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
        .padding(.top, 140)
    }
}

// Workspace filter capsule shown under the navigation bar.
private struct FilterChip: View {
    let title: String
    var systemImage: String?
    var dotColor: Color?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                if let systemImage {
                    // Palette with a clear secondary layer keeps device icons as outlines.
                    Image(systemName: systemImage)
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary, Color.clear)
                }
                Text(title)
                    .font(.system(size: 17))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .primary : .secondary)
            .padding(.horizontal, 16)
            .frame(height: 43)
            .background(isSelected ? Theme.chipBackground : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// Tapping runs `action`; long-pressing shows `menu` next to the row. Unlike a context menu,
// nothing is lifted and moved to make room for the menu: the menu grows out of a clear
// overlay (hidden while open), so the row itself stays visible in place.
private struct RowMenu<MenuItems: View>: ViewModifier {
    let label: String
    let value: String
    let action: () -> Void
    let menu: MenuItems
    // Bumped by each recognized long press, for the menu haptic.
    @State private var longPressCount = 0

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(true)
            .overlay {
                Menu {
                    menu
                } label: {
                    Color.clear
                        .contentShape(Rectangle())
                } primaryAction: {
                    action()
                }
                .menuOrder(.fixed)
                .accessibilityLabel(label)
                .accessibilityValue(value)
            }
            // The menu plays no haptic of its own and reports no opening, so this approximates it:
            // with the default Haptic Touch duration the menu opens for presses held about 0.4 s
            // (measured), shorter presses being taps. A slower accessibility setting may make the
            // haptic come before the menu.
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                longPressCount += 1
            })
            .sensoryFeedback(.impact(weight: .medium), trigger: longPressCount)
    }
}

private extension View {
    func rowMenu<MenuItems: View>(
        _ label: String,
        value: String = "",
        action: @escaping () -> Void,
        @ViewBuilder menu: () -> MenuItems
    ) -> some View {
        modifier(RowMenu(label: label, value: value, action: action, menu: menu()))
    }
}

#Preview {
    HomeView()
        .environment(Router())
        .environment(ConnectionStore())
}
