//
//  YomibulleVersion.swift
//  Yomibulle
//
//  Numéro de Yomibulle, et numéro d'Aidoku dont elle est dérivée.
//

import Foundation

enum YomibulleVersion {
    /// Le même sur iPad, iPhone et PC.
    static var name: String {
        let text = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        // « 1.5.0 » se lit « 1.5 »
        return text.components(separatedBy: ".").count == 3 && text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    /// Les sources, les sauvegardes et les migrations comparent leur version à celle d'Aidoku.
    static let aidoku = "0.9.1"
    static let page = "https://github.com/Mugi473/yomibulle"
    static let origin = "https://github.com/Aidoku/Aidoku"
}
