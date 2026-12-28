import DITranquillity
import Kingfisher
import UIKit

// The full iOS target uses AppMetrica in both Debug and Release.
#if !targetEnvironment(macCatalyst) && !ANILIBERTY_DEV
import AppMetricaCore
#endif

public protocol DependenciesConfiguration: AnyObject {
    func setup()
    func configuredContainer() -> DIContainer
}

public class DependenciesConfigurationBase: DependenciesConfiguration, Loggable {
    init() {}

    // MARK: - Configure

    public var defaultLoggingTag: LogTag {
        return .unnamed
    }

    private lazy var container: DIContainer = {
        let container = DIContainer()
        container.append(framework: AppFramework.self)
        return container
    }()

    public func configuredContainer() -> DIContainer {
        container
    }

    // MARK: - Setup

    public func setup() {
        self.setupMetrica()
        self.setupLoader()
        self.setupModulesDependencies()
        let modifier = ImageRequestModifier(appConfig: container.resolve())
        KingfisherManager.shared.defaultOptions.append(.requestModifier(modifier))
    }

    private func setupMetrica() {
        #if !targetEnvironment(macCatalyst) && !ANILIBERTY_DEV
        if let key = Keys.yandexMetricaApiKey, !key.isEmpty,
           let config = AppMetricaConfiguration(apiKey: key) {
            AppMetrica.activate(with: config)
        }
        #endif
    }

    private func setupModulesDependencies() {
        // logger
        let logger = Logger()
        let swiftyLogger = SimpleLogger()
        logger.setupLogger(swiftyLogger)
        Logger.setSharedInstance(logger)
    }

    private func setupLoader() {
        MRLoaderManager.configure(with: MRLoaderView.self)
    }
}
