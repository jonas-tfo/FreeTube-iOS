import AVFoundation
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // .playback keeps the audio going with the silent switch on, on the lock screen and in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let controller = WebViewController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        if let url = options.urlContexts.first?.url {
            controller.open(url)
        }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let url = contexts.first?.url {
            controller.open(url)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        controller.notifyPage("ftNativeWillResignActive")
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        controller.continuePlaybackInBackground()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        controller.notifyPage("ftNativeWillEnterForeground")
    }
}
