import SwiftUI

/// The model and thinking level passed to a CLI. Empty values follow the CLI's own configuration.
struct ModelChoice: Equatable {
    var model = ""
    var effort = ""

    @MainActor static func saved(for provider: ResearchProvider) -> ModelChoice {
        let defaults = UserDefaults.standard
        return ModelChoice(model: (defaults.string(forKey: provider.modelKey) ?? "").clean,
                           effort: (defaults.string(forKey: provider.effortKey) ?? "").clean)
    }

    func save(for provider: ResearchProvider) {
        UserDefaults.standard.set(model.clean, forKey: provider.modelKey)
        UserDefaults.standard.set(effort.clean, forKey: provider.effortKey)
    }
}

struct ModelOption: Identifiable, Equatable {
    let id: String
    let name: String
    var efforts: [String]
}

extension ResearchProvider {
    var modelKey: String { "model." + binary }
    var effortKey: String { "effort." + binary }

    /// Codex keeps the models available to this account in a local cache. Claude accepts aliases for the latest models.
    func models(home: URL = fm.homeDirectoryForCurrentUser) -> [ModelOption] {
        switch self {
        case .claude:
            return [("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
                .map { ModelOption(id: $0.0, name: $0.1 + "（最新版）", efforts: Self.claudeEfforts) }
        case .codex:
            guard let data = try? Data(contentsOf: home.appendingPathComponent(".codex/models_cache.json")),
                  let cache = try? JSONDecoder().decode(CodexModels.self, from: data) else { return [] }
            return cache.models.filter { $0.visibility == "list" }.map {
                ModelOption(id: $0.slug, name: $0.display_name ?? $0.slug, efforts: ($0.supported_reasoning_levels ?? []).map(\.effort))
            }
        case .gemini: return []
        }
    }

    func efforts(for model: String, in models: [ModelOption]) -> [String] {
        switch self {
        case .claude: return Self.claudeEfforts
        case .codex:
            let id = model.isEmpty ? configured().model : model
            if let known = models.first(where: { $0.id == id }), !known.efforts.isEmpty { return known.efforts }
            return ["low", "medium", "high", "xhigh"]
        case .gemini: return []
        }
    }

    private static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"]

    /// What the CLI uses when Feynman passes nothing. Only the model and effort keys are read.
    func configured(home: URL = fm.homeDirectoryForCurrentUser) -> ModelChoice {
        var choice = ModelChoice()
        switch self {
        case .codex:
            guard let raw = try? String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8) else { return choice }
            for line in raw.components(separatedBy: .newlines) {
                let row = line.clean
                if row.hasPrefix("[") { break }
                let parts = row.split(separator: "=", maxSplits: 1).map { String($0).clean }
                guard parts.count == 2 else { continue }
                let value = String(parts[1].drop { $0 == "\"" || $0 == "'" }.prefix { $0 != "\"" && $0 != "'" && $0 != "#" }).clean
                if parts[0] == "model" { choice.model = value }
                if parts[0] == "model_reasoning_effort" { choice.effort = value }
            }
        case .claude:
            guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude/settings.json")),
                  let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return choice }
            choice.model = settings["model"] as? String ?? ""
            choice.effort = settings["effortLevel"] as? String ?? ""
        case .gemini: break
        }
        return choice
    }

    func modelArguments(_ choice: ModelChoice) -> [String] {
        let model = choice.model.clean, effort = choice.effort.clean
        var args = model.isEmpty ? [] : ["--model", model]
        guard !effort.isEmpty else { return args }
        switch self {
        case .claude: args += ["--effort", effort]
        // Accepted by every Codex version; the dedicated flag exists only in recent ones.
        case .codex: args += ["-c", "model_reasoning_effort=\"" + effort + "\""]
        case .gemini: break
        }
        return args
    }

    /// "Claude · claude-opus-x · high". The reported name wins over the alias that was requested.
    func modelLabel(_ choice: ModelChoice, reported: String? = nil) -> String {
        let fallback = configured()
        let model = reported?.nilIfEmpty ?? choice.model.nilIfEmpty ?? fallback.model.nilIfEmpty ?? "CLI 默认模型"
        let effort = self == .gemini ? nil : choice.effort.nilIfEmpty ?? fallback.effort.nilIfEmpty ?? "默认思考程度"
        return [rawValue, model, effort].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct CodexModels: Decodable {
    struct Level: Decodable { let effort: String }
    struct Model: Decodable {
        let slug: String
        let display_name: String?
        let visibility: String?
        let supported_reasoning_levels: [Level]?
    }
    let models: [Model]
}

/// Model and thinking level, used in Settings and in the prompt box. Give it the provider as its identity.
struct ModelPicker: View {
    let provider: ResearchProvider
    @Binding var choice: ModelChoice
    @State private var options: [ModelOption] = []
    @State private var configured = ModelChoice()
    @State private var custom = false
    private static let customTag = "\u{0}custom"

    private func followLabel(_ value: String) -> String { value.isEmpty ? "跟随 CLI 默认" : "跟随 CLI 默认（" + value + "）" }
    private var selection: Binding<String> {
        Binding {
            custom || (!choice.model.isEmpty && !options.contains { $0.id == choice.model }) ? Self.customTag : choice.model
        } set: { value in
            custom = value == Self.customTag
            if !custom { setModel(value) }
        }
    }
    private func setModel(_ value: String) {
        var next = choice
        next.model = value
        if !provider.efforts(for: value.clean, in: options).contains(next.effort) { next.effort = "" }
        choice = next
    }

    var body: some View {
        Group {
            Picker("模型", selection: selection) {
                Text(followLabel(configured.model)).tag("")
                ForEach(options) { Text($0.name).tag($0.id) }
                Text("手动输入…").tag(Self.customTag)
            }
            if selection.wrappedValue == Self.customTag {
                TextField("模型名称", text: Binding { choice.model } set: { setModel($0) }, prompt: Text("CLI 接受的完整模型名"))
            }
            let levels = provider.efforts(for: choice.model.clean, in: options)
            if levels.isEmpty {
                LabeledContent("思考程度") { Text("Gemini CLI 不提供此设置").foregroundStyle(.secondary) }
            } else {
                Picker("思考程度", selection: $choice.effort) {
                    Text(followLabel(configured.effort)).tag("")
                    ForEach(levels, id: \.self) { Text($0).tag($0) }
                    if !choice.effort.isEmpty, !levels.contains(choice.effort) { Text(choice.effort).tag(choice.effort) }
                }
            }
        }.onAppear {
            options = provider.models()
            configured = provider.configured()
        }
    }
}

/// Saves the default for one provider as soon as it changes.
struct DefaultModelSettings: View {
    let provider: ResearchProvider
    @State private var choice: ModelChoice

    init(provider: ResearchProvider) {
        self.provider = provider
        _choice = State(initialValue: .saved(for: provider))
    }

    var body: some View {
        ModelPicker(provider: provider, choice: $choice)
            .onChange(of: choice) { _, next in next.save(for: provider) }
        Text("自动保存，之后的 AI 研究默认使用此设置；每次运行前可在提示词框临时更改。").font(.caption).foregroundStyle(.secondary)
    }
}
