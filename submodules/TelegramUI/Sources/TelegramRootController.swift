// MARK: AyuGram
import SGSimpleSettings
import SGSettingsUI
//
import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData
import AccountContext
import AccountUtils
import AyuPluginBridge
import ContactListUI
import CallListUI
import ChatListUI
import SettingsUI
import AppBundle
import DatePickerNode
import DebugSettingsUI
import TabBarUI
import WallpaperBackgroundNode
import ChatPresentationInterfaceState
import CameraScreen
import MediaEditorScreen
import LegacyComponents
import LegacyMediaPickerUI
import LegacyCamera
import ChatMediaSend
import ShareController
import AvatarNode
import LocalMediaResources
import ImageCompression
import TextFormat
import MediaEditor
import MediaEditorBottomControls
import PeerInfoScreen
import PeerInfoStoryGridScreen
import ShareWithPeersScreen
import ChatEmptyNode
import NewsScreen
import QrCodeUI
import AyuAtmosphericHost
import AyuAtmosphericUI

private class DetailsChatPlaceholderNode: ASDisplayNode, NavigationDetailsPlaceholderNode {
    private var presentationData: PresentationData
    private var presentationInterfaceState: ChatPresentationInterfaceState
    
    let wallpaperBackgroundNode: WallpaperBackgroundNode
    let emptyNode: ChatEmptyNode
    
    init(context: AccountContext) {
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationInterfaceState = ChatPresentationInterfaceState(chatWallpaper: self.presentationData.chatWallpaper, theme: self.presentationData.theme, preferredGlassType: .default, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameDisplayOrder: self.presentationData.nameDisplayOrder, limitsConfiguration: context.currentLimitsConfiguration.with { $0 }, fontSize: self.presentationData.chatFontSize, bubbleCorners: self.presentationData.chatBubbleCorners, accountPeerId: context.account.peerId, mode: .standard(.default), chatLocation: .peer(id: context.account.peerId), subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false, activeGroupCallInfo: nil, hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil, replyMessage: nil, accountPeerColor: nil, businessIntro: nil)
        
        self.wallpaperBackgroundNode = createWallpaperBackgroundNode(context: context, forChatDisplay: true, useSharedAnimationPhase: true)
        self.emptyNode = ChatEmptyNode(context: context, interaction: nil)
        
        super.init()
        
        self.addSubnode(self.wallpaperBackgroundNode)
        self.addSubnode(self.emptyNode)
    }
    
    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
        let preferredGlassType = self.presentationInterfaceState.preferredGlassType
        self.presentationInterfaceState = ChatPresentationInterfaceState(chatWallpaper: self.presentationData.chatWallpaper, theme: self.presentationData.theme, preferredGlassType: preferredGlassType, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameDisplayOrder: self.presentationData.nameDisplayOrder, limitsConfiguration: self.presentationInterfaceState.limitsConfiguration, fontSize: self.presentationData.chatFontSize, bubbleCorners: self.presentationData.chatBubbleCorners, accountPeerId: self.presentationInterfaceState.accountPeerId, mode: .standard(.default), chatLocation: self.presentationInterfaceState.chatLocation, subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false, activeGroupCallInfo: nil, hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil, replyMessage: nil, accountPeerColor: nil, businessIntro: nil)
        
        self.wallpaperBackgroundNode.update(wallpaper: presentationData.chatWallpaper, animated: false)
    }
    
    func updateLayout(size: CGSize, needsTiling: Bool, transition: ContainedViewLayoutTransition) {
        let contentBounds = CGRect(origin: .zero, size: size)
        self.wallpaperBackgroundNode.updateLayout(size: size, displayMode: needsTiling ? .aspectFit : .aspectFill, transition: transition)
        transition.updateFrame(node: self.wallpaperBackgroundNode, frame: contentBounds)
        
        self.emptyNode.updateLayout(interfaceState: self.presentationInterfaceState, subject: .detailsPlaceholder, loadingNode: nil, backgroundNode: self.wallpaperBackgroundNode, size: contentBounds.size, insets: .zero, leftInset: 0.0, rightInset: 0.0, transition: transition)
        transition.updateFrame(node: self.emptyNode, frame: CGRect(origin: .zero, size: size))
        self.emptyNode.update(rect: contentBounds, within: contentBounds.size, transition: transition)
    }
}

public final class TelegramRootController: NavigationController, TelegramRootControllerInterface {
    private let context: AccountContext
    
    public var rootTabController: TabBarController?
    
    /// The Contacts screen `openContacts()` pushed; `getContactsController()` returns it while it is open.
    private weak var contactsController: ContactsController?
    private var sgContactsTabController: ContactsController? // MARK: AyuGram
    public var callListController: CallListController?
    public var chatListController: ChatListController?
    public var accountSettingsController: PeerInfoScreen?
    public var newsController: NewsScreen?
    private var exteraFeedTabController: ViewController?
    private var pluginTab: ViewController?
    private var pluginChangeObserver: NSObjectProtocol?
    private let pluginDecorations = AyuRootDecorations()
    private let runtimeUI = AyuRuntimeSurface()
    private let hiddenDialogs = MetaDisposable()
    private var inspectionGesture: UILongPressGestureRecognizer?
    private var restoreInspectionColor: (() -> Void)?
    private var exteraNavigationObserver: NSObjectProtocol?
    private var exteraOriginalLayout: ContainerViewLayout?
    private var exteraLegacyTabs = (contacts: true, calls: true, news: false)
    private var exteraAppliedNavigationConfiguration: ExteraNavigationSettings.Configuration?
    private let exteraMenuActionDisposable = MetaDisposable()
    
    private var permissionsDisposable: Disposable?
    private var presentationDataDisposable: Disposable?
    private var presentationData: PresentationData
    
    private var detailsPlaceholderNode: DetailsChatPlaceholderNode?
    
    private var applicationInFocusDisposable: Disposable?
    private var storyUploadEventsDisposable: Disposable?
    private var atmosphericNavigationDisposable: Disposable?
    private var atmosphericOverlayDisposable: Disposable?
    private var atmosphericSnowHost: AtmosphericSurfaceHostView?
    private var atmosphericVisible = false
    private var atmosphericApplicationActive = true
    private var atmosphericHasOverlay = false
    
    override public var minimizedContainer: MinimizedContainer? {
        didSet {
            self.minimizedContainer?.navigationController = self
            self.minimizedContainerUpdated(self.minimizedContainer)
        }
    }
    
    public var minimizedContainerUpdated: (MinimizedContainer?) -> Void = { _ in }
        
    public init(context: AccountContext) {
        self.context = context
        
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        
        super.init(mode: .automaticMasterDetail, theme: NavigationControllerTheme(presentationTheme: self.presentationData.theme))
        self.pluginDecorations.openPlugins = { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            if let tab = self.pluginTab, let index = self.rootTabController?.controllers.firstIndex(where: { $0 === tab }) {
                self.rootTabController?.selectedIndex = index
            } else {
                self.pushViewController(ayuPluginManagerController(context: self.context))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(self.ayuMotionPreferenceChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        self.pluginChangeObserver = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
            guard let self, let id = event.object as? String else { return }
            if id == "plugstonav" { self.applyExteraNavigation(force: true) }
            if id == "passguard" || id == "mnd_swagsafe" { self.updateHiddenDialogs() }
            if id == "hook_inspector" || id == "color_inspector" { self.updateInspectionGesture() }
            if id == "theme_per_account" { self.runtimeUI.switchTheme(self.context) }
            if ["docky", "shimeji", "dynamic_backgrounds"].contains(id) {
                self.runtimeUI.reset(id)
                self.updateAtmosphericSnow()
            }
            if id == "custom_snow" || id == "ram_info_pill" {
                self.pluginDecorations.reset()
                self.updateAtmosphericSnow()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(self.pluginTitlePressed), name: Notification.Name("AyuPluginTitlePressed"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.ayuManageDevices), name: Notification.Name("AyuManageDevices"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.updateHiddenDialogs), name: Notification.Name("AyuHiddenDialogsChanged"), object: nil)
        self.updateHiddenDialogs()
        NotificationCenter.default.addObserver(self, selector: #selector(self.ayuProxySubscription(_:)), name: Notification.Name("AyuProxySubscription"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.ayuSelectAccounts(_:)), name: Notification.Name("AyuAccountSelection"), object: nil)

        self.exteraNavigationObserver = NotificationCenter.default.addObserver(forName: ayuSettingsDidChangeNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.applyExteraNavigation()
        })
        
        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).startStrict(next: { [weak self] presentationData in
            if let strongSelf = self {
                strongSelf.detailsPlaceholderNode?.updatePresentationData(presentationData)
                
                let previousTheme = strongSelf.presentationData.theme
                strongSelf.presentationData = presentationData
                if previousTheme !== presentationData.theme {
                    (strongSelf.rootTabController as? TabBarControllerImpl)?.updateTheme(theme: presentationData.theme)
                    strongSelf.rootTabController?.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
                }
                strongSelf.applyExteraNavigation(force: true)
                strongSelf.updateAtmosphericSnow()
            }
        })
        
        if context.sharedContext.applicationBindings.isMainApp {
            self.applicationInFocusDisposable = (context.sharedContext.applicationBindings.applicationIsActive
            |> distinctUntilChanged
            |> deliverOn(Queue.mainQueue())).startStrict(next: { [weak self] value in
                context.sharedContext.mainWindow?.setForceBadgeHidden(!value)
                self?.atmosphericApplicationActive = value
                self?.updateAtmosphericSnow()
            })
            
            self.storyUploadEventsDisposable = (context.engine.messages.allStoriesUploadEvents()
            |> deliverOnMainQueue).startStrict(next: { [weak self] event in
                guard let self else {
                    return
                }
                let (stableId, id) = event
                moveStorySource(engine: self.context.engine, peerId: self.context.account.peerId, from: Int64(stableId), to: Int64(id))
            })
        }

        self.atmosphericNavigationDisposable = (self.viewControllersSignal
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.updateAtmosphericSnow()
        })
        self.atmosphericOverlayDisposable = (self.overlayControllersSignal
        |> deliverOnMainQueue).start(next: { [weak self] controllers in
            self?.atmosphericHasOverlay = !controllers.isEmpty
            self?.updateAtmosphericSnow()
        })
    }
    
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.restoreInspectionColor?()
        self.hiddenDialogs.dispose()
        if let observer = self.pluginChangeObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = self.exteraNavigationObserver { NotificationCenter.default.removeObserver(observer) }
        self.exteraMenuActionDisposable.dispose()
        self.permissionsDisposable?.dispose()
        self.presentationDataDisposable?.dispose()
        self.applicationInFocusDisposable?.dispose()
        self.storyUploadEventsDisposable?.dispose()
        self.atmosphericNavigationDisposable?.dispose()
        self.atmosphericOverlayDisposable?.dispose()
    }

    override public func loadView() {
        super.loadView()
        self.updateInspectionGesture()
        let host = AtmosphericSurfaceHostView(container: self.view, role: .snowfall)
        self.atmosphericSnowHost = host
        self.view.addSubview(host)
        self.updateAtmosphericSnow()
    }

    private func updateInspectionGesture() {
        self.restoreInspectionColor?()
        self.restoreInspectionColor = nil
        guard let view = self.viewIfLoaded else { return }
        let enabled = ["color_inspector", "hook_inspector"].contains { UserDefaults.standard.bool(forKey: "ayu.plugin.runtime." + $0) }
        if enabled, self.inspectionGesture == nil {
            let gesture = UILongPressGestureRecognizer(target: self, action: #selector(self.inspectSurface(_:)))
            gesture.numberOfTouchesRequired = 2
            gesture.minimumPressDuration = 0.65
            view.addGestureRecognizer(gesture)
            self.inspectionGesture = gesture
        } else if !enabled, let gesture = self.inspectionGesture {
            view.removeGestureRecognizer(gesture)
            self.inspectionGesture = nil
        }
    }

    @objc private func inspectSurface(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, self.presentedViewController == nil,
              let target = self.view.hitTest(gesture.location(in: self.view), with: nil) else { return }
        let colors = UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.color_inspector")
        let hierarchy = UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.hook_inspector")
        guard colors || hierarchy else { return }
        func hex(_ color: UIColor?) -> String {
            return AyuColorInspector.hex(color, traits: target.traitCollection) ?? "—"
        }
        var info: [String] = []
        var current: UIView? = target
        while let item = current, info.count < 8 {
            var line = String(describing: type(of: item))
            if hierarchy { line += String(format: " %.1f × %.1f pt · α %.2f", item.bounds.width, item.bounds.height, item.alpha) }
            if colors { line += " · " + hex(item.backgroundColor) }
            info.append(line)
            current = item.superview
        }
        var sample: String?
        if colors {
            info.insert("Tint " + hex(target.tintColor), at: 0)
            if let label = target as? UILabel { info.insert("Text " + hex(label.textColor), at: 0) }
            if let pixel = AyuColorInspector.sample(self.view, at: gesture.location(in: self.view)) {
                sample = hex(pixel)
                info.insert("Pixel " + hex(pixel), at: 0)
            }
        }
        let report = info.joined(separator: "\n")
        let alert = UIAlertController(title: "Инспектор интерфейса", message: report, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Скопировать", style: .default) { _ in UIPasteboard.general.string = report })
        if colors {
            if let sample {
                alert.addAction(UIAlertAction(title: "Скопировать \(sample)", style: .default) { _ in UIPasteboard.general.string = sample })
            }
            alert.addTextField { field in field.placeholder = "Цвет фона #RGB, #RRGGBB, #AARRGGBB" }
            alert.addAction(UIAlertAction(title: "Показать на 5 секунд", style: .default) { [weak self, weak target, weak alert] _ in
                guard let self, let target, target.window != nil, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.color_inspector"), let value = alert?.textFields?.first?.text, let color = AyuColorInspector.parse(value) else { return }
                self.restoreInspectionColor?()
                let before = target.backgroundColor
                target.backgroundColor = color
                var active = true
                let restore = { [weak target] in
                    guard active else { return }
                    active = false
                    if target?.backgroundColor == color { target?.backgroundColor = before }
                }
                self.restoreInspectionColor = restore
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { restore() }
            })
        }
        alert.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
        self.present(alert, animated: true)
    }

    @objc private func ayuMotionPreferenceChanged() {
        self.updateAtmosphericSnow()
    }

    private func updateAtmosphericSnow() {
        AtmosphericHost.shared.updateTheme(isDark: self.presentationData.theme.overallDarkAppearance)
        guard self.isViewLoaded, let host = self.atmosphericSnowHost else {
            return
        }
        // The actual navigation stack, including the selected root tab; no window or class-name guessing.
        var controller = self.viewControllers.last
        if let tabController = controller as? TabBarControllerImpl {
            controller = tabController.currentController
        }
        let page: AtmosphericHostPage
        if self.atmosphericHasOverlay || self.presentedViewController != nil {
            page = .other
        } else if controller is ChatController {
            page = .chat
        } else if controller is ChatListController {
            page = .chatList
        } else {
            page = .other
        }
        host.update(geometry: AtmosphericHostGeometry(rect: self.view.bounds, page: page, visible: self.atmosphericVisible && self.atmosphericApplicationActive))
        let visible = self.atmosphericVisible && self.atmosphericApplicationActive && !self.atmosphericHasOverlay && self.presentedViewController == nil
        self.runtimeUI.update(in: self.view, context: self.context, visible: visible, chat: controller as? ChatController, list: controller is ChatListController) { [weak self] id in
            guard let self else { return }
            self.pushViewController(self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: id), subject: nil, botStart: nil, mode: .standard(.default), params: nil))
        }
        self.pluginDecorations.isRussian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        self.pluginDecorations.update(in: self.view, visible: self.atmosphericVisible && self.atmosphericApplicationActive && !self.atmosphericHasOverlay && self.presentedViewController == nil, chats: controller is ChatListController)
        // A navigation/ancestor-visibility event also rechecks the already registered, typed glass/profile hosts.
        AtmosphericHost.shared.refresh()
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.runtimeUI.switchTheme(self.context)
        self.atmosphericVisible = true
        self.updateAtmosphericSnow()
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.atmosphericVisible = true
        self.updateAtmosphericSnow()
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        self.atmosphericVisible = false
        self.updateAtmosphericSnow()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.atmosphericVisible = false
        self.updateAtmosphericSnow()
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.updateAtmosphericSnow()
    }
    
    public func getContactsController() -> ViewController? {
        // MARK: AyuGram
        if let sgContactsTabController = self.sgContactsTabController, self.rootTabController?.controllers.contains(where: { $0 === sgContactsTabController }) == true {
            return sgContactsTabController
        }
        //
        return self.contactsController
    }
    
    public func getChatsController() -> ViewController? {
        return self.chatListController
    }
    
    public func getSettingsController() -> ViewController? {
        return self.accountSettingsController
    }
    
    public func getPrivacySettings() -> Promise<AccountPrivacySettings?>? {
        return self.accountSettingsController?.privacySettings
    }
    
    public func getNotificationExceptions() -> Promise<NotificationExceptionsList?>? {
        return self.accountSettingsController?.notificationExceptions
    }
    
    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        self.exteraOriginalLayout = layout
        var layout = layout
        let tablet = ExteraNavigationSettings.shared.configuration.usesTabletLayout(availableWidth: Double(layout.size.width), systemIsRegular: layout.metrics.widthClass == .regular)
        layout.metrics = LayoutMetrics(widthClass: tablet ? .regular : .compact, heightClass: layout.metrics.heightClass, orientation: layout.metrics.orientation, windowSize: layout.metrics.windowSize)
        let needsRootWallpaperBackgroundNode: Bool
        if case .regular = layout.metrics.widthClass {
            needsRootWallpaperBackgroundNode = true
        } else {
            needsRootWallpaperBackgroundNode = false
        }
        
        if needsRootWallpaperBackgroundNode {
            let detailsPlaceholderNode: DetailsChatPlaceholderNode
            if let current = self.detailsPlaceholderNode {
                detailsPlaceholderNode = current
            } else {
                detailsPlaceholderNode = DetailsChatPlaceholderNode(context: self.context)
                detailsPlaceholderNode.wallpaperBackgroundNode.update(wallpaper: self.presentationData.chatWallpaper, animated: false)
                self.detailsPlaceholderNode = detailsPlaceholderNode
            }
            self.updateDetailsPlaceholderNode(detailsPlaceholderNode)
        } else if let _ = self.detailsPlaceholderNode {
            self.detailsPlaceholderNode = nil
            self.updateDetailsPlaceholderNode(nil)
        }
    
        super.containerLayoutUpdated(layout, transition: transition)
        self.updateAtmosphericSnow()
    }
    
    public func addRootControllers(showCallsTab: Bool, showContactsTab: Bool, /* MARK: AyuGram */ showNewsTab: Bool) {
        self.exteraLegacyTabs = (showContactsTab, showCallsTab, showNewsTab)
        let tabBarController = ExteraRootTabController(theme: self.presentationData.theme, strings: self.presentationData.strings)
        tabBarController.menuActions = { [weak self] in self?.exteraMenuActions() ?? [] }
        tabBarController.performMenuAction = { [weak self] id in self?.performExteraMenuAction(id) }
        tabBarController.currentControllerUpdated = { [weak self] _ in
            self?.updateAtmosphericSnow()
        }
        tabBarController.navigationPresentation = .master
        let chatListController = self.context.sharedContext.makeChatListController(context: self.context, location: .chatList(groupId: .root), controlsHistoryPreload: true, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: !GlobalExperimentalSettings.isAppStoreBuild)
        (chatListController as? ChatListControllerImpl)?.exteraOpenNavigationMenu = { [weak tabBarController] sourceView in
            tabBarController?.openNavigationMenu(sourceView: sourceView)
        }
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            chatListController.tabBarItem.badgeValue = sharedContext.switchingData.chatListBadge
            chatListController.tabBarItem.accessibilityValue = sharedContext.switchingData.chatListBadgeAccessibilityValue
        }
        let callListController = CallListController(context: self.context, mode: .tab)
        // Created even when hidden, like the calls tab: `updateRootControllers` shows and hides it.
        let newsController = NewsScreen(context: self.context)
        
        var controllers: [ViewController] = []
        
        // MARK: AyuGram
        let sgContactsTabController = ContactsController(context: self.context, sgIsTabMode: true)
        sgContactsTabController.sgSwitchToChatsController = { [weak self] in
            self?.openChatsController(activateSearch: false)
        }
        self.sgContactsTabController = sgContactsTabController
        if showContactsTab {
            controllers.append(sgContactsTabController)
        }
        //

        if showCallsTab {
            controllers.append(callListController)
        }
        if showNewsTab {
            controllers.append(newsController)
        }
        controllers.append(chatListController)
        
        var restoreSettignsController: (ViewController & SettingsController)?
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            restoreSettignsController = sharedContext.switchingData.settingsController
        }
        restoreSettignsController?.updateContext(context: self.context)
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            sharedContext.switchingData = (nil, nil, nil, nil)
        }
        
        let accountSettingsController = PeerInfoScreenImpl(context: self.context, updatedPresentationData: nil, peerId: self.context.account.peerId, avatarInitiallyExpanded: false, isOpenedFromChat: false, reactionSourceMessageId: nil, callMessages: [], isSettings: true)
        accountSettingsController.tabBarItemDebugTapAction = { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pushViewController(debugController(sharedContext: strongSelf.context.sharedContext, context: strongSelf.context))
        }
        accountSettingsController.parentController = self
        controllers.append(accountSettingsController)
                
        let chatsIndex = controllers.firstIndex(where: { $0 === chatListController }) ?? 0
        tabBarController.setControllers(controllers, selectedIndex: restoreSettignsController != nil ? (controllers.count - 1) : chatsIndex)
        
        self.callListController = callListController
        self.newsController = newsController
        self.chatListController = chatListController
        self.accountSettingsController = accountSettingsController
        self.rootTabController = tabBarController
        self.applyExteraNavigation()
        if restoreSettignsController != nil, let index = tabBarController.controllers.firstIndex(where: { $0 === accountSettingsController }) { tabBarController.selectedIndex = index }
        self.pushViewController(tabBarController, animated: false)
    }
        
    public func updateRootControllers(showCallsTab: Bool, showContactsTab: Bool, /* MARK: AyuGram */ showNewsTab: Bool) {
        self.exteraLegacyTabs = (showContactsTab, showCallsTab, showNewsTab)
        self.applyExteraNavigation()
    }

    private func applyExteraNavigation(force: Bool = false) {
        guard let tabs = self.rootTabController as? ExteraRootTabController else { return }
        let configuration = ExteraNavigationSettings.shared.configuration
        let visible = configuration.visibleTabs(contacts: self.exteraLegacyTabs.contacts, calls: self.exteraLegacyTabs.calls, news: self.exteraLegacyTabs.news)
        // Seed the editor from the account's existing tab preferences until its first tab edit.
        if !configuration.tabsCustomized && configuration.tabs != visible.map({ $0.rawValue }) {
            ExteraNavigationSettings.shared.update { $0.tabs = visible.map { $0.rawValue } }
            return
        }
        if !force && self.exteraAppliedNavigationConfiguration == configuration { return }
        if visible.contains(.feed), self.exteraFeedTabController == nil {
            self.exteraFeedTabController = self.context.sharedContext.makeExteraFeedController(context: self.context)
        }
        self.exteraFeedTabController?.tabBarItem.title = exteraNavigationText("Feed", "Feed", "Лента", language: self.presentationData.strings.baseLanguageCode)
        self.exteraFeedTabController?.tabBarItem.image = UIImage(systemName: "rectangle.stack")
        self.exteraFeedTabController?.tabBarItem.selectedImage = UIImage(systemName: "rectangle.stack.fill")
        var controllers = visible.compactMap { tab -> ViewController? in
            switch tab {
            case .contacts: return self.sgContactsTabController
            case .calls: return self.callListController
            case .news: return newsFeedApiIsAvailable ? self.newsController : nil
            case .chats: return self.chatListController
            case .settings: return self.accountSettingsController
            case .feed: return self.exteraFeedTabController
            }
        }
        if UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.plugstonav") {
            let manager = self.pluginTab ?? ayuPluginManagerController(context: self.context)
            manager.tabBarItem.title = self.presentationData.strings.baseLanguageCode.hasPrefix("ru") ? "Плагины" : "Plugins"
            manager.tabBarItem.image = UIImage(systemName: "puzzlepiece.extension")
            manager.tabBarItem.selectedImage = UIImage(systemName: "puzzlepiece.extension.fill")
            self.pluginTab = manager
            controllers.append(manager)
        } else { self.pluginTab = nil }
        if tabs.controllers.count != controllers.count || !zip(tabs.controllers, controllers).allSatisfy({ pair in pair.0 === pair.1 }) {
            let selected = tabs.currentController.flatMap { current in controllers.contains(where: { $0 === current }) ? nil : controllers.firstIndex(where: { $0 === self.chatListController }) }
            tabs.setControllers(controllers, selectedIndex: selected)
        }
        tabs.updateNavigationConfiguration(configuration, theme: self.presentationData.theme, strings: self.presentationData.strings)
        tabs.updateNavigationPresentation(hideLabels: configuration.hideLabels, docked: configuration.barMode == .show)
        if self.exteraAppliedNavigationConfiguration?.barMode != configuration.barMode {
            tabs.updateIsTabBarHidden(configuration.barMode == .hide, transition: .immediate)
        }
        self.exteraAppliedNavigationConfiguration = configuration
        if let layout = self.exteraOriginalLayout { self.containerLayoutUpdated(layout, transition: .immediate) }
    }

    private func exteraMenuActions() -> [ExteraNavigationMenuAction] {
        let language = self.presentationData.strings.baseLanguageCode
        let configuration = ExteraNavigationSettings.shared.configuration
        var actions: [ExteraNavigationMenuAction] = []
        if configuration.barMode == .hide {
            actions.append(ExteraNavigationMenuAction(id: "navigation.chats", title: self.presentationData.strings.DialogList_Title, symbol: "bubble.left.and.bubble.right"))
        }
        actions += configuration.menu.compactMap { id in
            if ExteraNavigationSettings.Configuration.isDivider(id) { return ExteraNavigationMenuAction(id: id, title: "", symbol: "") }
            guard let item = ExteraNavigationSettings.MenuItem(rawValue: id) else { return nil }
            let title: String
            let symbol: String
            switch item {
            case .profile: title = exteraNavigationText("Profile", "My Profile", "Мой профиль", language: language); symbol = "person.crop.circle"
            case .ghost: title = AyuGhostSettings.shared.isGhostModeActive ? exteraNavigationText("DisableGhost", "Disable Ghost Mode", "Выключить призрака", language: language) : exteraNavigationText("EnableGhost", "Enable Ghost Mode", "Включить призрака", language: language); symbol = "eye.slash"
            case .archive: title = exteraNavigationText("Archive", "Archived Chats", "Архив чатов", language: language); symbol = "archivebox"
            case .newGroup: title = exteraNavigationText("NewGroup", "New Group", "Создать группу", language: language); symbol = "person.2"
            case .savedMessages: title = exteraNavigationText("SavedMessages", "Saved Messages", "Избранное", language: language); symbol = "bookmark"
            case .settings: title = self.presentationData.strings.Settings_Title; symbol = "gearshape"
            case .feed: title = exteraNavigationText("Feed", "Feed", "Лента", language: language); symbol = "rectangle.stack"
            case .wallet: title = exteraNavigationText("Wallet", "Wallet", "Кошелёк", language: language); symbol = "creditcard"
            case .contacts: title = self.presentationData.strings.Contacts_Title; symbol = "person"
            case .newChannel: title = exteraNavigationText("NewChannel", "New Channel", "Создать канал", language: language); symbol = "megaphone"
            case .calls: title = self.presentationData.strings.Calls_TabTitle; symbol = "phone"
            case .browser: title = exteraNavigationText("Browser", "Browser", "Браузер", language: language); symbol = "globe"
            case .qrCode: title = exteraNavigationText("QRCode", "Scan QR Code", "Сканировать QR-код", language: language); symbol = "qrcode.viewfinder"
            }
            return ExteraNavigationMenuAction(id: id, title: title, symbol: symbol, enabled: item != .wallet || self.context.walletContext != nil)
        }
        return actions
    }

    @objc private func updateHiddenDialogs() {
        let defaults = UserDefaults.standard
        var ids = Set<EnginePeer.Id>()
        for id in ["passguard", "mnd_swagsafe"] where defaults.bool(forKey: "ayu.plugin.runtime." + id) {
            let key = "ayu.chat.\(id).\(self.context.account.id.int64)"
            for value in defaults.stringArray(forKey: key) ?? [] {
                if let raw = Int64(value) { ids.insert(EnginePeer.Id(raw)) }
            }
        }
        self.hiddenDialogs.set(ids.isEmpty ? nil : self.context.account.postbox.addHiddenChatIds(peerIds: Array(ids)))
    }

    @objc private func ayuProxySubscription(_ event: Notification) {
        let key = "ayu.plugin.runtime.proxy_sub"
        guard self.viewIfLoaded?.window != nil, let presenter = event.object as? UIViewController,
              UserDefaults.standard.bool(forKey: key) else { return }
        func notice(_ message: String) {
            let alert = UIAlertController(title: "Прокси", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            presenter.present(alert, animated: true)
        }
        let raw = UserDefaults.standard.string(forKey: key + ".url") ?? ""
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else {
            notice("Укажите HTTPS-адрес списка в настройках плагина.")
            return
        }
        let session = URLSession(configuration: .ephemeral)
        session.downloadTask(with: URLRequest(url: url, timeoutInterval: 20)) { [weak self, weak presenter] location, response, _ in
            var text: String?
            if let location, let response = response as? HTTPURLResponse, response.url?.scheme == "https", (200..<300).contains(response.statusCode),
               let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 524288 {
                text = try? String(contentsOf: location, encoding: .utf8)
            }
            DispatchQueue.main.async { [text] in
                guard let self, let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
                      UserDefaults.standard.bool(forKey: key), UserDefaults.standard.string(forKey: key + ".url") == raw else { return }
                var servers: [ProxyServerSettings] = []
                for token in (text ?? "").split(whereSeparator: { $0.isWhitespace }).prefix(4096) {
                    guard token.count < 4096, let link = URL(string: String(token)),
                          let server = parseProxyUrl(sharedContext: self.context.sharedContext, url: link),
                          !server.host.isEmpty, (1...65535).contains(server.port), !servers.contains(server) else { continue }
                    if case .socks5 = server.connection { continue }
                    servers.append(server)
                    if servers.count == 100 { break }
                }
                let list = servers
                let alert = UIAlertController(title: list.isEmpty ? "Не удалось загрузить прокси" : "Добавить прокси (\(list.count))?", message: list.isEmpty ? "Проверьте адрес и формат списка MTProto или WebProxy." : list.map { "\($0.host):\($0.port)" }.joined(separator: "\n"), preferredStyle: .alert)
                if !list.isEmpty {
                    alert.addAction(UIAlertAction(title: "Добавить", style: .default) { _ in
                        guard UserDefaults.standard.bool(forKey: key) else { return }
                        let _ = updateProxySettingsInteractively(accountManager: self.context.sharedContext.accountManager) { current in
                            var updated = current
                            updated.servers.append(contentsOf: list.filter { !current.servers.contains($0) })
                            return updated
                        }.startStandalone()
                    })
                }
                alert.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
                presenter.present(alert, animated: true)
            }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    @objc private func ayuManageDevices() {
        guard self.viewIfLoaded?.window != nil, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.sessions_manager") else { return }
        let show = { [weak self] in
            guard let self else { return }
            self.pushViewController(self.context.sharedContext.makeRecentSessionsController(context: self.context, activeSessionsContext: self.context.engine.privacy.activeSessions()))
        }
        if self.presentedViewController != nil { self.dismiss(animated: true, completion: show) } else { show() }
    }

    @objc private func ayuSelectAccounts(_ event: Notification) {
        guard self.viewIfLoaded?.window != nil, let presenter = event.object as? UIViewController,
              UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.account_hider") else { return }
        let _ = (activeAccountsAndPeers(context: self.context, includeHidden: true) |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak presenter] _, accounts in
            guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
            let alert = UIAlertController(title: "Скрытые аккаунты", message: "Нажмите на аккаунт, чтобы изменить его видимость. Текущий аккаунт всегда виден.", preferredStyle: .alert)
            let raw = UserDefaults.standard.string(forKey: "ayu.plugin.runtime.account_hider.hidden_ids") ?? ""
            let ids = Set(raw.split { $0 == "," || $0.isWhitespace }.compactMap { Int64($0) })
            for (context, peer, _) in accounts {
                let id = context.account.peerId.id._internalGetInt64Value()
                let title = (ids.contains(id) ? "✓ " : "") + peer.debugDisplayTitle + " · \(id)"
                alert.addAction(UIAlertAction(title: title, style: .default) { [weak presenter] _ in
                    Task { @MainActor in
                        do {
                            let service = AyuPluginService.shared
                            guard let row = try await service.settings("account_hider").first(where: { $0.key == "hidden_ids" }), row.value.string == raw else { return }
                            let updated = ids.symmetricDifference([id]).sorted().map(String.init).joined(separator: ",")
                            try await service.set(row, value: .string(updated), pluginID: "account_hider")
                        } catch {
                            let errorAlert = UIAlertController(title: "Не удалось сохранить выбор", message: error.localizedDescription, preferredStyle: .alert)
                            errorAlert.addAction(UIAlertAction(title: "OK", style: .cancel))
                            presenter?.present(errorAlert, animated: true)
                        }
                    }
                })
            }
            alert.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
            presenter.present(alert, animated: true)
        })
    }

    @objc private func pluginTitlePressed() {
        guard self.viewIfLoaded?.window != nil, self.rootTabController?.currentController === self.chatListController,
              UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.plugins_menu") else { return }
        switch UserDefaults.standard.integer(forKey: "ayu.plugin.runtime.plugins_menu.mode") {
        case 1: self.performExteraMenuAction(ExteraNavigationSettings.MenuItem.savedMessages.rawValue)
        case 2: self.openSettings(edit: false)
        case 3: self.performExteraMenuAction(ExteraNavigationSettings.MenuItem.profile.rawValue)
        default:
            if let tab = self.pluginTab, let index = self.rootTabController?.controllers.firstIndex(where: { $0 === tab }) { self.rootTabController?.selectedIndex = index }
            else { self.pushViewController(ayuPluginManagerController(context: self.context)) }
        }
    }

    private func performExteraMenuAction(_ id: String) {
        if id == "navigation.chats" { self.openChatsController(activateSearch: false); return }
        guard let item = ExteraNavigationSettings.MenuItem(rawValue: id) else { return }
        switch item {
        case .ghost: AyuGhostSettings.shared.setGhostModeActive(!AyuGhostSettings.shared.isGhostModeActive)
        case .settings: self.openSettings(edit: false)
        case .contacts: self.openContacts()
        case .archive:
            self.pushViewController(self.context.sharedContext.makeChatListController(context: self.context, location: .chatList(groupId: .archive), controlsHistoryPreload: false, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: false))
        case .savedMessages:
            self.pushViewController(self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: self.context.account.peerId), subject: nil, botStart: nil, mode: .standard(.default), params: nil))
        case .profile:
            let _ = (self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)) |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                guard let self, let peer, let controller = self.context.sharedContext.makePeerInfoController(context: self.context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) else { return }
                self.pushViewController(controller)
            })
        case .newGroup:
            let controller = self.context.sharedContext.makeContactMultiselectionController(ContactMultiselectionControllerParams(context: self.context, mode: .groupCreation(isCall: false), onlyWriteable: true))
            self.exteraMenuActionDisposable.set((controller.result |> take(1) |> deliverOnMainQueue).startStrict(next: { [weak self, weak controller] result in
                guard let self, let controller, case let .result(peers, _) = result else { return }
                let peerIds: [EnginePeer.Id] = peers.compactMap { peer in
                    if case let .peer(id) = peer { return id }
                    return nil
                }
                let group = self.context.sharedContext.makeCreateGroupController(context: self.context, peerIds: peerIds, initialTitle: nil, mode: .generic, completion: nil)
                (controller.navigationController as? NavigationController)?.pushViewController(group)
            }))
            self.pushViewController(controller)
        case .newChannel: self.pushViewController(createChannelController(context: self.context))
        case .feed:
            if let feed = self.exteraFeedTabController, let index = self.rootTabController?.controllers.firstIndex(where: { $0 === feed }) { self.rootTabController?.selectedIndex = index }
            else if let controller = self.context.sharedContext.makeExteraFeedController(context: self.context) { self.pushViewController(controller) }
        case .calls:
            if let calls = self.callListController, let index = self.rootTabController?.controllers.firstIndex(where: { $0 === calls }) { self.rootTabController?.selectedIndex = index }
            else { self.pushViewController(CallListController(context: self.context, mode: .navigation)) }
        case .wallet:
            if self.context.walletContext != nil { self.pushViewController(self.context.sharedContext.makeWalletScreen(context: self.context, opensCollectibles: false)) }
        case .browser: self.pushViewController(webBrowserSettingsController(context: self.context))
        case .qrCode: self.pushViewController(QrCodeScanScreen(context: self.context, subject: .peer))
        }
    }
    
    public func openChatsController(activateSearch: Bool, filter: ChatListSearchFilter = .chats, query: String? = nil) {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        if activateSearch {
            self.popToRoot(animated: false)
        }
        
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController}) {
            rootTabController.selectedIndex = index
        }
        
        if activateSearch {
            self.chatListController?.activateSearch(filter: filter, query: query)
        }
    }
    
    public func openRootCompose() {
        self.chatListController?.activateCompose()
    }
    
    public func openRootCamera() {
        guard let controller = self.viewControllers.last as? ViewController else {
            return
        }
        controller.view.endEditing(true)
        if self.context.routesToChatMediaEditorV2(.shortcutCamera) {
            self.openRootChatCamera(parentController: controller)
            return
        }
        presentedLegacyShortcutCamera(context: self.context, saveCapturedMedia: false, saveEditedPhotos: false, mediaGrouping: true, parentController: controller)
    }

    private func openRootChatCamera(parentController: ViewController) {
        let context = self.context
        var hasActiveCall = false
        if let callManager = context.sharedContext.callManager, callManager.hasActiveCall {
            hasActiveCall = true
        }
        guard let modes = chatCameraModes(isPhotoBanned: false, isVideoBanned: false, hasActiveCall: hasActiveCall) else {
            return
        }
        let options = chatCameraSessionOptions(entry: .shortcut, isEditingMessage: false)
        let parameters = ChatCameraFlowParameters(
            camera: ChatCameraParams(
                allowPhoto: modes.allowPhoto,
                allowVideo: modes.allowVideo,
                isSingleShot: options.isSingleShot,
                hasAudio: modes.hasAudio,
                saveCapturedMedia: false,
                recognizedQRCode: { _ in
                    return false
                }
            ),
            peer: nil,
            isEditingMessage: false,
            mediaGrouping: options.mediaGrouping,
            initialCaption: NSAttributedString(),
            hasSchedule: false,
            getCaptionPanelView: {
                return nil
            },
            presentSchedulePicker: { _ in
            },
            presentTimerPicker: { _ in
            }
        )
        let camera = makeChatCameraScreen(context: context, parameters: parameters, completion: { [weak parentController] _, messages, _, _, _, _, _, completion in
            if let parentController {
                parentController.present(context.sharedContext.makeShareScreen(context: context, params: ShareControllerParams(subject: .fromExternal(1, { peerIds, _, _, _, account, _ in
                    guard let account = account as? ShareControllerAppAccountContext else {
                        return .single(.done)
                    }
                    return messages
                    |> `catch` { _ -> Signal<[LegacyAssetPickerEnqueueMessage], ShareControllerError> in
                        return .single([])
                    }
                    |> mapToSignal { messages -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                        let resultSignals = peerIds.map({ peerId in
                            return enqueueMessages(account: account.context.account, peerId: peerId, messages: messages.map { $0.message })
                            |> castError(ShareControllerError.self)
                            |> mapToSignal { _ -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                                return .complete()
                            }
                        })
                        return combineLatest(resultSignals)
                        |> mapToSignal { _ -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                            return .complete()
                        }
                        |> then(.single(ShareControllerExternalStatus.done))
                    }
                }), showInChat: nil, externalShare: false)), in: .window(.root))
            }
            completion()
        })
        parentController.push(camera)
    }
    
    public func openAppIcon() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
        
        if let index = rootTabController.controllers.firstIndex(where: { $0 is PeerInfoScreenImpl }) {
            rootTabController.selectedIndex = index
        }
        
        let themeController = themeSettingsController(context: self.context, focusOnItemTag: .icon)
        var controllers: [UIViewController] = Array(self.viewControllers.prefix(1))
        controllers.append(themeController)
        self.setViewControllers(controllers, animated: true)
    }
    
    @discardableResult
    public func openStoryCamera(mode: StoryCameraMode, customTarget: Stories.PendingTarget?, resumeLiveStream: Bool, transitionIn: StoryCameraTransitionIn?, transitionedIn: @escaping () -> Void, transitionOut: @escaping (Stories.PendingTarget?, Bool) -> StoryCameraTransitionOut?) -> StoryCameraTransitionInCoordinator? {
        guard let controller = self.viewControllers.last as? ViewController else {
            return nil
        }
        controller.view.endEditing(true)
        
        let context = self.context
        
        let externalState = MediaEditorTransitionOutExternalState(
            storyTarget: nil,
            isForcedTarget: customTarget != nil,
            isPeerArchived: false,
            transitionOut: nil
        )
        
        let mediaEditorCustomTarget = customTarget.flatMap { value -> EnginePeer.Id? in
            switch value {
            case .myStories:
                return nil
            case let .peer(id):
                return id
            case let .botPreview(id, _):
                return id
            }
        }
        
        let cameraMode: CameraScreenImpl.CameraMode
        switch mode {
        case .photo:
            cameraMode = .photo
        case .video:
            cameraMode = .video
        case .live:
            cameraMode = .live
        }
        
        var presentImpl: ((ViewController) -> Void)?
        var returnToCameraImpl: (() -> Void)?
        var makeEditorBottomHandoffImpl: (() -> CameraScreenEditorBottomHandoff?)?
        var editorReturnTargetsImpl: (() -> CameraScreenEditorReturnTargets?)?
        var resetCollageImpl: (() -> Void)?
        var dismissCameraImpl: (() -> Void)?
        var showDraftTooltipImpl: (() -> Void)?
        let cameraController = CameraScreenImpl(
            context: context,
            mode: .story,
            cameraMode: cameraMode,
            customTarget: mediaEditorCustomTarget,
            resumeLiveStream: resumeLiveStream,
            transitionIn: transitionIn.flatMap {
                if let sourceView = $0.sourceView {
                    return CameraScreenImpl.TransitionIn(
                        sourceView: sourceView,
                        sourceRect: $0.sourceRect,
                        sourceCornerRadius: $0.sourceCornerRadius,
                        useFillAnimation: $0.useFillAnimation
                    )
                } else {
                    return nil
                }
            },
            transitionOut: { finished in
                if let transitionOut = (externalState.transitionOut ?? transitionOut)(finished ? externalState.storyTarget : nil, externalState.isPeerArchived), let destinationView = transitionOut.destinationView {
                    return CameraScreenImpl.TransitionOut(
                        destinationView: destinationView,
                        destinationRect: transitionOut.destinationRect,
                        destinationCornerRadius: transitionOut.destinationCornerRadius,
                        completion: transitionOut.completion
                    )
                } else {
                    return nil
                }
            },
            completion: { [weak self] result, resultTransition, storyRemainingCount, dismissed in
                let subject: Signal<MediaEditorScreenImpl.Subject?, NoError> = result
                |> map { value -> MediaEditorScreenImpl.Subject? in
                    func editorPIPPosition(_ position: CameraScreenImpl.PIPPosition) -> MediaEditorScreenImpl.PIPPosition {
                        switch position {
                        case .topLeft:
                            return .topLeft
                        case .topRight:
                            return .topRight
                        case .bottomLeft:
                            return .bottomLeft
                        case .bottomRight:
                            return .bottomRight
                        }
                    }
                    switch value {
                    case .pendingImage:
                        return nil
                    case let .image(image):
                        return .image(image: image.image, dimensions: PixelDimensions(image.image.size), additionalImage: image.additionalImage, additionalImagePosition: editorPIPPosition(image.additionalImagePosition), fromCamera: true)
                    case let .video(video):
                        return .video(videoPath: video.videoPath, thumbnail: video.coverImage, mirror: video.mirror, additionalVideoPath: video.additionalVideoPath, additionalThumbnail: video.additionalCoverImage, dimensions: video.dimensions, duration: video.duration, videoPositionChanges: video.positionChangeTimestamps, additionalVideoPosition: editorPIPPosition(video.additionalVideoPosition), fromCamera: true)
                    case let .videoCollage(collage):
                        func editorCollageItem(_ item: CameraScreenImpl.Result.VideoCollage.Item) -> MediaEditorScreenImpl.Subject.VideoCollageItem {
                            let content: MediaEditorScreenImpl.Subject.VideoCollageItem.Content
                            switch item.content {
                            case let .image(image):
                                content = .image(image)
                            case let .video(path, duration):
                                content = .video(path, duration)
                            case let .asset(asset):
                                content = .asset(asset)
                            }
                            return MediaEditorScreenImpl.Subject.VideoCollageItem(
                                content: content,
                                frame: item.frame,
                                contentScale: item.contentScale,
                                contentOffset: item.contentOffset
                            )
                        }
                        return .videoCollage(items: collage.items.map { editorCollageItem($0) })
                    case let .collage(collage):
                        return .collage(collage)
                    case let .asset(asset):
                        return .asset(asset)
                    case let .draft(draft):
                        return .draft(draft, nil)
                    case let .assets(assets):
                        return .multiple(assets.map { .asset($0) })
                    }
                }
                
                var transitionIn: MediaEditorScreenImpl.TransitionIn?
                if let resultTransition, let sourceView = resultTransition.sourceView {
                    transitionIn = .gallery(
                        MediaEditorScreenImpl.TransitionIn.GalleryTransitionIn(
                            sourceView: sourceView,
                            sourceRect: resultTransition.sourceRect,
                            sourceImage: resultTransition.sourceImage
                        )
                    )
                } else {
                    transitionIn = .camera
                }
                let cameraBottomHandoff = transitionIn.flatMap { transitionIn -> CameraScreenEditorBottomHandoff? in
                    if case .camera = transitionIn {
                        return makeEditorBottomHandoffImpl?()
                    }
                    return nil
                }
                
                let controller = MediaEditorScreenImpl(
                    context: context,
                    mode: .storyEditor(remainingCount: storyRemainingCount ?? 1),
                    subject: subject,
                    customTarget: mediaEditorCustomTarget,
                    transitionIn: transitionIn,
                    transitionOut: { finished, isNew in
                        if finished, let transitionOut = (externalState.transitionOut ?? transitionOut)(externalState.storyTarget, false), let destinationView = transitionOut.destinationView {
                            return MediaEditorScreenImpl.TransitionOut(
                                destinationView: destinationView,
                                destinationRect: transitionOut.destinationRect,
                                destinationCornerRadius: transitionOut.destinationCornerRadius,
                                completion: transitionOut.completion
                            )
                        } else if !finished, let resultTransition, let (destinationView, destinationRect) = resultTransition.transitionOut(isNew) {
                            return MediaEditorScreenImpl.TransitionOut(
                                destinationView: destinationView,
                                destinationRect: destinationRect,
                                destinationCornerRadius: 0.0,
                                completion: nil
                            )
                        } else {
                            return nil
                        }
                    }, completion: { [weak self] results, commit in
                        guard let self else {
                            dismissCameraImpl?()
                            commit({})
                            return
                        }
                        
                        if let customTarget, case .botPreview = customTarget {
                            externalState.storyTarget = customTarget
                            self.proceedWithStoryUpload(target: customTarget, results: results, existingMedia: nil, forwardInfo: nil, externalState: externalState, commit: commit)
                            
                            dismissCameraImpl?()
                            return
                         } else {
                             let target: Stories.PendingTarget
                             let targetPeerId: EnginePeer.Id
                             if let customTarget, case let .peer(id) = customTarget {
                                 target = .peer(id)
                                 targetPeerId = id
                             } else {
                                 if let sendAsPeerId = results.first?.options.sendAsPeerId {
                                     target = .peer(sendAsPeerId)
                                     targetPeerId = sendAsPeerId
                                 } else {
                                     target = .myStories
                                     targetPeerId = context.account.peerId
                                 }
                             }
                             externalState.storyTarget = target
                             
                             let _ = (self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: targetPeerId))
                             |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                                guard let self, let peer else {
                                    return
                                }
                                 
                                if case let .user(user) = peer {
                                    externalState.isPeerArchived = user.storiesHidden ?? false
                                } else if case let .channel(channel) = peer {
                                    externalState.isPeerArchived = channel.storiesHidden ?? false
                                }
                                 
                                 self.proceedWithStoryUpload(target: target, results: results, existingMedia: nil, forwardInfo: nil, externalState: externalState, commit: commit)
                                
                                dismissCameraImpl?()
                            })
                        }
                    } as ([MediaEditorScreenImpl.Result], @escaping (@escaping () -> Void) -> Void) -> Void
                )
                controller.collageDraftSaved = {
                    resetCollageImpl?()
                }
                if let cameraBottomHandoff {
                    controller.cameraBottomHandoff = mediaEditorBottomControlsHandoff(cameraBottomHandoff)
                    controller.cameraBottomHandBack = {
                        return editorReturnTargetsImpl?().flatMap(mediaEditorBottomControlsHandBack)
                    }
                    controller.cameraPreviewFrame = cameraBottomHandoff.previewFrame
                    controller.cameraReturnPreviewFrame = {
                        return editorReturnTargetsImpl?()?.previewFrame
                    }
                }
                controller.cancelled = { showDraftTooltip in
                    if showDraftTooltip {
                        showDraftTooltipImpl?()
                    }
                    returnToCameraImpl?()
                }
                controller.dismissed = {
                    dismissed()
                }
                presentImpl?(controller)
            }
        )
        cameraController.transitionedIn = transitionedIn
        controller.push(cameraController)
        presentImpl = { [weak cameraController] c in
            if let navigationController = cameraController?.navigationController as? NavigationController {
                var controllers = navigationController.viewControllers
                controllers.append(c)
                navigationController.setViewControllers(controllers, animated: false)
            }
        }
        dismissCameraImpl = { [weak cameraController] in
            cameraController?.dismiss(animated: false)
        }
        makeEditorBottomHandoffImpl = { [weak cameraController] in
            return cameraController?.makeEditorBottomHandoff()
        }
        editorReturnTargetsImpl = { [weak cameraController] in
            return cameraController?.editorReturnTargets()
        }
        returnToCameraImpl = { [weak cameraController] in
            if let cameraController {
                cameraController.returnFromEditor()
            }
        }
        resetCollageImpl = { [weak cameraController] in
            cameraController?.resetCollage()
        }
        showDraftTooltipImpl = { [weak cameraController] in
            if let cameraController {
                cameraController.presentDraftTooltip()
            }
        }
        return StoryCameraTransitionInCoordinator(
            animateIn: { [weak cameraController] in
                if let cameraController {
                    if transitionIn?.useFillAnimation == true {
                        cameraController.animateIn()
                    } else {
                        cameraController.updateTransitionProgress(0.0, transition: .immediate)
                        cameraController.completeWithTransitionProgress(1.0, velocity: 0.0, dismissing: false)
                    }
                }
            },
            updateTransitionProgress: { [weak cameraController] transitionFraction in
                if let cameraController {
                    cameraController.updateTransitionProgress(transitionFraction, transition: .immediate)
                }
            },
            completeWithTransitionProgressAndVelocity: { [weak cameraController] transitionFraction, velocity in
                if let cameraController {
                    cameraController.completeWithTransitionProgress(transitionFraction, velocity: velocity, dismissing: false)
                }
            })
    }
    
    public func proceedWithStoryUpload(target: Stories.PendingTarget, results: [MediaEditorScreenResult], existingMedia: EngineMedia?, forwardInfo: Stories.PendingForwardInfo?, externalState: MediaEditorTransitionOutExternalState, commit: @escaping (@escaping () -> Void) -> Void) {
        guard let results = results as? [MediaEditorScreenImpl.Result] else {
            return
        }
        let context = self.context
        let targetPeerId: EnginePeer.Id?
        switch target {
        case let .peer(peerId):
            targetPeerId = peerId
        case .myStories:
            targetPeerId = context.account.peerId
        case .botPreview:
            targetPeerId = nil
        }
        
        let folders: [Int64] = results.first?.options.folderIds ?? []

        if let rootTabController = self.rootTabController {
            if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController}) {
                rootTabController.selectedIndex = index
            }
            if forwardInfo != nil {
                var viewControllers = self.viewControllers
                var dismissNext = false
                var range: Range<Int>?
                for i in (0 ..< viewControllers.count).reversed() {
                    let controller = viewControllers[i]
                    if controller is MediaEditorScreen {
                        dismissNext = true
                    }
                    if dismissNext {
                        if controller !== self.rootTabController {
                            if let current = range {
                                range = current.lowerBound - 1 ..< current.upperBound
                            } else {
                                range = i ..< i
                            }
                        } else {
                            break
                        }
                    }
                }
                if let range {
                    viewControllers.removeSubrange(range)
                    self.setViewControllers(viewControllers, animated: false)
                }
            } else if self.viewControllers.contains(where: { $0 is PeerInfoStoryGridScreen }) {
                var viewControllers: [UIViewController] = []
                for i in (0 ..< self.viewControllers.count) {
                    let controller = self.viewControllers[i]
                    if i == 0 {
                        viewControllers.append(controller)
                    } else if controller is MediaEditorScreen {
                        viewControllers.append(controller)
                    } else if controller is ShareWithPeersScreen {
                        viewControllers.append(controller)
                    }
                }
                self.setViewControllers(viewControllers, animated: false)
            }
        }
        
        let completionImpl: () -> Void = { [weak self] in
            guard let self else {
                return
            }
            
            var chatListController: ChatListControllerImpl?
            
            if externalState.isPeerArchived {
                var viewControllers = self.viewControllers
                
                let archiveController = ChatListControllerImpl(context: context, location: .chatList(groupId: .archive), controlsHistoryPreload: false, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: false)
                if !externalState.isForcedTarget {
                    externalState.transitionOut = archiveController.storyCameraTransitionOut()
                }
                chatListController = archiveController
                viewControllers.insert(archiveController, at: 1)
                self.setViewControllers(viewControllers, animated: false)
            } else {
                chatListController = self.chatListController as? ChatListControllerImpl
                if !externalState.isForcedTarget {
                    externalState.transitionOut = chatListController?.storyCameraTransitionOut()
                }
            }
             
            if let chatListController {
                let _ = (chatListController.hasPendingStories
                |> filter { $0 }
                |> take(1)
                |> timeout(externalState.isPeerArchived ? 0.5 : 0.25, queue: .mainQueue(), alternate: .single(true))
                |> deliverOnMainQueue).startStandalone(completed: { [weak chatListController] in
                    guard let chatListController else {
                        return
                    }
                    
                    if let targetPeerId {
                        chatListController.scrollToStories(peerId: targetPeerId)
                    }
                    Queue.mainQueue().justDispatch {
                        commit({})
                    }
                })
            } else {
                Queue.mainQueue().justDispatch {
                    commit({})
                }
            }
        }
        
        if let _ = self.chatListController as? ChatListControllerImpl {
            var index: Int32 = 0
            let groupingId = Int32.random(in: 2000000 ..< Int32.max)
            for result in results {
                var media: EngineStoryInputMedia?
                
                if let mediaResult = result.media {
                    switch mediaResult {
                    case let .image(image, dimensions):
                        let tempFile = EngineTempBox.shared.tempFile(fileName: "file")
                        defer {
                            EngineTempBox.shared.dispose(tempFile)
                        }
                        if let imageData = compressImageToJPEG(image, quality: 0.7, tempFilePath: tempFile.path) {
                            media = .image(dimensions: dimensions, data: imageData, stickers: result.stickers)
                        }
                    case let .video(content, firstFrameImage, values, duration, dimensions):
                        let adjustments: VideoMediaResourceAdjustments
                        if let valuesData = try? JSONEncoder().encode(values) {
                            let data = EngineMemoryBuffer(data: valuesData)
                            let digest = EngineMemoryBuffer(data: data.md5Digest())
                            adjustments = VideoMediaResourceAdjustments(data: data, digest: digest, isStory: true)
                            
                            let resource: TelegramMediaResource
                            switch content {
                            case let .imageFile(path):
                                resource = LocalFileVideoMediaResource(randomId: Int64.random(in: .min ... .max), path: path, adjustments: adjustments)
                            case let .videoFile(path):
                                resource = LocalFileVideoMediaResource(randomId: Int64.random(in: .min ... .max), path: path, adjustments: adjustments)
                            case let .asset(localIdentifier):
                                resource = VideoLibraryMediaResource(localIdentifier: localIdentifier, conversion: .compress(adjustments))
                            }
                            let tempFile = EngineTempBox.shared.tempFile(fileName: "file")
                            defer {
                                EngineTempBox.shared.dispose(tempFile)
                            }
                            let imageData = firstFrameImage.flatMap { compressImageToJPEG($0, quality: 0.6, tempFilePath: tempFile.path) }
                            let firstFrameFile = imageData.flatMap { data -> EngineTempBoxFile? in
                                let file = EngineTempBox.shared.tempFile(fileName: "image.jpg")
                                if let _ = try? data.write(to: URL(fileURLWithPath: file.path)) {
                                    return file
                                } else {
                                    return nil
                                }
                            }
                            
                            var coverTime: Double?
                            if let coverImageTimestamp = values.coverImageTimestamp {
                                if let trimRange = values.videoTrimRange {
                                    coverTime = min(duration, coverImageTimestamp - trimRange.lowerBound)
                                } else {
                                    coverTime = min(duration, coverImageTimestamp)
                                }
                            }
                            
                            media = .video(dimensions: dimensions, duration: duration, resource: resource, firstFrameFile: firstFrameFile, stickers: result.stickers, coverTime: coverTime)
                        }
                    default:
                        break
                    }
                } else if let existingMedia {
                    media = .existing(media: existingMedia._asMedia())
                }
                
                if let media {
                    #if DEBUG
                    if !"".isEmpty {
                        let _ = context.engine.messages.beginStoryLivestream(peerId: context.account.peerId, rtmp: true, privacy: result.options.privacy, isForwardingDisabled: false, messagesEnabled: true, sendPaidMessageStars: 0).startStandalone()
                    }
                    #endif
                    
                    let _ = (context.engine.messages.uploadStory(
                        target: target,
                        media: media,
                        mediaAreas: result.mediaAreas,
                        text: result.caption.string,
                        entities: generateChatInputTextEntities(result.caption),
                        pin: result.options.pin,
                        privacy: result.options.privacy,
                        isForwardingDisabled: result.options.isForwardingDisabled,
                        period: result.options.timeout,
                        randomId: result.randomId,
                        forwardInfo: forwardInfo,
                        folders: folders,
                        music: result.music,
                        uploadInfo: results.count > 1 ? StoryUploadInfo(groupingId: groupingId, index: index, total: Int32(results.count)) : nil
                    )
                    |> deliverOnMainQueue).startStandalone(next: { stableId in
                        moveStorySource(engine: context.engine, peerId: context.account.peerId, from: result.randomId, to: Int64(stableId))
                    })
                }
                index += 1
            }
            completionImpl()
        }
    }
    
    public func openChats() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController }) {
            rootTabController.selectedIndex = index
        }
    }

    /// Native Pull to Next Chat route: return to the chat list and ask it to
    /// select a dialog matching the source target/strategy/filter settings. The
    /// list owns folder state, so selection stays inside the visible folder
    /// unless "other folders" is enabled.
    public func openNextUnreadChat(targetKinds: Set<String>, currentPeerId: Int64?, strategy: Int, includeMuted: Bool, skipPinned: Bool, otherFolders: Bool, countMarkedUnread: Bool, completion: @escaping (Bool) -> Void) {
        guard let rootTabController = self.rootTabController else {
            completion(false)
            return
        }
        self.popToRoot(animated: false)
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController }) {
            rootTabController.selectedIndex = index
        }
        guard let chatList = self.chatListController as? ChatListControllerImpl else {
            completion(false)
            return
        }
        chatList.selectNextUnreadChat(
            targetKinds: targetKinds,
            currentPeerId: currentPeerId,
            strategy: strategy,
            includeMuted: includeMuted,
            skipPinned: skipPinned,
            searchOtherFolders: otherFolders,
            countMarkedUnread: countMarkedUnread,
            completion: completion
        )
    }
    
    /// Opens the optional Contacts tab, or pushes Contacts over Settings when the tab is hidden. // MARK: AyuGram
    public func openContacts() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
        // MARK: AyuGram
        if let sgContactsTabController = self.sgContactsTabController, let index = rootTabController.controllers.firstIndex(where: { $0 === sgContactsTabController }) {
            rootTabController.selectedIndex = index
            return
        }
        //
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 is PeerInfoScreenImpl }) {
            rootTabController.selectedIndex = index
        }
        
        let contactsController = ContactsController(context: self.context)
        self.contactsController = contactsController
        self.pushViewController(contactsController)
    }
        
    public func openSettings(edit: Bool) {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 is PeerInfoScreenImpl }) {
            rootTabController.selectedIndex = index
        }
        
        if edit {
            self.accountSettingsController?.activateEdit()
        }
    }
    
    public func openBirthdaySetup() {
        self.accountSettingsController?.openBirthdaySetup()
    }
    
    public func openPhotoSetup(completedWithUploadingImage: @escaping (UIImage, Signal<PeerInfoAvatarUploadStatus, NoError>) -> UIView?) {
        self.accountSettingsController?.openAvatarSetup(completedWithUploadingImage: completedWithUploadingImage)
    }
    
    public func openAvatars() {
        if let accountSettingsController = self.accountSettingsController {
            self.rootTabController?.updateControllerLayout(controller: accountSettingsController)
            accountSettingsController.openAvatars()
        }
    }
    
    public func startNewCall() {
        self.callListController?.tabBarActivateSearch()
    }
}

#if SWIFT_PACKAGE
extension MediaEditorScreenImpl.Result: MediaEditorScreenResult {
    public var target: Stories.PendingTarget {
        if let sendAsPeerId = self.options.sendAsPeerId {
            return .peer(sendAsPeerId)
        } else {
            return .myStories
        }
    }
}
#else
extension MediaEditorScreenImpl.Result: @retroactive MediaEditorScreenResult {
    public var target: Stories.PendingTarget {
        if let sendAsPeerId = self.options.sendAsPeerId {
            return .peer(sendAsPeerId)
        } else {
            return .myStories
        }
    }
}
#endif
