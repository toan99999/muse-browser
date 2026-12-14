//
//  AppProfile.swift
//  Reynard
//
//  Phase 1A app parity (GPT round 4, §7.1): minimal single-purpose app
//  configuration. MuSe and ChatGPT share the Reynard shell; each fork
//  differs only in `startURL`. Nothing here changes the Bundle ID, app
//  container, app group or URL scheme.
//

import Foundation

/// Minimal single-purpose app configuration.
///
/// The fork is an app shell for one origin, not a general-purpose browser.
/// `isSinglePurpose` gates the Phase 1A UI trimming: the Homepage never
/// presents, new-tab/bookmark/history/reader items leave the regular
/// toolbar, and Library shows only Settings and Downloads. TabOverview
/// stays on the toolbar (restored 2026-12-14) and is also reachable from
/// the Library menu as "Open Sessions".
enum AppProfile {
    /// This fork is a single-purpose app shell.
    static let isSinglePurpose = true

    /// Origin URL opened on a fresh tab / fresh install.
    static let startURL = "https://muse.ai"

    /// Toolbar items hidden from the regular UI in single-purpose mode.
    /// The items stay in the `ToolbarItem` enum and in stored preferences;
    /// they are filtered out wherever the toolbar is configured or rendered,
    /// so an old stored configuration cannot bring them back.
    static let hiddenToolbarItems: Set<ToolbarItem> = [
        .newTab, .reader, .history, .bookmarks, .addBookmark,
    ]

    /// Library sections hidden from the regular UI in single-purpose mode.
    static let hiddenLibrarySections: Set<LibrarySection> = [.bookmarks, .history]

    static func filterToolbarItems(_ items: [ToolbarItem]) -> [ToolbarItem] {
        guard isSinglePurpose else { return items }
        return items.filter { !hiddenToolbarItems.contains($0) }
    }

    static func filterLibrarySections(_ sections: [LibrarySection]) -> [LibrarySection] {
        guard isSinglePurpose else { return sections }
        return sections.filter { !hiddenLibrarySections.contains($0) }
    }

    /// Maps a requested Library section to the section actually shown in
    /// single-purpose mode: a hidden section (.bookmarks, .history) falls
    /// back to Settings. Idempotent — an already-visible section (or any
    /// section outside single-purpose mode) passes through unchanged.
    /// Every Library entry point (presentLibrary, toggleLibrary, and the
    /// Library/sidebar toggleSection/showSection implementations) routes
    /// through this one function, so the fallback policy lives in exactly
    /// one place.
    static func effectiveLibrarySection(_ section: LibrarySection) -> LibrarySection {
        guard isSinglePurpose, hiddenLibrarySections.contains(section) else { return section }
        return .settings
    }

    /// `startsEditingBookmarks` only applies when the effective section
    /// really is Bookmarks; a hidden Bookmarks request falls back to
    /// Settings, and the editing flag must not leak into that fallback.
    static func effectiveStartsEditingBookmarks(for section: LibrarySection, startsEditingBookmarks: Bool) -> Bool {
        startsEditingBookmarks && effectiveLibrarySection(section) == .bookmarks
    }
}
