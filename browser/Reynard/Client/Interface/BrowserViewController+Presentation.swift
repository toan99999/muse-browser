//
//  BrowserViewController+Presentation.swift
//  Reynard
//
//  Created by Minh Ton on 16/6/26.
//

import UIKit

extension BrowserViewController {
    func presentShareSheet(
        items: [Any],
        sourceView: UIView,
        sourceRect: CGRect,
        applicationActivities: [UIActivity]? = nil,
        onActivityPerformed: ((UIActivity.ActivityType) -> Void)? = nil,
        completion: ((Bool, Error?) -> Void)? = nil
    ) {
        guard !items.isEmpty else {
            return
        }
        
        let activityController = UIActivityViewController(
            activityItems: items,
            applicationActivities: applicationActivities
        )
        if let popover = activityController.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceRect
        }
        
        if onActivityPerformed != nil || completion != nil {
            activityController.completionWithItemsHandler = { activityType, completed, _, error in
                if completed,
                   let activityType {
                    onActivityPerformed?(activityType)
                }
                
                completion?(completed, error)
            }
        }
        
        present(activityController, animated: true)
    }
    
    func presentContentModal(_ rootViewController: UIViewController) {
        let navigationController = ContentModalNavigationController(
            rootViewController: rootViewController
        ) { [weak self] in
            self?.requestContentKeyboardFocus()
        }
        
        navigationController.modalPresentationStyle = .pageSheet
        present(navigationController, animated: true)
    }
    
    func presentLibrary(
        // Phase 1A: the Library opens on Settings by default in
        // single-purpose mode (Bookmarks is hidden).
        initialSection: LibrarySection = .settings,
        startsEditingBookmarks: Bool = false
    ) {
        // Phase 1A (U06): never open the Library on a hidden section in
        // single-purpose mode — fall back to Settings. (Covers stale
        // callers such as the History/Bookmarks toolbar callbacks.) The
        // editing flag only survives when the effective section really is
        // Bookmarks; it must not leak into the Settings fallback.
        let effectiveSection = AppProfile.effectiveLibrarySection(initialSection)
        let effectiveStartsEditingBookmarks = AppProfile.effectiveStartsEditingBookmarks(
            for: initialSection,
            startsEditingBookmarks: startsEditingBookmarks
        )
        if browserLayout.interfaceIdiom == .pad,
           browserLayout.chromeMode == .pad {
            sidebarCoordinator.showSection(
                effectiveSection,
                startsEditingBookmarks: effectiveStartsEditingBookmarks
            )
            return
        }
        
        let libraryController = LibraryViewController(
            initialSection: effectiveSection,
            isPrivateMode: tabManager.selectedTab?.isPrivate == true,
            startsEditingBookmarks: effectiveStartsEditingBookmarks,
            onClose: { [weak self] in
                self?.dismiss(animated: true)
            }
        )
        presentContentModal(libraryController)
    }
    
    func toggleLibrary(section: LibrarySection) {
        // Phase 1A (U06): every toggle goes through the shared Library
        // mapping. A hidden section never toggles: it falls back to
        // *showing* Settings instead. Toggling would close an already-open
        // Settings — and the user never asked to toggle Settings, they
        // asked for a hidden section — so fallback selection and toggling
        // a visible, already-open section are deliberately different
        // paths. (Previously the iPad branch passed the raw section
        // straight to SidebarViewController.toggleSection, so a hidden
        // section actually opened on iPad.)
        let effectiveSection = AppProfile.effectiveLibrarySection(section)
        if browserLayout.interfaceIdiom == .pad,
           browserLayout.chromeMode == .pad {
            if effectiveSection != section {
                (splitViewController as? SidebarViewController)?.showSection(effectiveSection)
                return
            }
            (splitViewController as? SidebarViewController)?.toggleSection(effectiveSection)
            return
        }
        
        guard let navigationController = presentedViewController as? ContentModalNavigationController,
              let libraryController = navigationController.viewControllers.first as? LibraryViewController else {
            presentLibrary(initialSection: effectiveSection)
            return
        }
        
        if effectiveSection != section {
            libraryController.selectSection(effectiveSection)
            return
        }
        libraryController.toggleSection(effectiveSection)
    }
    
    func presentWebsiteSettings() {
        guard let selectedTab = tabManager.selectedTab,
              let urlString = selectedTab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString),
              let settingsController = SiteSettingsViewController(
                url: url,
                session: selectedTab.session,
                trackingProtection: sessionManager.trackingProtection
              ) else {
            return
        }
        
        presentContentModal(settingsController)
    }
    
    func presentBookmarkEditor(addToFavorites: Bool) {
        guard let selectedTab = tabManager.selectedTab,
              let urlString = selectedTab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString) else {
            return
        }
        
        let title = selectedTab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmarkController: EditBookmarkViewController
        if addToFavorites {
            bookmarkController = EditBookmarkViewController(
                title: title,
                url: url,
                limitsToFavorites: true
            )
        } else if let bookmark = BookmarkStore.shared.bookmark(savedFor: url) {
            bookmarkController = EditBookmarkViewController(bookmark: bookmark)
        } else {
            bookmarkController = EditBookmarkViewController(title: title, url: url)
        }
        
        presentContentModal(bookmarkController)
    }
    
    func presentOutdatedVersionAlertIfNeeded() {
        guard BrowserUpdates.shared.needsOutdatedVersionAlert,
              let window = view.window else {
            return
        }
        
        BrowserUpdates.shared.needsOutdatedVersionAlert = false
        let cancelButton = AlertPresenter.Button(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        
        guard !BrowserUpdates.shared.isUnsupported else {
            AlertPresenter.show(
                title: NSLocalizedString("No Longer Supported", comment: ""),
                message: NSLocalizedString("This version of Reynard Browser will not receive further updates. Some websites and features may stop working.", comment: ""),
                in: window,
                buttons: [cancelButton]
            )
            return
        }
        
        AlertPresenter.show(
            title: NSLocalizedString("Update Reynard Browser", comment: ""),
            message: NSLocalizedString("This version is out of date. Update to get the latest features, improvements, and fixes.", comment: ""),
            in: window,
            buttons: [
                cancelButton,
                AlertPresenter.Button(title: NSLocalizedString("Open Settings", comment: "")) { [weak self] in
                    self?.openSettingsFromOutdatedVersionAlert()
                },
            ]
        )
    }
    
    private func openSettingsFromOutdatedVersionAlert() {
        guard presentedViewController != nil else {
            openSettingsFromHomepage()
            return
        }
        
        dismiss(animated: true) { [weak self] in
            self?.openSettingsFromHomepage()
        }
    }
}
