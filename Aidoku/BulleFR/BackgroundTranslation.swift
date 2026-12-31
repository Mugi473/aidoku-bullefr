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
    private static let reportKey = "Yomibulle.appFermeeRapport"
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

    static var lastReport: String? { UserDefaults.standard.string(forKey: reportKey) }

    /// L'app est à l'écran, ou iOS la laisse travailler.
    static var canWork: Bool { UIApplication.shared.applicationState == .active || task != nil }

    static func waitUntilAllowed() async {
        while !canWork { try? await Task.sleep(nanoseconds: 1_000_000_000) }
    }

    static func waitForReturn() async {
        while UIApplication.shared.applicationState != .active { try? await Task.sleep(nanoseconds: 1_000_000_000) }
    }

    /// Le lancement doit suivre une demande faite dans l'app : iOS refuse sinon.
    static func begin(_ subtitle: String) {
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, *), isOn, task == nil, !ProcessInfo.processInfo.isMacCatalystApp else { return }
        register()
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Traduction en cours", subtitle: subtitle)
        Task {
            do {
                try await BGTaskScheduler.shared.submit(request: request)
            } catch {
                LogManager.logger.error("Traduction en arrière-plan refusée : \(error)")
                UserDefaults.standard.set("Refusé par iOS", forKey: reportKey)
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
                    report("arrêté par iOS")
                    self.task = nil
                }
                task.setTaskCompleted(success: false)
            }
            Task { @MainActor in
                guard ChapterTranslator.shared.isRunning else { return task.setTaskCompleted(success: true) }
                pages = 0
                self.task = task
            }
        }
    }
    #endif

    static func update(done: Double, title: String) {
        if UIApplication.shared.applicationState == .background, leftAt == nil { leftAt = Date() }
        #if !targetEnvironment(simulator)
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(min(max(done, 0), 1) * 1000)
        task.updateTitle("Traduction en cours", subtitle: title)
        #endif
    }

    static func pageDone() {
        if UIApplication.shared.applicationState == .background { pages += 1 }
    }

    static func end() {
        guard let task else { return }
        if UIApplication.shared.applicationState != .active || pages > 0 { report("terminé") }
        self.task = nil
        task.setTaskCompleted(success: true)
    }

    private static func report(_ end: String) {
        let seconds = leftAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let time = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        UserDefaults.standard.set("\(pages) page\(pages > 1 ? "s" : "") en \(time), \(end)", forKey: reportKey)
        leftAt = nil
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
