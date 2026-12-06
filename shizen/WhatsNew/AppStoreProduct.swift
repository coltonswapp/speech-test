//
//  AppStoreProduct.swift
//  shizen
//
//  Apple App Store numeric ID. Empty until the app exists on the store.
//  Fill `SHIZEN_APP_STORE_ID` in Info.plist (or this fallback) to enable
//  “Write a review” (`https://apps.apple.com/app/id{ID}?action=write-review`).
//

import Foundation

enum AppStoreProduct {
    /// Info.plist key for the numeric App Store ID. Leave the value empty until one exists.
    static let infoPlistKey = "SHIZEN_APP_STORE_ID"

    /// Fallback when the plist key is missing. Keep empty until the listing exists.
    static let appStoreIDConstant = ""

    static var appStoreID: String {
        let fromPlist = (Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromPlist.isEmpty { return fromPlist }
        return appStoreIDConstant.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var writeReviewURL: URL? {
        let id = appStoreID
        guard !id.isEmpty else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(id)?action=write-review")
    }
}
