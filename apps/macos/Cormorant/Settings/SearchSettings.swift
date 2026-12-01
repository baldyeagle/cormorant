import CormorantBrowser
import CormorantCore
import SwiftUI

/// The search engine (the built-in ones and one of your own) and its suggestions, as the iPhone's
/// Settings has them.
struct SearchSettings: View {
    @Bindable var settings: AppSettings
    @State private var name = ""
    @State private var template = ""

    private var engines: [SearchEngine] {
        SearchEngine.builtIn + (settings.customSearchEngine.map { [$0] } ?? [])
    }

    var body: some View {
        Form {
            Section {
                Picker("Search Engine", selection: $settings.searchEngine) {
                    ForEach(engines) { engine in
                        Text(engine.name).tag(engine)
                    }
                }
                Toggle("Search Suggestions", isOn: $settings.searchSuggestions)
                    .disabled(!settings.searchEngine.offersSuggestions)
            } footer: {
                Text(suggestionsFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TextField("Name", text: $name)
                TextField("Address", text: $template, prompt: Text(verbatim: "https://example.com/search?q={query}"))
                HStack {
                    Spacer()
                    Button(settings.customSearchEngine == nil ? "Use This Engine" : "Save and Use") { save() }
                        .disabled(!Self.isValid(name: name, template: template))
                }
            } header: {
                Text("Custom Search Engine")
            } footer: {
                Text("Put {query} where the search terms go.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            guard let custom = settings.customSearchEngine else { return }
            name = custom.name
            template = custom.queryTemplate
        }
    }

    private var suggestionsFooter: String {
        let name = settings.searchEngine.name
        guard settings.searchEngine.offersSuggestions else { return "\(name) doesn't offer suggestions." }
        return "\(name) suggests searches as you type one. It sees each search as you type it, never anything that could be an address."
    }

    /// A name, and an http(s) address with `{query}` in it that's still one with a query put in.
    static func isValid(name: String, template: String) -> Bool {
        let template = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, template.contains("{query}"),
              let url = URL(string: template.replacing("{query}", with: "test")),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host() != nil else { return false }
        return true
    }

    private func save() {
        let engine = SearchEngine(id: AppSettings.customEngineID, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                  queryTemplate: template.trimmingCharacters(in: .whitespacesAndNewlines))
        settings.customSearchEngine = engine
        settings.searchEngine = engine
    }
}
