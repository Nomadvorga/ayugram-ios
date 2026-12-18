import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import MessageUI
import TelegramPresentationData
import AccountContext
import ShareController
import AlertUI
import PresentationDataUtils
import SearchUI

public class InviteContactsController: ViewController, MFMessageComposeViewControllerDelegate, UINavigationControllerDelegate {
    private let context: AccountContext
    private let pluginInviteContactsIdentity = UUID()
    private var pluginInviteContactsDidAppear = false
    private var pluginInviteContactsWasObserved = false
    
    private var contactsNode: InviteContactsControllerNode {
        return self.displayNode as! InviteContactsControllerNode
    }
    
    private var _ready = Promise<Bool>()
    override public var ready: Promise<Bool> {
        return self._ready
    }
    
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?
    
    private var composer: MFMessageComposeViewController?
    
    private var searchContentNode: NavigationBarSearchContentNode?
    
    public init(context: AccountContext) {
        self.context = context
        
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.presentationData))
        
        self._hasGlassStyle = true
        self.navigationPresentation = .modal
        
        self.statusBar.statusBarStyle = self.presentationData.theme.rootController.statusBarStyle.style
        
        self.title = self.presentationData.strings.Contacts_InviteFriends
        
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: self.presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        
        self.scrollToTop = { [weak self] in
            if let strongSelf = self {
                if let searchContentNode = strongSelf.searchContentNode {
                    searchContentNode.updateExpansionProgress(1.0, animated: true)
                }
                strongSelf.contactsNode.scrollToTop()
            }
        }
        
        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] presentationData in
            if let strongSelf = self {
                let previousTheme = strongSelf.presentationData.theme
                let previousStrings = strongSelf.presentationData.strings
                
                strongSelf.presentationData = presentationData
                
                if previousTheme !== presentationData.theme || previousStrings !== presentationData.strings {
                    strongSelf.updateThemeAndStrings()
                }
            }
        }).strict()
        
        self.searchContentNode = NavigationBarSearchContentNode(theme: self.presentationData.theme, placeholder: self.presentationData.strings.Common_Search, activate: { [weak self] in
            self?.activateSearch()
        })
        self.searchContentNode?.setIsEnabled(false)
        self.navigationBar?.setContentNode(self.searchContentNode, animated: false)
    }
    
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.presentationDataDisposable?.dispose()
        if self.pluginInviteContactsWasObserved {
            // The controller's actual deallocation is the destruction observer
            // point. Only values escape; never expose or retain the dying self.
            NotificationCenter.default.post(name: Notification.Name("AyuPluginScreenVisibility"), object: nil, userInfo: [
                "kind": "invite_contacts", "phase": "destroyed", "identity": self.pluginInviteContactsIdentity,
                "account_key": self.context.account.id.int64
            ])
        }
    }
    
    private func updateThemeAndStrings() {
        self.statusBar.statusBarStyle = self.presentationData.theme.rootController.statusBarStyle.style
        self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: self.presentationData), transition: .immediate)
        self.searchContentNode?.updateThemeAndPlaceholder(theme: self.presentationData.theme, placeholder: self.presentationData.strings.Common_Search)
        self.title = self.presentationData.strings.Contacts_InviteFriends
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: self.presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        self.updateRightBarButtonItem()
    }
    
    private func updateRightBarButtonItem() {
        let currentContacts = self.contactsNode.currentSortedContacts.with { $0 }
        let title: String
        if self.contactsNode.selectionState.selectedContactIndices.count == currentContacts?.count {
            title = self.presentationData.strings.Contacts_DeselectAll
        } else {
            title = self.presentationData.strings.Contacts_SelectAll
        }
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: title, style: .plain, target: self, action: #selector(self.selectAllPressed))
    }
    
    override public func loadDisplayNode() {
        self.displayNode = InviteContactsControllerNode(context: self.context)
        self._ready.set(self.contactsNode.ready)
        
        self.contactsNode.navigationBar = self.navigationBar
        
        self.contactsNode.loadedContacts = { [weak self] in
            if let strongSelf = self {
                self?.searchContentNode?.setIsEnabled(true)
                
                strongSelf.updateRightBarButtonItem()
            }
        }
        
        self.contactsNode.requestDeactivateSearch = { [weak self] in
            self?.deactivateSearch()
        }
        
        self.contactsNode.requestActivateSearch = { [weak self] in
            self?.activateSearch()
        }
        
        self.contactsNode.requestShareTelegram = { [weak self] in
            if let strongSelf = self {
                let url = strongSelf.presentationData.strings.InviteText_URL
                let body = strongSelf.presentationData.strings.InviteText_SingleContact(url).string
                presentExternalShare(context: strongSelf.context, text: body, parentController: strongSelf)
                
                strongSelf.contactsNode.listNode.clearHighlightAnimated(true)
            }
        }
        
        self.contactsNode.requestShare = { [weak self] numbers in
            let recipients: [String] = Array(numbers.map {
                return $0.0.phoneNumbers.map { $0.value }
            }.joined())
            
            let f: () -> Void = {
                if let strongSelf = self, MFMessageComposeViewController.canSendText() {
                    let composer = MFMessageComposeViewController()
                    composer.messageComposeDelegate = strongSelf
                    composer.recipients = Array(Set(recipients))
                    let url = strongSelf.presentationData.strings.InviteText_URL
                    var body = strongSelf.presentationData.strings.InviteText_SingleContact(url).string
                    if numbers.count == 1, numbers[0].1 > 0 {
                        body = strongSelf.presentationData.strings.InviteText_ContactsCountText(numbers[0].1)
                        body = body.replacingOccurrences(of: "{url}", with: url)
                    }
                    composer.body = body
                    strongSelf.composer = composer
                    if let window = strongSelf.view.window {
                        window.rootViewController?.present(composer, animated: true)
                    }
                }
            }
            
            if recipients.count < 100 {
                f()
            } else if let strongSelf = self {
                strongSelf.present(textAlertController(context: strongSelf.context, title: nil, text: strongSelf.presentationData.strings.Invite_LargeRecipientsCountWarning, actions: [TextAlertAction(type: .genericAction, title: strongSelf.presentationData.strings.Common_Cancel, action: {}), TextAlertAction(type: .defaultAction, title: strongSelf.presentationData.strings.Common_OK, action: f)]), in: .window(.root))
            }
        }
        
        self.contactsNode.selectionChanged = { [weak self] in
            self?.updateRightBarButtonItem()
        }
        
        self.contactsNode.listNode.visibleContentOffsetChanged = { [weak self] offset, _ in
            if let strongSelf = self, let searchContentNode = strongSelf.searchContentNode {
                searchContentNode.updateListVisibleContentOffset(offset)
            }
        }
        
        self.contactsNode.listNode.didEndScrolling = { [weak self] _ in
            if let strongSelf = self, let searchContentNode = strongSelf.searchContentNode {
                let _ = fixNavigationSearchableListNodeScrolling(strongSelf.contactsNode.listNode, searchNode: searchContentNode)
            }
        }
        
        self.displayNodeDidLoad()
    }
    
    /// Re-observe only an already settled native appearance after app, lock or
    /// account invalidation, without loading a view or invoking lifecycle methods.
    @MainActor public func ayuPluginRecaptureVisibleAppearance(account: AccountContext) {
        guard self.context === account, self.pluginInviteContactsDidAppear, self.isNodeLoaded,
              let view = self.viewIfLoaded, view.window != nil, !view.isHidden, view.alpha > 0.01,
              self.transitionCoordinator == nil, !self.isBeingPresented, !self.isBeingDismissed,
              !self.isMovingToParent, !self.isMovingFromParent else { return }
        self.pluginInviteContactsVisibility("appeared")
    }

    private func pluginInviteContactsVisibility(_ phase: String) {
        let shared = self.context.sharedContext
        guard self.isNodeLoaded, shared.applicationBindings.isMainApp,
              phase == "appeared" || self.pluginInviteContactsWasObserved else { return }
        var permitted = false
        (combineLatest(shared.activeAccountContexts, shared.appLockContext.isPasscodeLocked,
                       shared.applicationBindings.applicationInForeground, shared.applicationBindings.applicationIsActive)
        |> take(1)).start(next: { accounts, locked, foreground, active in
            permitted = !locked && foreground && active && accounts.primary === self.context
        }).dispose()
        guard permitted else { return }
        if phase == "appeared" { self.pluginInviteContactsWasObserved = true }
        NotificationCenter.default.post(name: Notification.Name("AyuPluginScreenVisibility"), object: self, userInfo: [
            "kind": "invite_contacts", "phase": phase, "identity": self.pluginInviteContactsIdentity,
            "account_key": self.context.account.id.int64
        ])
    }

    override public func viewWillAppear(_ animated: Bool) {
        self.pluginInviteContactsDidAppear = false
        super.viewWillAppear(animated)
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.pluginInviteContactsDidAppear = true
        // The existing screen contract maps this settled native appearance to
        // onResume and onBecomeFullyVisible: separate AFTER-only void() observers.
        self.pluginInviteContactsVisibility("appeared")
    }

    override public func viewWillDisappear(_ animated: Bool) {
        self.pluginInviteContactsDidAppear = false
        super.viewWillDisappear(animated)
        self.pluginInviteContactsVisibility("leaving")
    }
    
    override public func viewDidDisappear(_ animated: Bool) {
        self.pluginInviteContactsDidAppear = false
        super.viewDidDisappear(animated)
        self.pluginInviteContactsVisibility("disappeared")
    }
    
    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        
        self.contactsNode.containerLayoutUpdated(layout, navigationBarHeight: self.cleanNavigationHeight, actualNavigationBarHeight: self.navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
    }
    
    private func activateSearch() {
        if self.displayNavigationBar {
            if let scrollToTop = self.scrollToTop {
                scrollToTop()
            }
            if let searchContentNode = self.searchContentNode {
                self.contactsNode.activateSearch(placeholderNode: searchContentNode.placeholderNode)
            }
            self.setDisplayNavigationBar(false, transition: .animated(duration: 0.5, curve: .spring))
        }
    }
    
    private func deactivateSearch() {
        if !self.displayNavigationBar {
            self.setDisplayNavigationBar(true, transition: .animated(duration: 0.5, curve: .spring))
            if let searchContentNode = self.searchContentNode {
                self.contactsNode.deactivateSearch(placeholderNode: searchContentNode.placeholderNode)
            }
        }
    }
    
    @objc func selectAllPressed() {
        self.contactsNode.selectAll()
    }
    
    @objc public func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        self.composer = nil
        
        controller.dismiss(animated: true, completion: nil)
        
        guard case .sent = result else {
            return
        }
        
        self.contactsNode.selectionState = self.contactsNode.selectionState.withClearedSelection()
    }
}
