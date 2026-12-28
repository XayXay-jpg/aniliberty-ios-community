//
//  SceneDelegate.swift
//  Anilibria
//
//  Created by Ivan Morozov on 09.02.2026.
//  Copyright © 2026 Иван Морозов. All rights reserved.
//

import UIKit
import Combine

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var storageSubscription: AnyCancellable?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }


        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = .black

#if targetEnvironment(macCatalyst)
        if let titlebar = windowScene.titlebar {
            titlebar.titleVisibility = .hidden
            titlebar.toolbar = nil
        }
#endif

        self.window = window
        MainAppCoordinator.shared.start(on: window)
        let holder: CoreDataHolder = MainAppCoordinator.shared.container.resolve()
        storageSubscription = holder.$storageError.compactMap { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let root = self?.window?.rootViewController, root.presentedViewController == nil else { return }
                let alert = UIAlertController(title: "История временно недоступна", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                root.present(alert, animated: true)
            }
    }
}
