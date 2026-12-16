import UIKit
import ComponentFlow
import PagerComponent
import TelegramPresentationData

// Shared by the account-backed keyboard and the simulator layout harness. Keep the harness on
// the production policy and constructor rather than a second set of panel sizes or hide rules.
func entityKeyboardPanelHideBehavior(isSearching: Bool, hidePanels: Bool, isExpanded: Bool, alwaysShowsTopPanel: Bool, mediaFolders: AyuMediaFoldersKeyboardConfiguration?) -> PagerComponentPanelHideBehavior {
    if isSearching {
        return .hide
    } else if hidePanels {
        return .disable
    } else if isExpanded || alwaysShowsTopPanel || mediaFolders?.collapseOnScroll == false {
        return .show
    } else {
        return .hideOnScroll
    }
}

extension EntityKeyboardTopContainerPanelComponent {
    static func keyboardPanel(theme: PresentationTheme, overflowHeight: CGFloat, hasExternalContainer: Bool, displayBackground: EntityKeyboardComponent.DisplayTopPanelBackground, containerInsets: UIEdgeInsets, mediaFolders: AyuMediaFoldersKeyboardConfiguration?) -> EntityKeyboardTopContainerPanelComponent {
        return EntityKeyboardTopContainerPanelComponent(
            theme: theme,
            overflowHeight: overflowHeight,
            topInset: hasExternalContainer ? 0.0 : 8.0,
            height: hasExternalContainer ? 34.0 : 40.0,
            sideStrips: entityKeyboardSideStrips(leftInset: containerInsets.left, rightInset: containerInsets.right),
            displayBackground: hasExternalContainer ? .none : displayBackground,
            mediaFolders: mediaFolders,
            folderSideInsets: (left: containerInsets.left, right: containerInsets.right)
        )
    }
}
