import UIKit

// MARK: - Scene Delegate
// Scene-based life cycle обязателен для приложений, собранных с iOS 27 SDK.
// Окно создаётся программно через UIWindow(windowScene:) (без storyboard и UIScreen.main).
// Сессия kernel R/W — та же самая, что хранит AppDelegate, поэтому при уходе сцены в фон
// гарантированно вызывается krw_deinit для активной сессии пользователя.

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var appDelegate: AppDelegate? {
        UIApplication.shared.delegate as? AppDelegate
    }

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let manager: JailbreakManager
        if let appDelegate = appDelegate {
            manager = appDelegate.sharedJailbreakManager()
        } else {
            manager = JailbreakManager(backend: TerminusBackendImpl())
        }

        let mainController = MainController(jailbreakManager: manager)
        let navigation = UINavigationController(rootViewController: mainController)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
        appDelegate?.window = window
    }

    /// В scene lifecycle именно этот метод вызывается при сворачивании приложения —
    /// выполняем безопасный krw_deinit через background task (как в upstream Terminus).
    func sceneDidEnterBackground(_ scene: UIScene) {
        appDelegate?.performBackgroundKernelCleanup()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        UIApplication.shared.isIdleTimerDisabled = true
    }
}
