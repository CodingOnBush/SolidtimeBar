// SolidtimeBar — contrôle Solidtime depuis la barre de menus macOS.
import SwiftUI
import AppKit

// MARK: - Modèles API

struct Wrapped<T: Decodable>: Decodable { let data: T }

struct Membership: Decodable {
    struct Org: Decodable { let id: String; let name: String }
    let id: String          // member_id
    let organization: Org
}

struct Project: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let color: String
    let is_billable: Bool
    let is_archived: Bool
}

struct TimeEntry: Decodable, Identifiable {
    let id: String
    let start: String
    let end: String?
    let description: String?
    let project_id: String?
    let tags: [String]?
    let billable: Bool
}

// MARK: - Client API

enum APIError: LocalizedError {
    case http(Int, String)
    var errorDescription: String? {
        if case let .http(code, body) = self { return "Erreur \(code) : \(body.prefix(200))" }
        return nil
    }
}

let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

struct API {
    var baseURL: String
    var token: String

    func request(_ method: String, _ path: String, body: [String: Any?]? = nil) async throws -> Data {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var req = URLRequest(url: URL(string: base + "/api/v1" + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(Wrapped<T>.self, from: try await request("GET", path)).data
    }
}

// MARK: - État de l'app

@MainActor
final class Store: ObservableObject {
    @Published var baseURL = UserDefaults.standard.string(forKey: "baseURL") ?? "" {
        didSet { UserDefaults.standard.set(baseURL, forKey: "baseURL") }
    }
    @Published var token = UserDefaults.standard.string(forKey: "token") ?? "" {
        didSet { UserDefaults.standard.set(token, forKey: "token") }
    }

    @Published var orgId: String?
    @Published var memberId: String?
    @Published var projects: [Project] = []
    @Published var active: TimeEntry?
    @Published var recent: [TimeEntry] = []
    @Published var error: String?
    @Published var now = Date()

    private var api: API { API(baseURL: baseURL, token: token) }
    private var ticker: Timer?
    private var poller: Timer?

    var isConfigured: Bool { !token.isEmpty && !baseURL.isEmpty }

    init() {
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        poller = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    func project(_ id: String?) -> Project? { projects.first { $0.id == id } }

    var elapsed: String {
        guard let a = active, let start = iso.date(from: a.start) else { return "" }
        let s = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    func refresh() async {
        guard isConfigured else { return }
        do {
            if orgId == nil {
                let ms: [Membership] = try await api.get("/users/me/memberships")
                guard let m = ms.first else { error = "Aucune organisation trouvée"; return }
                orgId = m.organization.id
                memberId = m.id
            }
            guard let org = orgId, let member = memberId else { return }
            projects = try await api.get("/organizations/\(org)/projects?archived=false")
            do {
                active = try await api.get("/users/me/time-entries/active")
            } catch APIError.http(404, _) {
                active = nil
            }
            let entries: [TimeEntry] = try await api.get("/organizations/\(org)/time-entries?member_id=\(member)&limit=30")
            var seen = Set<String>()
            recent = entries.filter { e in
                guard e.end != nil else { return false }
                let key = (e.description ?? "") + "|" + (e.project_id ?? "")
                return seen.insert(key).inserted
            }.prefix(6).map { $0 }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func start(description: String, projectId: String?, tags: [String] = []) async {
        guard let org = orgId, let member = memberId else { return }
        if active != nil { await stop() }
        do {
            _ = try await api.request("POST", "/organizations/\(org)/time-entries", body: [
                "member_id": member,
                "project_id": projectId,
                "description": description.isEmpty ? nil : description,
                "start": iso.string(from: Date()),
                "billable": project(projectId)?.is_billable ?? false,
                "tags": tags,
            ])
        } catch { self.error = error.localizedDescription }
        await refresh()
    }

    func stop() async {
        guard let org = orgId, let a = active else { return }
        do {
            _ = try await api.request("PUT", "/organizations/\(org)/time-entries/\(a.id)", body: [
                "end": iso.string(from: Date()),
            ])
        } catch { self.error = error.localizedDescription }
        await refresh()
    }

    func resetAccount() { orgId = nil; memberId = nil; projects = []; active = nil; recent = [] }
}

// MARK: - Vues

extension Color {
    init(hex: String) {
        let v = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

struct ProjectDot: View {
    let project: Project?
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(project.map { Color(hex: $0.color) } ?? .secondary).frame(width: 8, height: 8)
            Text(project?.name ?? "Sans projet").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @State private var url = ""
    @State private var token = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connexion à Solidtime").font(.headline)
            Text("Adresse").font(.caption).foregroundStyle(.secondary)
            TextField("https://app.solidtime.io", text: $url).textFieldStyle(.roundedBorder)
            Text("Jeton API (Profil › API Tokens dans Solidtime)").font(.caption).foregroundStyle(.secondary)
            SecureField("Colle ton jeton ici", text: $token).textFieldStyle(.roundedBorder)
            Button("Enregistrer") {
                store.baseURL = url
                store.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                store.resetAccount()
                Task { await store.refresh() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(token.isEmpty || url.isEmpty)
        }
        .onAppear { url = store.baseURL; token = store.token }
    }
}

struct TimerView: View {
    @ObservedObject var store: Store
    @State private var description = ""
    @State private var projectId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let a = store.active {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(a.description?.isEmpty == false ? a.description! : "Sans description").font(.headline).lineLimit(2)
                        ProjectDot(project: store.project(a.project_id))
                    }
                    Spacer()
                    Text(store.elapsed).font(.title2.monospacedDigit())
                }
                Button { Task { await store.stop() } } label: {
                    Label("Arrêter", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.large).tint(.red).buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                TextField("Sur quoi tu travailles ?", text: $description)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(startNew)
                Picker("Projet", selection: $projectId) {
                    Text("Sans projet").tag(String?.none)
                    ForEach(store.projects) { p in Text(p.name).tag(String?.some(p.id)) }
                }
                Button(action: startNew) {
                    Label("Démarrer", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
            }

            if !store.recent.isEmpty {
                Divider()
                Text("Récents").font(.caption).foregroundStyle(.secondary)
                ForEach(store.recent) { e in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.description?.isEmpty == false ? e.description! : "Sans description").lineLimit(1)
                            ProjectDot(project: store.project(e.project_id))
                        }
                        Spacer()
                        Button {
                            Task { await store.start(description: e.description ?? "", projectId: e.project_id, tags: e.tags ?? []) }
                        } label: { Image(systemName: "play.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                        .help("Relancer")
                    }
                }
            }
        }
    }

    func startNew() {
        let d = description, p = projectId
        description = ""
        Task { await store.start(description: d, projectId: p) }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !store.isConfigured || showSettings {
                SettingsView(store: store)
            } else {
                TimerView(store: store)
            }
            if let err = store.error {
                Text(err).font(.caption).foregroundStyle(.red).lineLimit(4)
            }
            Divider()
            HStack {
                Button("Ouvrir Solidtime") {
                    if let u = URL(string: store.baseURL) { NSWorkspace.shared.open(u) }
                }
                Spacer()
                if store.isConfigured {
                    Button { showSettings.toggle() } label: { Image(systemName: showSettings ? "xmark" : "gearshape") }
                        .help("Réglages")
                }
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quitter")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
        .task { await store.refresh() }
        .onChange(of: store.token) { showSettings = false }
    }
}

@main
struct SolidtimeBarApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            if store.active != nil {
                Label(store.elapsed, systemImage: "timer").labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "timer")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
