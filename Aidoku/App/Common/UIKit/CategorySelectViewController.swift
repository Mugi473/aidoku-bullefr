//
//  CategorySelectViewController.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 5/25/22.
//

import UIKit
import AidokuRunner

class CategorySelectViewController: UITableViewController {
    let manga: AidokuRunner.Manga

    var categories: [String] = []
    var selectedCategories: [String] = []

    init(manga: AidokuRunner.Manga) {
        self.manga = manga
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = NSLocalizedString("CATEGORIES")

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(addCategory))

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "UITableViewCell")

        Task {
            (categories, selectedCategories) = await CoreDataManager.shared.container.performBackgroundTask { context in
                let categories = CoreDataManager.shared.getCategoryTitles(context: context)
                let inLibrary = CoreDataManager.shared.hasLibraryManga(
                    mangaId: self.manga.identifier,
                    context: context
                )
                let selectedCategories: [String] = if inLibrary {
                    CoreDataManager.shared.getCategories(
                        mangaId: self.manga.identifier,
                        context: context
                    )
                    .compactMap { $0.title }
                } else {
                    []
                }
                return (categories, selectedCategories)
            }
            tableView.reloadData()
        }
    }

    @objc func close() {
        dismiss(animated: true)
    }

    @objc func addCategory() {
        close()
        Task {
            let inLibrary = await CoreDataManager.shared.container.performBackgroundTask { context in
                CoreDataManager.shared.hasLibraryManga(
                    mangaId: self.manga.identifier,
                    context: context
                )
            }
            if !inLibrary {
                await MangaManager.shared.addToLibrary(
                    manga: manga,
                    chapters: manga.chapters ?? [],
                    fetchMangaDetails: true
                )
            }
            await MangaManager.shared.setCategories(
                mangaId: manga.identifier,
                categories: selectedCategories
            )
        }
    }
}

// MARK: - Table View Data Source
extension CategorySelectViewController {
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? categories.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? "Sans catégorie cochée, la série va dans « Par défaut »." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "UITableViewCell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            content.text = categories[indexPath.row]
            cell.accessoryType = selectedCategories.contains(categories[indexPath.row]) ? .checkmark : .none
        } else {
            content.text = "Nouvelle catégorie…"
            content.image = UIImage(systemName: "plus")
            content.textProperties.color = .tintColor
            cell.accessoryType = .none
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else {
            return CategoryPrompt.present(from: self) { [weak self] title in
                guard let self else { return }
                if !categories.contains(title) { categories.append(title) }
                if !selectedCategories.contains(title) { selectedCategories.append(title) }
                self.tableView.reloadData()
            }
        }
        let title = categories[indexPath.row]
        if let index = selectedCategories.firstIndex(of: title) {
            selectedCategories.remove(at: index)
        } else {
            selectedCategories.append(title)
        }
        tableView.reloadRows(at: [indexPath], with: .none)
    }
}
