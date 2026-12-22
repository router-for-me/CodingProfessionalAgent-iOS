import SwiftUI

// Creates or edits an autonomous Bot hosted on a connected desktop (mirrors desktop `BotFormModal`).
struct BotFormSheet: View {
    enum Mode {
        case create(clients: [DesktopClient], defaultClientId: UUID?, onCreated: (UUID, String) -> Void)
        case edit(client: DesktopClient, bot: RemoteBot)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let mode: Mode

    private let originalModelId: String?
    private let originalReasoningEffort: String?

    @State private var selectedClientId: UUID?
    @State private var name = ""
    @State private var modelId = ""
    @State private var reasoningEffort = ""
    @State private var hasEditedReasoning = false
    @State private var systemPrompt = ""
    @State private var isSubmitting = false
    @State private var errorText: String?

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .create(let clients, let defaultClientId, _):
            self.originalModelId = nil
            self.originalReasoningEffort = nil
            let initialClient = clients.first { $0.id == defaultClientId } ?? clients.first
            _selectedClientId = State(initialValue: initialClient?.id)
            if let initialClient {
                let defaultModel = Self.defaultModelId(for: initialClient)
                _modelId = State(initialValue: defaultModel)
                _reasoningEffort = State(initialValue: Self.defaultReasoning(for: initialClient, modelId: defaultModel))
            }
        case .edit(let client, let bot):
            self.originalModelId = bot.modelId
            self.originalReasoningEffort = bot.reasoningEffort
            _selectedClientId = State(initialValue: client.id)
            _name = State(initialValue: bot.name)
            _modelId = State(initialValue: bot.modelId)
            _reasoningEffort = State(initialValue: bot.reasoningEffort ?? "")
            _systemPrompt = State(initialValue: bot.systemPrompt)
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var availableClients: [DesktopClient] {
        switch mode {
        case .create(let clients, _, _):
            clients
        case .edit(let client, _):
            [client]
        }
    }

    // Never silently fall back to another desktop if the user's selected desktop disconnects
    // or disables Bots, so the system prompt cannot be submitted to the wrong computer.
    private var activeClient: DesktopClient? {
        switch mode {
        case .create(let clients, _, _):
            clients.first { $0.id == selectedClientId }
        case .edit(let client, _):
            client
        }
    }

    private var isSelectedDesktopUnavailable: Bool {
        guard !isEditing else { return false }
        guard let activeClient else { return true }
        return !activeClient.isConnected || !activeClient.isBotSectionVisible
    }

    private var modelOptions: [(id: String, label: String)] {
        guard let client = activeClient else { return [] }
        var options = client.availableModels.map { (id: $0.id, label: $0.label) }
        if !modelId.isEmpty, !options.contains(where: { $0.id == modelId }) {
            options.insert((id: modelId, label: client.model(id: modelId)?.label ?? modelId), at: 0)
        }
        return options
    }

    private var reasoningOptions: [ReasoningChoice] {
        guard let client = activeClient else { return [] }
        return client.reasoningChoices(for: client.model(id: modelId), forBot: true)
    }

    private var defaultReasoning: String {
        guard let client = activeClient else { return "" }
        return Self.defaultReasoning(for: client, modelId: modelId)
    }

    private var showsRevokedPersistent: Bool {
        isEditing && modelId == originalModelId && reasoningEffort == "persistent"
            && activeClient?.model(id: modelId) != nil && !reasoningOptions.contains { $0.id == "persistent" }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedModelId: String {
        modelId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        guard !isSubmitting, !trimmedName.isEmpty, !trimmedModelId.isEmpty else { return false }
        guard let client = activeClient, client.isConnected else { return false }
        return isEditing ? client.supportsBots : client.isBotSectionVisible
    }

    var body: some View {
        let _ = locale
        NavigationStack {
            Form {
                if !isEditing && (availableClients.count > 1 || isSelectedDesktopUnavailable) {
                    Section(L10n.Bot.desktopLabel) {
                        Picker(L10n.Bot.desktopLabel, selection: Binding(
                            get: { activeClient?.id },
                            set: { newId in
                                selectedClientId = newId
                                errorText = nil
                                if let client = availableClients.first(where: { $0.id == newId }) {
                                    let defaultModel = Self.defaultModelId(for: client)
                                    modelId = defaultModel
                                    reasoningEffort = Self.defaultReasoning(for: client, modelId: defaultModel)
                                }
                            }
                        )) {
                            if activeClient == nil {
                                Text(L10n.Bot.serviceUnavailable).tag(Optional<UUID>.none)
                            }
                            ForEach(availableClients) { client in
                                Text(client.connection.displayName).tag(Optional(client.id))
                            }
                        }
                        if isSelectedDesktopUnavailable {
                            Text(L10n.Bot.serviceUnavailable)
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section(L10n.Bot.nameLabel) {
                    TextField(L10n.Bot.namePlaceholder, text: $name)
                        .textInputAutocapitalization(.sentences)
                }

                Section {
                    Picker(L10n.Bot.modelLabel, selection: $modelId) {
                        if modelOptions.isEmpty {
                            Text(L10n.Common.defaultModel).tag("")
                        } else {
                            ForEach(modelOptions, id: \.id) { option in
                                Text(option.label).tag(option.id)
                            }
                        }
                    }
                    .disabled(modelOptions.isEmpty)

                    if !reasoningOptions.isEmpty || showsRevokedPersistent {
                        Picker(L10n.Bot.reasoningLabel, selection: Binding(
                            get: {
                                if showsRevokedPersistent { return reasoningEffort }
                                if reasoningEffort.isEmpty && isEditing {
                                    return ""
                                }
                                return reasoningOptions.contains(where: { $0.id == reasoningEffort })
                                    ? reasoningEffort
                                    : defaultReasoning
                            },
                            set: { next in
                                reasoningEffort = next
                                hasEditedReasoning = true
                            }
                        )) {
                            if showsRevokedPersistent {
                                Text(L10n.Model.reasoningPersistent).tag("persistent")
                            }
                            if isEditing && (reasoningEffort.isEmpty || reasoningOptions.isEmpty) {
                                Text(L10n.Common.default).tag("")
                            }
                            ForEach(reasoningOptions) { option in
                                Text(option.title).tag(option.id)
                            }
                        }
                        if showsRevokedPersistent {
                            Text(L10n.Bot.persistentUnavailable)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section(L10n.Bot.systemPromptLabel) {
                    ZStack(alignment: .topLeading) {
                        if systemPrompt.isEmpty {
                            Text(L10n.Bot.systemPromptPlaceholder)
                                .font(.system(size: 16))
                                .foregroundStyle(Color(.placeholderText))
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $systemPrompt)
                            .font(.system(size: 16))
                            .frame(minHeight: 150)
                    }
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.system(size: 14))
                            .foregroundStyle(.red)
                    }
                }
            }
            .font(.system(size: 17))
            .disabled(isSubmitting)
            .navigationTitle(isEditing ? L10n.Bot.editTitle : L10n.Bot.createTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) {
                        dismiss()
                    }
                    .tint(Color.primary)
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        submit()
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text(isEditing ? L10n.Bot.saveButton : L10n.Bot.createButton)
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .onChange(of: modelId) { _, nextModelId in
                guard let client = activeClient else { return }
                let choices = client.reasoningChoices(for: client.model(id: nextModelId), forBot: true)
                if choices.isEmpty {
                    if client.model(id: nextModelId) != nil {
                        reasoningEffort = ""
                    }
                } else if !choices.contains(where: { $0.id == reasoningEffort }) {
                    reasoningEffort = defaultReasoning
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSubmitting)
    }

    private func submit() {
        let trimmedName = self.trimmedName
        let trimmedModel = self.trimmedModelId
        guard !trimmedName.isEmpty else {
            errorText = L10n.Bot.nameRequired
            return
        }
        guard !trimmedModel.isEmpty else {
            errorText = L10n.Bot.modelRequired
            return
        }
        guard let client = activeClient, client.isConnected,
              (isEditing ? client.supportsBots : client.isBotSectionVisible)
        else {
            errorText = L10n.Bot.serviceUnavailable
            return
        }

        let resolvedReasoning: String? = {
            if !reasoningOptions.isEmpty {
                let trimmed = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, reasoningOptions.contains(where: { $0.id == trimmed }) {
                    return trimmed
                }
                return isEditing && !hasEditedReasoning && trimmedModel == originalModelId
                    ? originalReasoningEffort
                    : defaultReasoning
            }
            return nil
        }()

        isSubmitting = true
        errorText = nil
        Task {
            do {
                switch mode {
                case .create(_, _, let onCreated):
                    let created = try await client.createBot(CreateBotRequest(
                        name: trimmedName,
                        modelId: trimmedModel,
                        reasoningEffort: resolvedReasoning,
                        systemPrompt: systemPrompt
                    ))
                    onCreated(client.id, created.sessionId)
                    dismiss()
                case .edit(_, let bot):
                    let modelChanged = trimmedModel != originalModelId
                    let reasoningPatch: String??
                    if !modelChanged && !hasEditedReasoning {
                        // Preserve desktop reasoningEffort untouched when the user only edited other fields
                        // or when the model catalog has not loaded yet.
                        reasoningPatch = nil
                    } else if !reasoningOptions.isEmpty {
                        reasoningPatch = .some(resolvedReasoning)
                    } else if client.model(id: trimmedModel) != nil {
                        // Model is known to have no reasoning levels: explicitly clear it.
                        reasoningPatch = .some(nil)
                    } else {
                        reasoningPatch = nil
                    }
                    _ = try await client.updateBot(
                        id: bot.id,
                        UpdateBotRequest(
                            name: trimmedName,
                            modelId: trimmedModel,
                            reasoningEffort: reasoningPatch,
                            systemPrompt: systemPrompt
                        )
                    )
                    dismiss()
                }
            } catch {
                errorText = error.localizedDescription
                isSubmitting = false
            }
        }
    }

    private static func defaultModelId(for client: DesktopClient) -> String {
        let configured = client.defaults.modelId
        if !configured.isEmpty, client.availableModels.contains(where: { $0.id == configured }) {
            return configured
        }
        return client.availableModels.first?.id ?? configured
    }

    private static func defaultReasoning(for client: DesktopClient, modelId: String) -> String {
        client.resolvedReasoning(nil, for: client.model(id: modelId), forBot: true)
    }
}
