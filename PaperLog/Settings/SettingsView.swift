import PaperCore
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AISettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \PaperCollection.order) private var collections: [PaperCollection]
    @State private var models: [String] = []
    @State private var status: String?
    @State private var newCollection = ""

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("Answers from", selection: $settings.service) { ForEach(AIService.allCases) { Text($0.title).tag($0) } }
                    if settings.service == .onDevice {
                        if let reason = OnDeviceProvider.unavailableReason { Text(reason).font(.subheadline).foregroundStyle(.secondary) }
                    } else {
                        SecureField(settings.service == .custom ? "API key (optional)" : "API key", text: $settings.key).textContentType(.password)
                        TextField("Server", text: $settings.baseURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        if models.isEmpty {
                            TextField("Model", text: $settings.model).textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            Picker("Model", selection: $settings.model) {
                                if !models.contains(settings.model) { Text(settings.model.isEmpty ? "Choose…" : settings.model).tag(settings.model) }
                                ForEach(models, id: \.self) { Text($0).tag($0) }
                            }
                        }
                        Button("Check Connection") { Task { await check() } }
                        if let status { Text(status).font(.subheadline).foregroundStyle(.secondary) }
                        Toggle("Send an image of the selected region", isOn: $settings.includeImages)
                    }
                } header: { Text("Questions") } footer: { Text(footer) }

                Section("Collections") {
                    ForEach(collections) { c in TextField("Name", text: Bindable(c).name) }
                        .onDelete { for i in $0 { context.delete(collections[i]) } }
                    TextField("New collection", text: $newCollection).onSubmit {
                        let name = newCollection.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { return }
                        context.insert(PaperCollection(name: name, order: (collections.last?.order ?? 0) + 1))
                        newCollection = ""
                    }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
            .onChange(of: settings.service) { models = []; status = nil }
        }
    }

    private var footer: String {
        settings.service == .onDevice
            ? "Questions and papers stay on this device. The on-device model reads a few relevant passages at a time, so cloud models give fuller answers."
            : "Your key is kept in this device’s Keychain. When you ask a question, the paper’s text and your question go to this service."
    }

    private func check() async {
        status = "Connecting…"
        do {
            models = try await settings.availableModels()
            if settings.model.isEmpty { settings.model = models.first ?? "" }
            status = "Connected."
        } catch { status = error.localizedDescription }
    }
}
