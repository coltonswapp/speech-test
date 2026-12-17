import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import Foundation
import GoogleSignIn
import os
import UIKit

enum AuthProvider: String {
    case apple
    case google
    /// Existing accounts only, such as the App Review login. There is no email sign-up in the app.
    case email
}

struct AuthAccount {
    var title: String
    var subtitle: String
    var isSignedIn: Bool
}

enum AuthServiceError: LocalizedError {
    case canceled
    case operationInProgress
    case nonceUnavailable
    case missingPresentingViewController
    case missingGoogleClientID
    case missingIDToken
    case invalidAppleResponse
    case notSignedIn
    case unsupportedProvider
    case incorrectEmailOrPassword

    var errorDescription: String? {
        switch self {
        case .operationInProgress:
            return "Another account operation is in progress. Please try again."
        case .nonceUnavailable:
            return "Couldn’t start secure sign-in. Please try again."
        case .canceled:
            return nil
        case .missingPresentingViewController:
            return "Sign-in needs a screen to present from."
        case .missingGoogleClientID:
            return "Google Sign-In needs CLIENT_ID and REVERSED_CLIENT_ID in GoogleService-Info.plist. Enable Google in the Firebase console for this iOS app and re-download the plist."
        case .missingIDToken:
            return "Sign-in did not return an ID token."
        case .invalidAppleResponse:
            return "Apple Sign-In returned an incomplete credential."
        case .notSignedIn:
            return "A signed-in account is required."
        case .unsupportedProvider:
            return "This account’s sign-in method can’t be confirmed here."
        case .incorrectEmailOrPassword:
            return "That email and password don’t match an account."
        }
    }
}

/// Owns the Firebase Auth session. Callers read the uid from here.
/// Start after `FirebaseApp.configure()`. Do not create learner documents without a uid.
@MainActor
final class AuthService: NSObject {
    static let shared = AuthService()

    /// Non-anonymous Firebase Auth uid. Apple, Google, and email credentials resolve to this.
    private(set) var userId: String?

    var hasSignedInUserId: Bool { userId != nil }

    var account: AuthAccount {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else {
            return AuthAccount(title: "Account", subtitle: "Not signed in", isSignedIn: false)
        }
        let provider = Self.providerLabel(for: user)
        let name = user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = user.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty {
            let detail = email.flatMap { $0.isEmpty ? nil : $0 } ?? provider
            return AuthAccount(title: name, subtitle: detail, isSignedIn: true)
        }
        if let email, !email.isEmpty {
            return AuthAccount(title: email, subtitle: provider, isSignedIn: true)
        }
        return AuthAccount(title: "Account", subtitle: provider, isSignedIn: true)
    }

    /// The provider account deletion confirms with: Apple when linked, else Google, else email.
    var signInProvider: AuthProvider? {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { return nil }
        return try? Self.deletionProvider(for: user)
    }

    var accountCreationDate: Date? {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { return nil }
        return user.metadata.creationDate
    }

    /// Later profile and learner-data plans must check this before writing `users/{uid}`.
    var canCreateLearnerDocuments: Bool { hasSignedInUserId }

    static let userDidChangeNotification = Notification.Name("AuthService.userDidChange")
    /// Posted after an interactive sign-in succeeds (not a silent session restore
    /// at launch), so the UI can welcome the user back.
    static let didSignInInteractivelyNotification = Notification.Name("AuthService.didSignInInteractively")

    private var authStateHandle: AuthStateDidChangeListenerHandle?
    private var accountOperationInProgress = false
    private var validationTask: Task<Void, Never>?
    private var currentNonce: String?
    private var appleSignInContinuation: CheckedContinuation<Bool, Error>?
    private var appleReauthContinuation: CheckedContinuation<AppleReauthResponse, Error>?
    private var appleAuthorizationController: ASAuthorizationController?
    private weak var presentingWindow: UIWindow?
    private let logger = Logger(subsystem: "com.swappfunc.shizen", category: "Auth")

    /// A fresh Sign in with Apple, for confirming the account before deleting it.
    private struct AppleReauthResponse: Sendable {
        let idToken: String
        let rawNonce: String
        let authorizationCode: String?
    }

    private override init() {
        super.init()
    }

    /// Call once after `FirebaseApp.configure()`.
    func start() {
        applyGoogleConfigurationIfAvailable()
        syncUser(Auth.auth().currentUser)
        guard authStateHandle == nil else { return }
        authStateHandle = Auth.auth().addStateDidChangeListener { [weak self] _, _ in
            Task { @MainActor in
                self?.syncUser(Auth.auth().currentUser)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(validateSession),
            name: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil)
        validateSession()
    }

    /// Recheck restored sessions. A temporary outage must not erase a usable offline session.
    @objc func validateSession() {
        guard !accountOperationInProgress, let user = Auth.auth().currentUser, !user.isAnonymous else { return }
        validationTask?.cancel()
        validationTask = Task {
            if let apple = user.providerData.first(where: { $0.providerID == "apple.com" }) {
                // The SDK can return .notFound together with an error. Keep the state.
                let state = await withCheckedContinuation { continuation in
                    ASAuthorizationAppleIDProvider().getCredentialState(forUserID: apple.uid) { state, _ in
                        continuation.resume(returning: state)
                    }
                }
                if state == .revoked || state == .notFound {
                    invalidateSession(user)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            do {
                _ = try await user.getIDToken(forcingRefresh: true)
            } catch {
                let failure = error as NSError
                let invalid: [AuthErrorCode] = [.userDisabled, .userNotFound, .invalidUserToken, .userTokenExpired]
                if failure.domain == AuthErrors.domain, invalid.contains(where: { $0.rawValue == failure.code }) {
                    invalidateSession(user)
                }
            }
        }
    }

    private func invalidateSession(_ user: User) {
        guard !Task.isCancelled, !accountOperationInProgress, Auth.auth().currentUser === user else { return }
        do {
            try signOut()
        } catch {
            logger.error("Could not clear invalid Firebase session")
        }
    }

    static func signedInUserId() -> String? {
        shared.userId
    }

    /// Use from later plans before creating `users/{uid}`, progress, or folders.
    static func requireSignedInUserId() throws -> String {
        guard let uid = shared.userId else {
            throw AuthServiceError.notSignedIn
        }
        return uid
    }

    /// Returns true when Firebase created the user during this sign-in.
    @discardableResult
    func signIn(with provider: AuthProvider, presenting viewController: UIViewController) async throws -> Bool {
        let created: Bool
        switch provider {
        case .apple:
            created = try await signInWithApple(presenting: viewController)
        case .google:
            created = try await signInWithGoogle(presenting: viewController)
        case .email:
            created = try await signInWithEmail(presenting: viewController)
        }
        // Reached only when sign-in succeeded (a throw returns above). Distinct
        // from the launch-time session restore, which never calls this.
        await MainActor.run {
            NotificationCenter.default.post(name: Self.didSignInInteractivelyNotification, object: self)
        }
        return created
    }

    func signInWithApple(presenting viewController: UIViewController) async throws -> Bool {
        try beginAccountOperation()
        defer { accountOperationInProgress = false }
        start()
        guard let window = viewController.view.window ?? Self.keyWindow() else {
            throw AuthServiceError.missingPresentingViewController
        }
        presentingWindow = window

        let nonce = try Self.randomNonceString()
        currentNonce = nonce

        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        appleAuthorizationController = controller

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            appleSignInContinuation = continuation
            controller.performRequests()
        }
    }

    func signInWithGoogle(presenting viewController: UIViewController) async throws -> Bool {
        try beginAccountOperation()
        defer { accountOperationInProgress = false }
        start()
        applyGoogleConfigurationIfAvailable()
        guard googleClientID() != nil, GIDSignIn.sharedInstance.configuration != nil else {
            throw AuthServiceError.missingGoogleClientID
        }

        do {
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: viewController)
            guard let idToken = result.user.idToken?.tokenString else {
                throw AuthServiceError.missingIDToken
            }
            let credential = GoogleAuthProvider.credential(
                withIDToken: idToken,
                accessToken: result.user.accessToken.tokenString
            )
            return try await signInToFirebase(with: credential)
        } catch let error as AuthServiceError {
            throw error
        } catch {
            throw Self.mappedGoogleError(error)
        }
    }

    /// Signs in to an account that already exists; it never creates one.
    func signInWithEmail(presenting viewController: UIViewController) async throws -> Bool {
        try beginAccountOperation()
        defer { accountOperationInProgress = false }
        start()
        let entry = try await EmailPasswordPrompt.present(
            title: "Sign in with email",
            message: "For existing email accounts. New here? Continue with Apple or Google.",
            actionTitle: "Sign In",
            from: viewController
        )
        do {
            return try await signInToFirebase(
                with: EmailAuthProvider.credential(withEmail: entry.email, password: entry.password)
            )
        } catch {
            throw Self.mappedEmailError(error)
        }
    }

    func signOut() throws {
        guard !accountOperationInProgress else { throw AuthServiceError.operationInProgress }
        try Auth.auth().signOut()
        GIDSignIn.sharedInstance.signOut()
        OnboardingStore.clearAnswers()
        syncUser(nil)
    }

    // MARK: - Account deletion

    /// Deletes the signed-in account (App Store guideline 5.1.1(v)). In order: signs in again with the
    /// account's provider, deletes `users/{uid}` and its subcollections, revokes Sign in with Apple,
    /// deletes the Firebase user, then clears what this device kept for it and signs out.
    ///
    /// Throws `AuthServiceError.canceled` when the learner backs out of the sign-in sheet; nothing has
    /// changed then. Any failure before the Firebase user is deleted leaves them signed in.
    func deleteAccount(presenting viewController: UIViewController) async throws {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else {
            throw AuthServiceError.notSignedIn
        }
        try beginAccountOperation()
        defer { accountOperationInProgress = false }
        let uid = user.uid
        let provider = try Self.deletionProvider(for: user)

        let appleAuthorizationCode = try await reauthenticate(user, provider: provider, presenting: viewController)

        guard Auth.auth().currentUser?.uid == uid else { throw AuthServiceError.notSignedIn }
        LearnerFirestore.isPausedForAccountDeletion = true
        defer { LearnerFirestore.isPausedForAccountDeletion = false }
        try await LearnerFirestore.deleteUserData(uid: uid)

        if let appleAuthorizationCode {
            await revokeAppleToken(appleAuthorizationCode)
        }

        do {
            try await user.delete()
        } catch let error where Self.requiresRecentLogin(error) {
            if let code = try await reauthenticate(user, provider: provider, presenting: viewController) {
                await revokeAppleToken(code)
            }
            try await user.delete()
        }

        if provider == .google {
            // Revokes the app's Google grant; signs Google out as well.
            try? await GIDSignIn.sharedInstance.disconnect()
        }
        clearLocalData(forDeletedUserId: uid)
    }

    private func revokeAppleToken(_ code: String) async {
        do {
            try await Auth.auth().revokeToken(withAuthorizationCode: code)
        } catch {
            // The data is already gone. Finish deletion rather than strand the account.
            logger.error("Apple token revoke failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Signs in again with the account's provider. Returns Apple's new authorization code, for revoking.
    private func reauthenticate(
        _ user: User,
        provider: AuthProvider,
        presenting viewController: UIViewController
    ) async throws -> String? {
        switch provider {
        case .apple:
            let response = try await requestAppleReauth(presenting: viewController)
            guard let code = response.authorizationCode, !code.isEmpty else {
                throw AuthServiceError.invalidAppleResponse
            }
            let credential = OAuthProvider.appleCredential(
                withIDToken: response.idToken,
                rawNonce: response.rawNonce,
                fullName: nil
            )
            try await user.reauthenticate(with: credential)
            return code

        case .google:
            applyGoogleConfigurationIfAvailable()
            guard googleClientID() != nil, GIDSignIn.sharedInstance.configuration != nil else {
                throw AuthServiceError.missingGoogleClientID
            }
            let credential: AuthCredential
            do {
                let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: viewController, hint: user.email)
                guard let idToken = result.user.idToken?.tokenString else {
                    throw AuthServiceError.missingIDToken
                }
                credential = GoogleAuthProvider.credential(
                    withIDToken: idToken,
                    accessToken: result.user.accessToken.tokenString
                )
            } catch let error as AuthServiceError {
                throw error
            } catch {
                throw Self.mappedGoogleError(error)
            }
            try await user.reauthenticate(with: credential)
            return nil

        case .email:
            guard let email = user.email, !email.isEmpty else { throw AuthServiceError.unsupportedProvider }
            let entry = try await EmailPasswordPrompt.present(
                title: "Confirm your password",
                message: "Enter the password for \(email) to delete this account.",
                actionTitle: "Delete Account",
                actionStyle: .destructive,
                fixedEmail: email,
                from: viewController
            )
            do {
                try await user.reauthenticate(
                    with: EmailAuthProvider.credential(withEmail: email, password: entry.password)
                )
            } catch {
                throw Self.mappedEmailError(error)
            }
            return nil
        }
    }

    /// A Sign in with Apple sheet with a new nonce and no scopes, answered by the delegate below.
    private func requestAppleReauth(presenting viewController: UIViewController) async throws -> AppleReauthResponse {
        guard let window = viewController.view.window ?? Self.keyWindow() else {
            throw AuthServiceError.missingPresentingViewController
        }
        presentingWindow = window

        let nonce = try Self.randomNonceString()
        currentNonce = nonce

        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.nonce = Self.sha256(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        appleAuthorizationController = controller

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AppleReauthResponse, Error>) in
            appleReauthContinuation = continuation
            controller.performRequests()
        }
    }

    /// Same bookkeeping as `signOut()` (assigning nil also resets analytics and logs RevenueCat out),
    /// plus everything this device kept for the deleted account, so a later sign-up starts fresh.
    private func clearLocalData(forDeletedUserId uid: String) {
        GIDSignIn.sharedInstance.signOut()
        // Deleting the user already signed Firebase out.
        try? Auth.auth().signOut()
        OnboardingStore.forgetUser(uid)
        ProMembership.removeState(forUserId: uid)
        FreeClipAllowance.removeGrant(forUserId: uid)
        PurchaseAnalytics.clearLastState()
        ClipSeenStore.clear()
        ClipFeedLevel.clear()
        ClipRatingMemory.clear()
        RecentDictionarySearchesStore.clear()
        VocabReviewSettings.reset()
        UserProfileStore.shared.clear()
        syncUser(nil)
    }

    /// Apple first, since only Apple has a token to revoke.
    private static func deletionProvider(for user: User) throws -> AuthProvider {
        let providers = Set(user.providerData.map(\.providerID))
        if providers.contains("apple.com") { return .apple }
        if providers.contains("google.com") { return .google }
        if providers.contains("password") { return .email }
        throw AuthServiceError.unsupportedProvider
    }

    private static func requiresRecentLogin(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == AuthErrors.domain
            && nsError.code == AuthErrorCode.requiresRecentLogin.rawValue
    }

    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    private func beginAccountOperation() throws {
        guard !accountOperationInProgress else { throw AuthServiceError.operationInProgress }
        validationTask?.cancel()
        accountOperationInProgress = true
    }

    private func signInToFirebase(with credential: AuthCredential) async throws -> Bool {
        let result = try await Auth.auth().signIn(with: credential)
        if result.user.isAnonymous {
            try Auth.auth().signOut()
            syncUser(nil)
            throw AuthServiceError.notSignedIn
        }
        syncUser(result.user)
        return result.additionalUserInfo?.isNewUser ?? false
    }

    private static func providerLabel(for user: User) -> String {
        let providers = Set(user.providerData.map(\.providerID))
        if providers.contains("apple.com") { return "Signed in with Apple" }
        if providers.contains("google.com") { return "Signed in with Google" }
        if providers.contains("password") { return "Signed in with email" }
        return "Signed in"
    }

    private func syncUser(_ user: User?) {
        if let user, user.isAnonymous {
            try? Auth.auth().signOut()
            assignUserId(nil)
            return
        }
        assignUserId(user?.uid)
        StaffAccess.refresh()
    }

    private func assignUserId(_ next: String?) {
        let previous = userId
        let changed = previous != next
        userId = next
        if changed {
            UserProfileStore.shared.clear()
            if let previous {
                // Invalidate pending permission requests synchronously, including listener-only logout.
                StudyReminders.disable()
                ProMembership.removeState(forUserId: previous)
            }
            if let next {
                Analytics.identify(userId: next)
            } else {
                Analytics.reset()
            }
            SubscriptionService.userDidChange(next)
            NotificationCenter.default.post(name: Self.userDidChangeNotification, object: self)
        }
        Task { await UserProfileStore.shared.flushSavedBufferIfNeeded() }
    }

    private func applyGoogleConfigurationIfAvailable() {
        guard let clientID = googleClientID() else { return }
        if GIDSignIn.sharedInstance.configuration?.clientID != clientID {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        }
    }

    private func googleClientID() -> String? {
        if let id = FirebaseApp.app()?.options.clientID, !id.isEmpty {
            return id
        }
        return Self.googleServiceInfoValue("CLIENT_ID")
    }

    private static func googleServiceInfoValue(_ key: String) -> String? {
        guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url),
              let value = dict[key] as? String,
              !value.isEmpty
        else {
            return nil
        }
        return value
    }

    private func finishAppleSignIn(_ result: Result<Bool, Error>) {
        guard let continuation = appleSignInContinuation else { return }
        appleSignInContinuation = nil
        appleAuthorizationController = nil
        currentNonce = nil
        continuation.resume(with: result)
    }

    private func finishAppleReauth(_ result: Result<AppleReauthResponse, Error>) {
        guard let continuation = appleReauthContinuation else { return }
        appleReauthContinuation = nil
        appleAuthorizationController = nil
        currentNonce = nil
        continuation.resume(with: result)
    }

    /// Fails whichever Apple request is waiting: a deletion reauth or a sign-in.
    private func failAppleRequest(_ error: Error) {
        if appleReauthContinuation != nil {
            finishAppleReauth(.failure(error))
        } else {
            finishAppleSignIn(.failure(error))
        }
    }

    private static func mappedGoogleError(_ error: Error) -> Error {
        let nsError = error as NSError
        if nsError.domain == kGIDSignInErrorDomain,
           nsError.code == GIDSignInError.canceled.rawValue {
            return AuthServiceError.canceled
        }
        return error
    }

    /// One message for every wrong-credential case, so it doesn't reveal which emails have accounts.
    private static func mappedEmailError(_ error: Error) -> Error {
        let nsError = error as NSError
        let incorrect: [AuthErrorCode] = [.wrongPassword, .invalidCredential, .userNotFound, .invalidEmail]
        if nsError.domain == AuthErrors.domain, incorrect.contains(where: { $0.rawValue == nsError.code }) {
            return AuthServiceError.incorrectEmailOrPassword
        }
        return error
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    private static func randomNonceString(length: Int = 32) throws -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        guard status == errSecSuccess else { throw AuthServiceError.nonceUnavailable }
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        return String(randomBytes.map { charset[Int($0) % charset.count] })
    }

    private static func sha256(_ input: String) -> String {
        let hashed = SHA256.hash(data: Data(input.utf8))
        return hashed.map { String(format: "%02x", $0) }.joined()
    }
}

extension AuthService: ASAuthorizationControllerDelegate {
    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard controller === appleAuthorizationController else { return }
        appleAuthorizationController = nil
        guard let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let nonce = currentNonce,
              let appleIDToken = appleIDCredential.identityToken,
              let idTokenString = String(data: appleIDToken, encoding: .utf8)
        else {
            failAppleRequest(AuthServiceError.invalidAppleResponse)
            return
        }

        if appleReauthContinuation != nil {
            finishAppleReauth(.success(AppleReauthResponse(
                idToken: idTokenString,
                rawNonce: nonce,
                authorizationCode: appleIDCredential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            )))
            return
        }

        let credential = OAuthProvider.appleCredential(
            withIDToken: idTokenString,
            rawNonce: nonce,
            fullName: appleIDCredential.fullName
        )
        Task { @MainActor in
            do {
                let isNewUser = try await signInToFirebase(with: credential)
                finishAppleSignIn(.success(isNewUser))
            } catch {
                finishAppleSignIn(.failure(error))
            }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard controller === appleAuthorizationController else { return }
        if let authError = error as? ASAuthorizationError, authError.code == .canceled {
            failAppleRequest(AuthServiceError.canceled)
            return
        }
        failAppleRequest(error)
    }
}

extension AuthService: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        if let presentingWindow { return presentingWindow }
        if let keyWindow = Self.keyWindow() { return keyWindow }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
            return UIWindow(windowScene: scene)
        }
        // Unreachable during an interactive sign-in; init(frame:) avoids the
        // iOS 26-deprecated UIWindow() no-arg initializer.
        return ASPresentationAnchor(frame: .zero)
    }
}
