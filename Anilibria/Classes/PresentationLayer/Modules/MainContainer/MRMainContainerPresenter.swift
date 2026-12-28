import DITranquillity
import Combine
import UIKit

final class MainContainerPart: DIPart {
    static func load(container: DIContainer) {
        container.register(MainContainerPresenter.init)
            .as(MainContainerEventHandler.self)
            .lifetime(.objectGraph)
    }
}

// MARK: - Presenter

final class MainContainerPresenter {
    private weak var view: MainContainerViewBehavior!
    private var router: MainContainerRoutable!

    private let menuService: MenuService
    private let sessionService: SessionService
    private let mainService: MainService

    private var timingUpdate: AnyCancellable?
    private var bag = Set<AnyCancellable>()

    init(menuService: MenuService,
         sessionService: SessionService,
         mainService: MainService) {
        self.menuService = menuService
        self.sessionService = sessionService
        self.mainService = mainService
    }
}

extension MainContainerPresenter: MainContainerEventHandler {
    func bind(view: MainContainerViewBehavior, router: MainContainerRoutable) {
        self.view = view
        self.router = router
    }

    func didLoad() {
        let items = self.menuService.fetchItems()
        self.view.set(items: items)

        self.menuService.fetchCurrentItem()
            .sink(onNext: { [weak self] type in
                self?.view.set(selected: type)
                self?.router.open(menu: type)
            })
            .store(in: &bag)

        let connectivity = AppConnectivity.shared
        connectivity.initialTab
            .sink { [weak self] tab in self?.select(item: tab) }
            .store(in: &bag)

        connectivity.offlineChanges
            .sink { [weak self] offline in
                guard let self else { return }
                self.timingUpdate = offline ? nil : HLSDownloadServiceImp.shared.restoreMissingTimings(using: self.mainService)
            }
            .store(in: &bag)

        self.view.change(visible: false, for: .collections)
        connectivity.offlineChanges.filter { !$0 }.prefix(1)
            .flatMap { [sessionService] _ in sessionService.fetchState() }
            .sink(onNext: { [weak self] value in
                switch value {
                case .guest:
                    if let current = self?.menuService.getSelected(), current == .collections {
                        self?.menuService.setMenuItem(type: .feed)
                    }
                    self?.view.change(visible: false, for: .collections)
                case .user:
                    self?.view.change(visible: true, for: .collections)
                }

            })
            .store(in: &bag)
    }

    func select(item: MenuItemType) {
        self.menuService.setMenuItem(type: item)
    }
}
