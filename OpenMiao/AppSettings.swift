//
//  AppSettings.swift
//  OpenMiao
//
//  Created by megabits on 2026/12/29.
//

import Foundation
import PaperangKit

nonisolated enum AppSettings {
    enum Key {
        static let feedDistanceMm = "printer.feedDistanceMm"
        static let verboseLogging = "debug.verboseLogging"
        static let printTextLastText = "printText.lastText"
        static let printTextFontSize = "printText.fontSize"
        static let printTextIsBold = "printText.isBold"
    }

    static let allowedFeedDistanceRange = 0...250

    static func feedDistanceMm(
        for model: PrinterModel,
        defaults: UserDefaults = .standard
    ) -> Int {
        guard let stored = defaults.object(forKey: Key.feedDistanceMm) as? Int else {
            return model.defaultFeedDistanceMm
        }
        return min(max(stored, allowedFeedDistanceRange.lowerBound), allowedFeedDistanceRange.upperBound)
    }

    static func isVerboseLoggingEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: Key.verboseLogging)
    }
}
