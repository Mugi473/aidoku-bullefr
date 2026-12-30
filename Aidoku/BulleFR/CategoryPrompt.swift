//
//  CategoryPrompt.swift
//  Yomibulle
//
//  Créer une catégorie depuis n'importe quelle fenêtre de choix.
//

import UIKit

@MainActor
enum CategoryPrompt {
    /// Demande un nom, crée la catégorie si elle n'existe pas encore, puis rend son nom.
    static func present(from host: UIViewController, then: @escaping @MainActor (String) -> Void) {
        let alert = UIAlertController(title: "Nouvelle catégorie", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Nom"
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "Annuler", style: .cancel))
        alert.addAction(UIAlertAction(title: "Créer", style: .default) { [weak alert, weak host] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return }
            Task {
                if await create(title) {
                    then(title)
                } else {
                    let problem = UIAlertController(title: "Ce nom est déjà pris", message: "Choisis un autre nom.", preferredStyle: .alert)
                    problem.addAction(UIAlertAction(title: "OK", style: .cancel))
                    host?.present(problem, animated: true)
                }
            }
        })
        host.present(alert, animated: true)
    }

    /// Faux si le nom est celui d'un groupe de filtres, ou réservé par l'app.
    static func create(_ title: String) async -> Bool {
        guard title.lowercased() != "none" else { return false }
        let isUsable = await CoreDataManager.shared.container.performBackgroundTask { context in
            if let known = CoreDataManager.shared.getCategory(title: title, context: context) { return !known.group }
            CoreDataManager.shared.createCategory(title: title, context: context)
            do {
                try context.save()
                return true
            } catch {
                LogManager.logger.error("Nouvelle catégorie : \(error)")
                return false
            }
        }
        if isUsable { NotificationCenter.default.post(name: .updateCategories, object: nil) }
        return isUsable
    }
}
