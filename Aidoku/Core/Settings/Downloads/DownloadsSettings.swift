//
//  DownloadsSettings.swift
//  Aidoku
//
//  Created by skitty on 8/29/26.
//

struct DownloadsSettings: Sendable {
    var keys: [any SettingsDefault] {
        [
            compress,
            parallel,
            background,
            downloadOnlyOnWifi,
            deleteDownloadAfterReading,
            newChapters,
            newChapterCategories,
            whileReading
        ]
    }

    let compress = SettingsKey<Bool>("Downloads.compress", default: true)
    let parallel = SettingsKey<Bool>("Downloads.parallel", default: true)
    let background = SettingsKey<Bool>("Downloads.background", default: true)

    let downloadOnlyOnWifi = SettingsKey<Bool>("Library.downloadOnlyOnWifi", default: false)
    let deleteDownloadAfterReading = SettingsKey<Bool>("Library.deleteDownloadAfterReading", default: false)

    /// Yomibulle : nouveaux chapitres trouvés par la mise à jour de la bibliothèque.
    let newChapters = SettingsKey<Bool>("Yomibulle.telechargeNouveaux", default: false)
    /// Vide : toutes les séries.
    let newChapterCategories = SettingsKey<[String]>("Yomibulle.telechargeCategories", default: [])
    /// Nombre de chapitres suivants à télécharger pendant la lecture.
    let whileReading = SettingsKey<String>("Yomibulle.telechargeEnLisant", default: "0")
}
