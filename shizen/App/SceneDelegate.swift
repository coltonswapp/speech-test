//
//  SceneDelegate.swift
//  shizen
//
//  Created by Colton Swapp on 4/19/26.
//

import InteractionKit
import NNKit
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let windowScene = (scene as? UIWindowScene) else { return }
        window = UIWindow(windowScene: windowScene)

        let initialViewController: UIViewController
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--japanese-tts-playground") {
            initialViewController = JapaneseTTSPlaygroundViewController()
        } else {
            initialViewController = MainViewController()
        }
        #else
        initialViewController = MainViewController()
        #endif
        let root = UINavigationController(rootViewController: initialViewController)
        window?.rootViewController = root
        window?.makeKeyAndVisible()
        #if DEBUG
        TempNaturalPreviewDriver.run(from: root) // TEMP-PREVIEW
        #endif
        ExplosionManager.prepare(windowScene: windowScene)
        ExplosionManager.emojis = ExperimentSettings.explosionEmojis
        DialogueScenarioCollectionCatalog.prefetchConfiguredCollections()
        ScrubbableSentenceView.onRangeSelectionModeEntered = {
            ToastManager.shared.showBanner(symbol: "hand.draw.fill", text: "Multi-select")
        }
        ExperimentSettings.applySpanHighlightStyle()
        // QA notes: CSFeedbackKit. A screenshot offers the composer (CSFeedback.json "triggers").
        CSFeedbackSetup.start()
        // Cold launch from a shizen://clip/<id> link.
        for context in connectionOptions.urlContexts {
            ClipLinkOpener.handleOpenURL(context.url, in: window)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            if ClipLinkOpener.handleOpenURL(context.url, in: window) { continue }
            _ = AuthService.shared.handleOpenURL(context.url)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // Called when the scene has moved from an inactive state to an active state.
        // Use this method to restart any tasks that were paused (or not yet started) when the scene was inactive.
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        AuthService.shared.validateSession()
        Task { await SubscriptionService.refresh() }
        if let uid = AuthService.shared.userId, OnboardingStore.pendingProfile(for: uid) != nil {
            Task { await UserProfileStore.shared.flushSavedBufferIfNeeded() }
        }
        // Use this method to undo the changes made on entering the background.
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to save data, release shared resources, and store enough scene-specific state information
        // to restore the scene back to its current state.
    }


}

