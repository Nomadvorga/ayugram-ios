import AccountContext
import ItemListUI

final class AyuChannelItemListController: ItemListController, AyuPluginObservedScreen {
    let ayuScreen = AyuScreenObserver()

    override func viewWillAppear(_ animated: Bool) {
        self.ayuScreen.willAppear()
        super.viewWillAppear(animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        let revision = self.ayuScreen.revision
        super.viewDidAppear(animated)
        self.ayuScreen.didAppear(self, revision: revision)
    }

    override func viewWillDisappear(_ animated: Bool) {
        self.ayuScreen.willDisappear(self)
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        self.ayuScreen.didDisappear(self)
        super.viewDidDisappear(animated)
    }
}
