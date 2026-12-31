//
//  ReadingMode.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/19/22.
//

enum ReadingMode: Int {
    case rtl = 1
    case ltr = 2
    case vertical = 3
    case webtoon = 4
    case continuous = 5
    case horizontalRtl = 6
    case horizontalLtr = 7

    init?(_ stringValue: String) {
        switch stringValue {
            case "rtl": self = .rtl
            case "ltr": self = .ltr
            case "vertical": self = .vertical
            case "webtoon": self = .webtoon
            case "continuous": self = .continuous
            case "horizontal-rtl": self = .horizontalRtl
            case "horizontal-ltr": self = .horizontalLtr
            default: return nil
        }
    }

    /// Pages côte à côte, sans coupure.
    var isStrip: Bool { self == .horizontalRtl || self == .horizontalLtr }

    /// La suite est à gauche.
    var isLeftward: Bool { self == .rtl || self == .horizontalRtl }
}
