import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import TelegramPresentationData
import AccountContext

public final class SecretChatKeyController: ViewController, AyuPluginObservedScreen {
    public let ayuScreen = AyuScreenObserver()

    private var controllerNode: SecretChatKeyControllerNode {
        return self.displayNode as! SecretChatKeyControllerNode
    }
    
    private let context: AccountContext
    private let fingerprint: SecretChatKeyFingerprint
    private let peer: EnginePeer
    
    private var presentationData: PresentationData
    
    public init(context: AccountContext, fingerprint: SecretChatKeyFingerprint, peer: EnginePeer) {
        self.context = context
        self.fingerprint = fingerprint
        self.peer = peer
        
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.presentationData))
        self.ayuScreen.configure(kind: "secret_key", context: context)
        
        self.navigationPresentation = .modal
        self._hasGlassStyle = true
        
        self.statusBar.statusBarStyle = self.presentationData.theme.rootController.statusBarStyle.style
        self.title = self.presentationData.strings.EncryptionKey_Title
    }
    
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override public func viewWillAppear(_ animated: Bool) {
        self.ayuScreen.willAppear()
        super.viewWillAppear(animated)
    }

    override public func viewDidAppear(_ animated: Bool) {
        let revision = self.ayuScreen.revision
        super.viewDidAppear(animated)
        self.ayuScreen.didAppear(self, revision: revision)
    }

    override public func viewWillDisappear(_ animated: Bool) {
        self.ayuScreen.willDisappear(self)
        super.viewWillDisappear(animated)
    }

    override public func viewDidDisappear(_ animated: Bool) {
        self.ayuScreen.didDisappear(self)
        super.viewDidDisappear(animated)
    }

    override public func loadDisplayNode() {
        self.displayNode = SecretChatKeyControllerNode(context: self.context, presentationData: self.presentationData, fingerprint: self.fingerprint, peer: self.peer, getNavigationController: { [weak self] in
            return self?.navigationController as? NavigationController
        })
        self.displayNodeDidLoad()
    }
    
    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        
        self.controllerNode.containerLayoutUpdated(layout, navigationBarHeight: self.navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
    }
}
