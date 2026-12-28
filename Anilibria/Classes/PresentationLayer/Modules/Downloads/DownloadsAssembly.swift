//
//  DownloadsAssembly.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import UIKit

final class DownloadsAssembly {
    static func createModule() -> DownloadsViewController {
        let downloadService = HLSDownloadServiceImp.shared
        let mainService: MainService = MainAppCoordinator.shared.container.resolve()
        let playerService: PlayerService = MainAppCoordinator.shared.container.resolve()
        let menuService: MenuService = MainAppCoordinator.shared.container.resolve()

        let controller = DownloadsViewController(
            downloadService: downloadService,
            mainService: mainService,
            playerService: playerService,
            menuService: menuService
        )
        return controller
    }
}
