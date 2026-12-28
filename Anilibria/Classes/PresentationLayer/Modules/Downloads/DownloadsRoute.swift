//
//  DownloadsRoute.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import UIKit

protocol DownloadsRoute {
    func openDownloads()
}

extension DownloadsRoute where Self: RouterProtocol {
    func openDownloads() {
        let controller = DownloadsAssembly.createModule()
        PushRouter(target: controller, parent: self.controller).move()
    }
}
