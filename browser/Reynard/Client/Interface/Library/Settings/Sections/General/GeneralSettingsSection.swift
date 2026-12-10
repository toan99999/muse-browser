//
//  GeneralSettingsSection.swift
//  Reynard
//
//  Created by Minh Ton on 18/6/26.
//

import UIKit

struct GeneralSettingsSection {
    enum Row: CaseIterable {
        case addons
        case browsing
        case search
        case newTab
        case homepage
        case languages
        case appearance
    }
    
    /// Rows actually shown. In single-purpose mode the Search, New Tab and
    /// Homepage rows are hidden (Phase 1A): the preferences they edit are
    /// migrated by `Prefs.migrateAppParityPreferencesIfNeeded()` and must
    /// not be reachable to re-enable them. Every display/selection path
    /// below uses this one list — never index `Row.allCases` directly —
    /// so a tap can never open the wrong destination (GPT round 4, §4 P1.4).
    private var displayedRows: [Row] {
        if AppProfile.isSinglePurpose {
            return Row.allCases.filter { $0 != .search && $0 != .newTab && $0 != .homepage }
        }
        return Row.allCases
    }

    var rowCount: Int {
        return displayedRows.count
    }

    func cell(at index: Int) -> UITableViewCell {
        guard displayedRows.indices.contains(index) else {
            return UITableViewCell()
        }

        switch displayedRows[index] {
        case .addons:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Add-ons", comment: ""))
        case .browsing:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Browsing", comment: ""))
        case .search:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Search", comment: ""))
        case .newTab:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("New Tab", comment: ""))
        case .homepage:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Homepage", comment: ""))
        case .languages:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Languages", comment: ""))
        case .appearance:
            return SettingsViewUtils.disclosureCell(title: NSLocalizedString("Appearance", comment: ""))
        }
    }
    
    func selectRow(at index: Int, from viewController: UIViewController) {
        guard displayedRows.indices.contains(index) else {
            return
        }

        let destination: UIViewController
        switch displayedRows[index] {
        case .addons:
            destination = AddonsPreferencesViewController()
        case .browsing:
            destination = BrowsingPreferencesViewController()
        case .search:
            destination = SearchPreferencesViewController()
        case .newTab:
            destination = NewTabPreferencesViewController()
        case .homepage:
            destination = HomepagePreferencesViewController()
        case .languages:
            destination = LanguagesPreferencesViewController()
        case .appearance:
            destination = AppearancePreferencesViewController()
        }
        viewController.navigationController?.pushViewController(destination, animated: true)
    }
}
