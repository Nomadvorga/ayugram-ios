import UIKit
import TelegramCore
import SwiftSignalKit
import AccountContext

extension PeerInfoScreenNode {
    func ayuPhotos() {
        guard let host = self.controller, self.peerId == self.context.account.peerId else { return }
        host.present(UINavigationController(rootViewController: AyuPhotoList(context: self.context, peerId: self.peerId, removable: true)), animated: true)
    }
}

final class AyuPhotoList: UITableViewController {
    private let context: AccountContext
    private let peerId: EnginePeer.Id
    private let removable: Bool
    private let request = MetaDisposable()
    private var previews = DisposableSet()
    private var images: [Int: UIImage] = [:]
    private var photos: [TelegramPeerPhoto] = []
    private var selected = Set<Int>()
    private var busy = false
    private var nextOffset: Int32?
    private var fetching = Set<Int>()

    init(context: AccountContext, peerId: EnginePeer.Id, removable: Bool) {
        self.context = context
        self.peerId = peerId
        self.removable = removable && peerId == context.account.peerId
        super.init(style: .plain)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { self.request.dispose(); self.previews.dispose() }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.tableView.rowHeight = 76
        if self.removable {
            self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
            self.navigationItem.rightBarButtonItems = [UIBarButtonItem(barButtonSystemItem: .trash, target: self, action: #selector(confirmRemoval)), UIBarButtonItem(title: "Все", style: .plain, target: self, action: #selector(toggleAll))]
        }
        self.reloadPhotos()
    }

    private func reloadPhotos() {
        self.previews.dispose()
        self.previews = DisposableSet()
        self.images.removeAll()
        self.fetching.removeAll()
        self.photos.removeAll()
        self.selected.removeAll()
        self.tableView.reloadData()
        self.nextOffset = 0
        self.loadPage()
    }

    @objc private func loadPage() {
        guard let offset = self.nextOffset else { return }
        self.nextOffset = nil
        self.busy = true
        self.tableView.tableFooterView = nil
        self.title = "Загрузка…"
        self.request.set((self.context.engine.peers.peerPhotoPage(peerId: self.peerId, offset: offset) |> deliverOnMainQueue).start(next: { [weak self] page in
            guard let self else { return }
            if let page {
                var ids = Set(self.photos.map { $0.image.imageId })
                self.photos.append(contentsOf: page.photos.filter { (!self.removable || $0.reference != nil) && ids.insert($0.image.imageId).inserted })
                self.nextOffset = page.nextOffset
            } else { self.nextOffset = offset }
            if self.nextOffset != nil {
                let more = UIButton(type: .system)
                more.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: 50)
                more.setTitle(page == nil ? "Повторить загрузку" : "Загрузить ещё", for: .normal)
                more.addTarget(self, action: #selector(loadPage), for: .touchUpInside)
                self.tableView.tableFooterView = more
            }
            self.busy = false
            self.refresh()
        }))
    }

    private func refresh() {
        self.title = self.selected.isEmpty ? "Фото · \(self.photos.count)" : "Выбрано · \(self.selected.count)"
        self.navigationItem.rightBarButtonItems?.first?.isEnabled = !self.selected.isEmpty && !self.busy
        self.tableView.reloadData()
    }
    @objc private func close() { self.navigationController?.dismiss(animated: true) }
    @objc private func toggleAll() {
        guard !self.busy else { return }
        self.selected = self.selected.count == self.photos.count ? [] : Set(self.photos.indices)
        self.refresh()
    }
    @objc private func confirmRemoval() {
        guard !self.busy, self.removable, !self.selected.isEmpty else { return }
        guard let indices = Self.removalOrder(selected: self.selected, count: self.photos.count) else { return }
        let refs = indices.compactMap { self.photos[$0].reference }
        guard refs.count == indices.count else { return }
        let confirm = UIAlertController(title: "Удалить выбранные фотографии?", message: "Из профиля Telegram будут удалены фотографии (\(refs.count)). Это действие нельзя отменить.", preferredStyle: .alert)
        confirm.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        confirm.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.busy = true
            self.nextOffset = nil
            self.tableView.tableFooterView = nil
            self.remove(refs, index: 0)
        })
        self.present(confirm, animated: true)
    }

    static func removalOrder(selected: Set<Int>, count: Int) -> [Int]? {
        guard !selected.isEmpty, selected.allSatisfy({ $0 >= 0 && $0 < count }) else { return nil }
        return selected.sorted(by: >)
    }

    private func remove(_ refs: [TelegramMediaImageReference], index: Int) {
        guard index < refs.count, self.removable, !self.context.isFrozen, self.context.account.peerId == self.peerId, AyuProfileTools.enabled("profile_photo_remover"), self.view.window != nil else { self.reloadPhotos(); return }
        let end = min(index + 50, refs.count)
        self.title = "Удаление · \(end)/\(refs.count)"
        let batch = Array(refs[index..<end])
        self.request.set((self.context.engine.accountData.removeProfilePhotos(references: batch) |> deliverOnMainQueue).start(next: { [weak self] count in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.view.window != nil else { return }
                if count == batch.count {
                    self.remove(refs, index: end)
                } else {
                    self.reloadPhotos()
                    AyuProfileTools.message(self, "Удаление остановлено", "Telegram подтвердил удаление \(index + count) из \(refs.count) фото.", copy: false)
                }
            }
        }))
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { self.photos.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "photo") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "photo")
        let index = indexPath.row
        let photo = self.photos[index]
        cell.textLabel?.text = "Фото \(index + 1)"
        cell.detailTextLabel?.text = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(photo.date)), dateStyle: .medium, timeStyle: .short)
        cell.accessoryType = self.selected.contains(index) ? .checkmark : .none
        cell.imageView?.image = self.images[index]
        if self.images[index] == nil, let rep = photo.image.representations.first, self.fetching.insert(index).inserted {
            let resources = self.context.engine.resources
            let id = EngineMediaResource(rep.resource).id
            self.previews.add((resources.fetch(reference: .media(media: .standalone(media: photo.image), resource: rep.resource), userLocation: .peer(self.peerId), userContentType: .image) |> deliverOnMainQueue).start(error: { [weak self] _ in
                self?.fetching.remove(index)
            }, completed: { [weak self] in
                guard let self else { return }
                self.fetching.remove(index)
                guard let path = resources.completedResourcePath(id: id), let image = UIImage(contentsOfFile: path) else { return }
                self.images[index] = image
                if let cell = self.tableView.cellForRow(at: indexPath) { cell.imageView?.image = image; cell.setNeedsLayout() }
            }))
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !self.busy else { return }
        if self.removable {
            if !self.selected.insert(indexPath.row).inserted { self.selected.remove(indexPath.row) }
            self.refresh()
        } else if let rep = self.photos[indexPath.row].image.representations.last {
            let photo = self.photos[indexPath.row]
            let viewer = UIViewController()
            let view = UIImageView(image: self.images[indexPath.row])
            view.contentMode = .scaleAspectFit
            view.backgroundColor = .black
            viewer.view = view
            self.navigationController?.pushViewController(viewer, animated: true)
            let resources = self.context.engine.resources
            viewer.title = "Загрузка…"
            self.previews.add((resources.fetch(reference: .media(media: .standalone(media: photo.image), resource: rep.resource), userLocation: .peer(self.peerId), userContentType: .image) |> deliverOnMainQueue).start(error: { [weak viewer] _ in
                viewer?.title = "Фото недоступно"
            }, completed: { [weak viewer, weak view] in
                guard let viewer, let path = resources.completedResourcePath(id: EngineMediaResource(rep.resource).id), let image = UIImage(contentsOfFile: path) else { viewer?.title = "Фото недоступно"; return }
                view?.image = image
                viewer.title = nil
            }))
        }
    }
}
