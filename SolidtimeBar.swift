// SolidtimeBar — contrôle Solidtime depuis la barre de menus macOS.
import SwiftUI
import AppKit

// MARK: - Modèles API

struct Wrapped<T: Decodable>: Decodable { let data: T }

struct Membership: Decodable {
    struct Org: Decodable { let id: String }
    let id: String          // member_id
    let organization: Org
}

struct Project: Decodable, Identifiable {
    let id: String
    let name: String
    let color: String
    let is_billable: Bool
}

struct TimeEntry: Decodable, Identifiable, Equatable {
    let id: String
    let start: String
    let end: String?
    let description: String?
    let project_id: String?
    let tags: [String]?

    var title: String { description?.isEmpty == false ? description! : "Sans description" }
}

// MARK: - Client API

enum APIError: LocalizedError {
    case badURL
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "Adresse Solidtime invalide"
        case .http(401, _): return "Jeton refusé (401) : vérifie ou recrée ton jeton API"
        case let .http(code, body): return "Erreur \(code) : \(body.prefix(200))"
        }
    }
}

let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

/// Session sans cache : on veut toujours l'état réel du serveur, et rien ne s'accumule en mémoire.
let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.urlCache = nil
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.timeoutIntervalForRequest = 15
    return URLSession(configuration: c)
}()

struct API {
    let baseURL: String
    let token: String

    func request(_ method: String, _ path: String, body: [String: Any?]? = nil) async throws -> Data {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/api/v1" + path), url.scheme?.hasPrefix("http") == true else {
            throw APIError.badURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError.http(code, String(decoding: data, as: UTF8.self))
        }
        return data
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(Wrapped<T>.self, from: await request("GET", path)).data
    }
}

// MARK: - Horloge

/// Fait avancer le chrono affiché, séparée du Store pour que seul le texte du temps soit redessiné.
/// - aucun timer en cours : ne tourne pas du tout ;
/// - menu fermé : un réveil par minute (la barre affiche h:mm) ;
/// - menu ouvert : un réveil par seconde (affichage h:mm:ss).
@MainActor
final class Clock: ObservableObject {
    @Published private(set) var now = Date()
    var start: Date? { didSet { if start != oldValue { reschedule() } } }
    var precise = false { didSet { if precise != oldValue { reschedule() } } }
    private var timer: Timer?

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        now = Date()
        guard let start else { return }
        // Prochain réveil calé pile sur le changement de seconde ou de minute du chrono.
        let step: TimeInterval = precise ? 1 : 60
        let next = start.addingTimeInterval((floor(now.timeIntervalSince(start) / step) + 1) * step)
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reschedule() }
        }
        t.tolerance = precise ? 0.05 : 1
        RunLoop.main.add(t, forMode: .common)   // continue aussi pendant l'ouverture du menu
        timer = t
    }

    func elapsed(seconds: Bool) -> String {
        guard let start else { return "" }
        let s = max(0, Int(now.timeIntervalSince(start)))
        return seconds
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 3600, (s % 3600) / 60)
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

    @Published private(set) var projects: [Project] = []
    @Published private(set) var recent: [TimeEntry] = []
    @Published private(set) var active: TimeEntry? {
        didSet { clock.start = active.flatMap { iso.date(from: $0.start) } }
    }
    @Published var error: String?

    let clock = Clock()
    private var orgId: String?
    private var memberId: String?
    private var poller: Timer?
    private var lastFullRefresh = Date.distantPast

    private var api: API { API(baseURL: baseURL, token: token) }
    var isConfigured: Bool { !token.isEmpty && !baseURL.isEmpty }

    init() {
        // Ne vérifie que le timer actif (une seule petite requête) pour rester synchro avec le site.
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshActive() }
        }
        t.tolerance = 10   // laisse macOS regrouper les réveils pour économiser la batterie
        RunLoop.main.add(t, forMode: .common)
        poller = t
        Task { await refresh() }
    }

    func project(_ id: String?) -> Project? { projects.first { $0.id == id } }

    /// Rechargement complet (projets + récents). Appelé à l'ouverture du menu, au plus une fois par minute.
    func refresh(force: Bool = false) async {
        guard isConfigured, force || Date().timeIntervalSince(lastFullRefresh) > 60 else { return }
        lastFullRefresh = Date()
        do {
            let (org, member) = try await ensureMembership()
            async let p: [Project] = api.get("/organizations/\(org)/projects?archived=false")
            async let e: [TimeEntry] = api.get("/organizations/\(org)/time-entries?member_id=\(member)&limit=30")
            let (projects, entries) = try await (p, e)
            self.projects = projects
            var seen = Set<String>()
            recent = Array(entries.lazy.filter { e in
                e.end != nil && seen.insert((e.description ?? "") + "|" + (e.project_id ?? "")).inserted
            }.prefix(6))
            error = nil
        } catch {
            lastFullRefresh = .distantPast
            self.error = error.localizedDescription
        }
        await refreshActive()
    }

    func refreshActive() async {
        guard isConfigured else { return }
        do {
            let entry: TimeEntry? = try await {
                do { return try await api.get("/users/me/time-entries/active") }
                catch APIError.http(404, _) { return nil }   // aucun timer en cours
            }()
            if entry != active { active = entry }   // évite de redessiner quand rien n'a changé
        } catch {
            self.error = error.localizedDescription
        }
    }

    func start(description: String, projectId: String?, tags: [String] = []) async {
        do {
            let (org, member) = try await ensureMembership()
            if active != nil { try await stopActive(org: org) }
            let data = try await api.request("POST", "/organizations/\(org)/time-entries", body: [
                "member_id": member,
                "project_id": projectId,
                "description": description.isEmpty ? nil : description,
                "start": iso.string(from: Date()),
                "billable": project(projectId)?.is_billable ?? false,
                "tags": tags,
            ])
            active = try JSONDecoder().decode(Wrapped<TimeEntry>.self, from: data).data
            error = nil
        } catch {
            self.error = error.localizedDescription
            await refreshActive()
        }
    }

    func stop() async {
        do {
            let (org, _) = try await ensureMembership()
            try await stopActive(org: org)
            await refresh(force: true)   // l'entrée terminée rejoint les récents
        } catch {
            self.error = error.localizedDescription
            await refreshActive()
        }
    }

    func resetAccount() {
        orgId = nil; memberId = nil; projects = []; recent = []; active = nil; error = nil
        lastFullRefresh = .distantPast
    }

    private func stopActive(org: String) async throws {
        guard let a = active else { return }
        _ = try await api.request("PUT", "/organizations/\(org)/time-entries/\(a.id)", body: [
            "end": iso.string(from: Date()),
        ])
        active = nil
    }

    private func ensureMembership() async throws -> (String, String) {
        if let orgId, let memberId { return (orgId, memberId) }
        let ms: [Membership] = try await api.get("/users/me/memberships")
        guard let m = ms.first else { throw APIError.http(404, "Aucune organisation trouvée") }
        orgId = m.organization.id
        memberId = m.id
        return (m.organization.id, m.id)
    }
}

// MARK: - Vues

extension Color {
    init(hex: String) {
        let v = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Texte du chrono : seule vue qui observe l'horloge, donc seule redessinée quand elle avance.
struct ElapsedText: View {
    @ObservedObject var clock: Clock
    let seconds: Bool
    var body: some View { Text(clock.elapsed(seconds: seconds)).monospacedDigit() }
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
                store.baseURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                store.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                store.resetAccount()
                Task { await store.refresh(force: true) }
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
                        Text(a.title).font(.headline).lineLimit(2)
                        ProjectDot(project: store.project(a.project_id))
                    }
                    Spacer()
                    ElapsedText(clock: store.clock, seconds: true).font(.title2)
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
                            Text(e.title).lineLimit(1)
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
        // Le menu devient la fenêtre active à chaque ouverture : on en profite pour se mettre à jour,
        // et le chrono passe à la seconde près tant qu'il reste ouvert.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.clock.precise = true
            Task { await store.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            store.clock.precise = false
        }
        .onChange(of: store.token) { showSettings = false }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: Store
    var body: some View {
        if store.active != nil {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                ElapsedText(clock: store.clock, seconds: false)
            }
        } else {
            Image(systemName: "timer")
        }
    }
}

@main
struct SolidtimeBarApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
