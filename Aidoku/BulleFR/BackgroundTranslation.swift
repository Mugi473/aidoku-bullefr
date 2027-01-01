//
//  BackgroundTranslation.swift
//  Yomibulle
//
//  Laisse la traduction demandée se poursuivre quand l'app passe en arrière-plan, et prévient quand c'est prêt.
//

import BackgroundTasks
import UIKit
import UserNotifications

@MainActor
enum BackgroundTranslation {
    static let onKey = "Yomibulle.appFermee"
    private static let reportKey = "Yomibulle.appFermeePassages"
    private nonisolated static let identifier = (Bundle.main.bundleIdentifier ?? "") + ".translation"

    static var isSupported: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    static var isOn: Bool { isSupported && UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }

    /// Tâche acceptée par iOS. `BGContinuedProcessingTask`, gardée sans type pour les anciens iOS.
    private static var task: BGTask?
    private static var isRegistered = false
    /// Pages finies pendant que l'app était en arrière-plan.
    private static var pages = 0
    private static var leftAt: Date?
    private static var last: (done: Double, step: Double, title: String, date: Date) = (0, 0.01, "", Date())
    /// Avancement montré à iOS, de 0 à 1.
    private static var shown = 0.0
    private static var ticker: Task<Void, Never>?
    private static var isWatching = false

    /// Les dix derniers passages en arrière-plan, le plus récent d'abord.
    static var reports: [String] { UserDefaults.standard.stringArray(forKey: reportKey) ?? [] }

    private static func note(_ text: String) {
        let date = Date().formatted(.dateTime.day().month(.abbreviated).hour().minute())
        UserDefaults.standard.set(Array((["\(date) : \(text)"] + reports).prefix(10)), forKey: reportKey)
    }

    /// L'app est à l'écran, ou iOS la laisse travailler.
    static var canWork: Bool { UIApplication.shared.applicationState == .active || task != nil }

    static func waitUntilAllowed() async {
        while !canWork { try? await Task.sleep(nanoseconds: 1_000_000_000) }
    }

    static func waitForReturn() async {
        while UIApplication.shared.applicationState != .active { try? await Task.sleep(nanoseconds: 1_000_000_000) }
    }

    /// Le lancement doit suivre une demande faite dans l'app : iOS refuse sinon.
    static func begin(_ subtitle: String, isAgain: Bool = false) {
        watch()
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, *), isOn, task == nil, !ProcessInfo.processInfo.isMacCatalystApp else { return }
        register()
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Traduction en cours", subtitle: subtitle)
        Task {
            do {
                try await BGTaskScheduler.shared.submit(request: request)
            } catch {
                LogManager.logger.error("Traduction en arrière-plan refusée : \(error)")
                if !isAgain { note("refusé par iOS") }
            }
        }
        #endif
    }

    #if !targetEnvironment(simulator)
    @available(iOS 26.0, *)
    private static func register() {
        guard !isRegistered else { return }
        isRegistered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { @Sendable task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            task.expirationHandler = {
                Task { @MainActor in
                    guard self.task === task else { return }
                    report((ChapterTranslator.shared.needsScreen ? "arrêté par iOS" : "arrêté par iOS, le PC continue seul") + context)
                    self.task = nil
                }
                task.setTaskCompleted(success: false)
            }
            Task { @MainActor in
                guard ChapterTranslator.shared.isRunning else { return task.setTaskCompleted(success: true) }
                self.task = task
                keepMoving()
            }
        }
    }
    #endif

    /// `step` : part du travail que représente une page.
    static func update(done: Double, step: Double, title: String) {
        guard done != last.done || title != last.title else { return }
        last = (done, step, title, Date())
        showProgress(withTitle: true)
    }

    /// iOS arrête une tâche sans avancée depuis une trentaine de secondes. Or une IA lourde peut garder un groupe de pages,
    /// une relecture ou un résumé plus longtemps : entre deux étapes, l'avancement monte doucement vers la suivante, sans l'atteindre ni
    /// jamais reculer. Après quatre minutes sans rien de fini, il s'arrête : la tâche est vraiment bloquée.
    private static func showProgress(withTitle: Bool = false) {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
        let goal = min(last.done + last.step * 0.95, 0.999)
        if shown < last.done { shown = min(last.done, 0.999) }
        if last.date.timeIntervalSinceNow > -240, shown < goal { shown += (goal - shown) * 0.03 }
        task.progress.totalUnitCount = 10_000_000
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(shown * 10_000_000))
        if withTitle { task.updateTitle("Traduction en cours", subtitle: last.title) }
        #endif
    }

    private static func keepMoving() {
        ticker?.cancel()
        shown = 0
        last.date = Date()
        ticker = Task {
            while !Task.isCancelled, task != nil {
                showProgress()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Ce qui aide à comprendre un arrêt : iOS n'en donne pas la raison.
    private static var context: String {
        let still = Int(-last.date.timeIntervalSinceNow)
        let heat = switch ProcessInfo.processInfo.thermalState {
            case .serious, .critical: ", appareil très chaud"
            case .fair: ", appareil tiède"
            default: ""
        }
        return " (rien de fini depuis \(still) s\(heat))"
    }

    /// Prévenu des allers et retours de l'app, une fois pour toutes.
    private static func watch() {
        guard !isWatching else { return }
        isWatching = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if ChapterTranslator.shared.isRunning { leftAt = Date(); pages = 0 } }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if leftAt != nil { report("retour dans l'app") }
                // iOS avait arrêté la tâche : sans nouvelle demande, quitter l'app une deuxième fois mettrait tout en pause
                if task == nil, let work = ChapterTranslator.shared.requestedTitle { begin(work, isAgain: true) }
            }
        }
    }

    static func pageDone() {
        if leftAt != nil { pages += 1 }
    }

    static func end() {
        guard let task else { return }
        if leftAt != nil { report("terminé") }
        self.task = nil
        task.setTaskCompleted(success: true)
    }

    private static func report(_ end: String) {
        let seconds = leftAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let time = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        // jamais mis en arrière-plan : rien à raconter
        if leftAt != nil {
            let model = ChapterTranslator.shared.items.first { $0.phase == .running }?.model ?? QualityMode.translator ?? TranslationRelay.ahead ?? TranslationCenter.shared.relay ?? TranslationEngine.shared.selected
            note("\(pages) page\(pages > 1 ? "s" : "") en \(time), \(TranslationRelay.name(model)), \(end)")
        }
        leftAt = nil
        pages = 0
    }

    // MARK: Notification

    static func askForNotifications() {
        #if !targetEnvironment(simulator)
        Task { _ = await NotificationManager.shared.requestAuthorization() }
        #endif
    }

    static func notify(_ chapters: [(series: String, chapter: String)], failures: Int) {
        guard let first = chapters.first else { return }
        // à l'écran, un seul chapitre se voit déjà
        guard UIApplication.shared.applicationState != .active || chapters.count > 1 else { return }
        let content = UNMutableNotificationContent()
        let series = Set(chapters.map(\.series))
        content.title = series.count == 1 ? first.series : "\(series.count) séries traduites"
        content.body = (chapters.count == 1 ? "\(first.chapter) est prêt en français." : "\(chapters.count) chapitres sont prêts en français.")
            + (failures == 0 ? "" : " \(failures) à reprendre.")
        content.sound = .default
        content.threadIdentifier = "traductions"
        UNUserNotificationCenter.current().add(.init(identifier: "traduction.\(UUID().uuidString)", content: content, trigger: nil))
    }
}
