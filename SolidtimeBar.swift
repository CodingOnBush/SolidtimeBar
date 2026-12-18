// SolidtimeBar — contrôle Solidtime depuis la barre de menus macOS.
import SwiftUI
import AppKit
import Combine
import UserNotifications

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
    /// Fin prévue d'une session de focus (nil = chrono libre, barre calée sur des cycles de 25 min).
    @Published var end: Date?
    static let cycle = 25 * 60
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

    var elapsedSeconds: Int { start.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0 }

    var focusSeconds: Int? {
        guard let start, let end else { return nil }
        return max(1, Int(end.timeIntervalSince(start).rounded()))
    }
    var remainingSeconds: Int { max(0, (focusSeconds ?? 0) - elapsedSeconds) }

    /// Remplissage de la barre : part du focus écoulée, ou position dans le cycle Pomodoro en mode libre.
    var progress: Double {
        if let total = focusSeconds { return min(1, Double(elapsedSeconds) / Double(total)) }
        return Double(elapsedSeconds % Self.cycle) / Double(Self.cycle)
    }

    func elapsed(seconds: Bool) -> String {
        guard start != nil else { return "" }
        return Self.format(elapsedSeconds, seconds: seconds)
    }

    /// Ce qu'on affiche : temps restant en focus, temps écoulé sinon.
    func label(seconds: Bool) -> String {
        guard start != nil else { return "" }
        guard focusSeconds != nil else { return elapsed(seconds: seconds) }
        let r = remainingSeconds
        if seconds { return r >= 3600 ? Self.format(r, seconds: true) : String(format: "%d:%02d", r / 60, r % 60) }
        return "\((r + 59) / 60) min"
    }

    static func format(_ s: Int, seconds: Bool) -> String {
        seconds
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
        didSet {
            clock.start = active.flatMap { iso.date(from: $0.start) }
            applyFocus()
        }
    }
    @Published var error: String?

    let clock = Clock()
    private var orgId: String?
    private var memberId: String?
    private var poller: Timer?
    private var strip: ScreenStrip?
    private var focusTimer: Timer?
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
        strip = ScreenStrip(store: self)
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

    /// `focusMinutes` : durée de focus ; le timer s'arrête tout seul au bout. nil = chrono libre.
    func start(description: String, projectId: String?, tags: [String] = [], focusMinutes: Int? = nil) async {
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
            let entry = try JSONDecoder().decode(Wrapped<TimeEntry>.self, from: data).data
            if let m = focusMinutes, m > 0, let s = iso.date(from: entry.start) {
                UserDefaults.standard.set(entry.id, forKey: "focusEntryId")
                UserDefaults.standard.set(s.addingTimeInterval(TimeInterval(m * 60)).timeIntervalSince1970, forKey: "focusEnd")
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            } else {
                clearFocus()
            }
            active = entry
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

    private func stopActive(org: String, at date: Date = Date()) async throws {
        guard let a = active else { return }
        _ = try await api.request("PUT", "/organizations/\(org)/time-entries/\(a.id)", body: [
            "end": iso.string(from: date),
        ])
        active = nil
    }

    // MARK: Focus

    /// Le focus est mémorisé (id de l'entrée + heure de fin) pour survivre à un redémarrage de l'app.
    private func applyFocus() {
        focusTimer?.invalidate()
        focusTimer = nil
        let d = UserDefaults.standard
        guard let a = active, d.string(forKey: "focusEntryId") == a.id, d.double(forKey: "focusEnd") > 0 else {
            if active != nil { clearFocus() }   // timer lancé ou changé ailleurs : plus de focus
            clock.end = nil
            return
        }
        let end = Date(timeIntervalSince1970: d.double(forKey: "focusEnd"))
        clock.end = end
        let t = Timer(fire: max(end, Date()), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.finishFocus(id: a.id, end: end) }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        focusTimer = t
    }

    private func clearFocus() {
        UserDefaults.standard.removeObject(forKey: "focusEntryId")
        UserDefaults.standard.removeObject(forKey: "focusEnd")
    }

    private func finishFocus(id: String, end: Date) async {
        guard active?.id == id else { return }
        let title = active?.title ?? ""
        clearFocus()
        do {
            let (org, _) = try await ensureMembership()
            try await stopActive(org: org, at: end)   // heure de fin exacte, même si le Mac dormait
            await refresh(force: true)
        } catch {
            self.error = error.localizedDescription
            await refreshActive()
            return
        }
        NSSound(named: "Glass")?.play()
        let c = UNMutableNotificationContent()
        c.title = "Focus terminé 🎉"
        c.body = "\(title) — c'est l'heure de la pause."
        c.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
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

// MARK: - Barre des menus colorée

/// Remplit la barre des menus de chaque écran en vert, de gauche à droite, au fil du timer.
/// La partie pas encore écoulée reste transparente.
/// macOS ne laisse pas changer la couleur de la barre des menus (et elle masque ce qui est derrière),
/// donc on pose par-dessus un panneau translucide : icônes et menus restent lisibles et cliquables.
/// Visible seulement quand un timer tourne ; les clics passent au travers.
@MainActor
final class ScreenStrip {
    private unowned let store: Store
    private var views: [StripLayerView] = []
    private var panels: [NSPanel] = []
    private var bag: Set<AnyCancellable> = []
    private var ticker: Timer?

    init(store: Store) {
        self.store = store
        store.$active
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] running in self?.update(running) }
            .store(in: &bag)
        // L'horloge avance (chaque minute, ou chaque seconde menu ouvert) ou le focus change : on recale l'animation.
        store.clock.$now.combineLatest(store.clock.$end)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync(); self?.tick() }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.update(false)
                self.update(self.store.active != nil)
            }
            .store(in: &bag)
        // Les animations sont figées pendant la veille : on se recale au réveil.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.sync(); self?.tick() }
            .store(in: &bag)
    }

    private func update(_ running: Bool) {
        guard running else {
            ticker?.invalidate()
            ticker = nil
            panels.forEach { $0.orderOut(nil) }
            panels = []
            views = []
            return
        }
        guard panels.isEmpty else { return }
        panels = NSScreen.screens.map(makePanel)
        sync()
        tick()
    }

    /// Décompte au centre de la barre des menus, mis à jour chaque seconde, pile au changement de seconde du chrono.
    private func tick() {
        ticker?.invalidate()
        ticker = nil
        guard let start = store.clock.start, !views.isEmpty else { return }
        let now = Date()
        let s = max(0, Int(now.timeIntervalSince(start)))
        let text: String
        if let end = store.clock.end {
            let r = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
            text = r >= 3600 ? Clock.format(r, seconds: true) : String(format: "%d:%02d", r / 60, r % 60)
        } else {
            text = s >= 3600 ? Clock.format(s, seconds: true) : String(format: "%d:%02d", s / 60, s % 60)
        }
        views.forEach { $0.setCountdown(text) }
        let t = Timer(fire: start.addingTimeInterval(TimeInterval(s + 1)), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    /// Calcule où en est la barre et jusqu'où elle doit glisser, puis laisse Core Animation faire le reste.
    private func sync() {
        let clock = store.clock
        guard let start = clock.start, !views.isEmpty else { return }
        let now = Date()
        let elapsed = max(0, now.timeIntervalSince(start))
        let progress: Double, remaining: TimeInterval
        if let end = clock.end {
            let total = max(1, end.timeIntervalSince(start))
            progress = min(1, elapsed / total)
            remaining = max(0, end.timeIntervalSince(now))
        } else {
            // Chrono libre : la barre se remplit sur un cycle de 25 min puis repart de zéro.
            let cycle = TimeInterval(Clock.cycle)
            let pos = elapsed.truncatingRemainder(dividingBy: cycle)
            progress = pos / cycle
            remaining = cycle - pos
        }
        views.forEach { $0.animate(from: progress, over: remaining) }
    }

    private func makePanel(for screen: NSScreen) -> NSPanel {
        // Le haut de visibleFrame est le bas de la barre des menus (0 de haut si elle est masquée automatiquement).
        let menuBar = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        let frame = NSRect(x: screen.frame.minX, y: screen.visibleFrame.maxY,
                           width: screen.frame.width, height: menuBar)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)   // au-dessus de la barre des menus
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        // Pas dans les apps en plein écran : la barre des menus y est cachée, le voile couvrirait l'app.
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        // Écran à encoche : le centre est caché par la caméra, on place le décompte juste à droite de l'encoche.
        let notchRight = screen.auxiliaryTopRightArea.map { $0.minX - screen.frame.minX }
        let v = StripLayerView(frame: NSRect(origin: .zero, size: frame.size), menuBarHeight: menuBar, notchRight: notchRight)
        p.contentView = v
        views.append(v)
        p.setFrame(frame, display: false)
        p.orderFrontRegardless()
        return p
    }
}

/// Style « néon » : un trait vert lumineux au bas de la barre des menus, une lueur douce qui monte
/// depuis ce trait sur la partie écoulée, et un décompte vert lumineux au centre.
/// Les largeurs sont animées par le serveur d'affichage de macOS : progression fluide sans réveiller l'app.
final class StripLayerView: NSView {
    static let neonHeight: CGFloat = 3
    /// Lueur verte qui monte du trait, sur la partie écoulée.
    private let wash = CAGradientLayer()
    /// Trait néon : s'éclaircit vers son extrémité.
    private let neon = CAGradientLayer()
    /// Point lumineux en tête du trait.
    private let head = CALayer()
    private let badge = CALayer()
    private let dot = CALayer()
    private let label = CATextLayer()
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .heavy)
    private let notchRight: CGFloat?

    init(frame: NSRect, menuBarHeight: CGFloat, notchRight: CGFloat? = nil) {
        self.notchRight = notchRight
        super.init(frame: frame)
        wantsLayer = true
        let h = frame.height, nh = Self.neonHeight
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        func rgb(_ hex: String, _ a: CGFloat = 1) -> CGColor { NSColor(Color(hex: hex)).withAlphaComponent(a).cgColor }

        // Repère des calques : origine en bas à gauche.
        wash.anchorPoint = .zero
        wash.position = .zero
        wash.bounds = CGRect(x: 0, y: 0, width: 0, height: h)
        wash.colors = [rgb("#4ade80", 0.28), rgb("#4ade80", 0.08), rgb("#4ade80", 0)]
        wash.locations = [0, 0.45, 0.9]
        wash.startPoint = CGPoint(x: 0.5, y: 0)
        wash.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(wash)

        neon.anchorPoint = .zero
        neon.position = .zero
        neon.bounds = CGRect(x: 0, y: 0, width: 0, height: nh)
        neon.colors = [rgb("#15803d"), rgb("#22c55e"), rgb("#86efac")]
        neon.locations = [0, 0.7, 1]
        neon.startPoint = CGPoint(x: 0, y: 0.5)
        neon.endPoint = CGPoint(x: 1, y: 0.5)
        neon.cornerRadius = nh / 2
        neon.shadowColor = rgb("#4ade80")
        neon.shadowOpacity = 0.9
        neon.shadowRadius = 6
        neon.shadowOffset = .zero
        layer?.addSublayer(neon)

        head.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        head.cornerRadius = 3
        head.position = CGPoint(x: 0, y: nh / 2)
        head.backgroundColor = rgb("#f0fdf4")
        head.shadowColor = rgb("#4ade80")
        head.shadowOpacity = 1
        head.shadowRadius = 7
        head.shadowOffset = .zero
        layer?.addSublayer(head)

        // Décompte : capsule sombre discrète, chiffres verts lumineux, point qui respire.
        badge.backgroundColor = rgb("#020a05", 0.82)
        badge.borderColor = rgb("#4ade80", 0.3)
        badge.borderWidth = 1
        dot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        dot.cornerRadius = 3
        dot.backgroundColor = rgb("#4ade80")
        dot.shadowColor = rgb("#4ade80")
        dot.shadowOpacity = 1
        dot.shadowRadius = 4
        dot.shadowOffset = .zero
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 1.2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse, forKey: "pulse")
        label.font = Self.font
        label.fontSize = Self.font.pointSize
        label.foregroundColor = rgb("#4ade80")
        label.shadowColor = rgb("#22c55e")
        label.shadowOpacity = 0.9
        label.shadowRadius = 4
        label.shadowOffset = .zero
        label.alignmentMode = .left
        label.contentsScale = scale
        badge.addSublayer(dot)
        badge.addSublayer(label)
        badge.isHidden = h < 16
        layer?.addSublayer(badge)

        animate(from: 0, over: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCountdown(_ text: String) {
        guard text != label.string as? String else { return }
        let h = bounds.height
        let size = (text as NSString).size(withAttributes: [.font: Self.font])
        let th = ceil(size.height), tw = ceil(size.width)
        let bh = max(16, h - 8), pad: CGFloat = 9, gap: CGFloat = 6
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        label.string = text
        let bw = pad + 6 + gap + tw + pad
        // Centré dans la barre des menus, ou juste après l'encoche s'il y en a une.
        let x = notchRight.map { $0 + 8 } ?? ((bounds.width - bw) / 2).rounded()
        badge.frame = CGRect(x: x, y: (h - bh) / 2 + 1, width: bw, height: bh)
        badge.cornerRadius = bh / 2
        dot.position = CGPoint(x: pad + 3, y: bh / 2)
        label.frame = CGRect(x: pad + 6 + gap, y: (bh - th) / 2, width: tw + 2, height: th)
        CATransaction.commit()
    }

    /// Place la barre à `progress` (0…1) puis la fait glisser linéairement jusqu'au bout en `duration` secondes.
    func animate(from progress: Double, over duration: TimeInterval) {
        let w = bounds.width
        let from = w * max(0, min(1, progress))
        let to = duration > 0 ? w : from
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [wash, neon, head] { l.removeAnimation(forKey: "progress") }
        wash.bounds.size.width = to          // valeurs finales
        neon.bounds.size.width = to
        head.position.x = to
        head.isHidden = to <= 0
        if duration > 0, from < w {
            for (layer, key) in [(wash, "bounds.size.width"), (neon, "bounds.size.width"), (head, "position.x")] as [(CALayer, String)] {
                let a = CABasicAnimation(keyPath: key)
                a.fromValue = from
                a.toValue = w
                a.duration = duration
                a.timingFunction = CAMediaTimingFunction(name: .linear)
                layer.add(a, forKey: "progress")
            }
        }
        CATransaction.commit()
    }
}

// MARK: - Vues

extension Color {
    /// Couleur du timer : barre des menus, pastille, bandeau et grande barre.
    static let focus = Color(hex: "#22c55e")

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

/// Grande barre aux couleurs du projet : elle se remplit sur le focus (ou un cycle Pomodoro), chrono au centre.
struct TimerBar: View {
    @ObservedObject var clock: Clock
    let color: Color

    var body: some View {
        let s = clock.elapsedSeconds
        let progress = clock.progress
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 6) {
            ZStack {
                shape.fill(color.opacity(0.3))
                GeometryReader { g in
                    Rectangle().fill(color.gradient).frame(width: g.size.width * progress)
                }
                Text(clock.label(seconds: true))
                    .font(.system(size: 38, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .frame(height: 84)
            .clipShape(shape)
            .overlay(shape.strokeBorder(color.opacity(0.6), lineWidth: 1))
            HStack {
                if let total = clock.focusSeconds, let end = clock.end {
                    Text("Focus \(total / 60) min · écoulé \(Clock.format(s, seconds: false))")
                    Spacer()
                    Text("fin à \(end.formatted(date: .omitted, time: .shortened))")
                } else {
                    Text("🍅 × \(s / Clock.cycle)")
                    Spacer()
                    Text("\((Clock.cycle - s % Clock.cycle + 59) / 60) min avant la pause")
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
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
    @AppStorage("focusMinutes") private var focusMinutes = 25   // 0 = chrono libre
    static let durations = [15, 25, 45, 60, 90]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let a = store.active {
                VStack(alignment: .leading, spacing: 3) {
                    Text(a.title).font(.headline).lineLimit(2)
                    ProjectDot(project: store.project(a.project_id))
                }
                TimerBar(clock: store.clock,
                         color: .focus)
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
                Picker("Durée", selection: $focusMinutes) {
                    Text("Libre (sans fin)").tag(0)
                    ForEach(Self.durations, id: \.self) { m in Text("Focus \(m) min").tag(m) }
                }
                Button(action: startNew) {
                    Label(focusMinutes > 0 ? "Focus \(focusMinutes) min" : "Démarrer", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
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
                            let m = focusMinutes
                            Task { await store.start(description: e.description ?? "", projectId: e.project_id, tags: e.tags ?? [], focusMinutes: m) }
                        } label: { Image(systemName: "play.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                        .help(focusMinutes > 0 ? "Relancer en focus \(focusMinutes) min" : "Relancer")
                    }
                }
            }
        }
    }

    func startNew() {
        let d = description, p = projectId, m = focusMinutes
        description = ""
        Task { await store.start(description: d, projectId: p, focusMinutes: m) }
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

/// Pastille colorée de la barre des menus : couleur du projet, remplie selon le cycle Pomodoro.
struct MenuBarPill: View {
    let text: String
    let color: Color
    let progress: Double

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            shape.fill(color.opacity(0.45))
            GeometryReader { g in
                Rectangle().fill(color).frame(width: g.size.width * progress)
            }
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
        }
        .frame(width: 58, height: 18)
        .clipShape(shape)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: Store
    @ObservedObject var clock: Clock

    var body: some View {
        if store.active != nil {
            let color = Color.focus
            Image(nsImage: Self.render(MenuBarPill(
                text: clock.label(seconds: false),
                color: color,
                progress: clock.progress)))
        } else {
            Image(systemName: "timer")
        }
    }

    /// La barre des menus affiche les vues en monochrome : on passe par une image non « template » pour garder la couleur.
    @MainActor static func render(_ view: some View) -> NSImage {
        let r = ImageRenderer(content: view)
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        let img = r.nsImage ?? NSImage()
        img.isTemplate = false
        return img
    }
}

@main
struct SolidtimeBarApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            MenuBarLabel(store: store, clock: store.clock)
        }
        .menuBarExtraStyle(.window)
    }
}
