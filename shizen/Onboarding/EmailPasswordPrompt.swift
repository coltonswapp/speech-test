//
//  EmailPasswordPrompt.swift
//  shizen
//
//  The system alert that asks for an email and password, for existing accounts only.
//  Used to sign in and, with the email fixed, to confirm account deletion.
//

import UIKit

@MainActor
enum EmailPasswordPrompt {
    struct Entry {
        let email: String
        let password: String
    }

    /// Throws `AuthServiceError.canceled` when the user backs out. With `fixedEmail`, asks only for
    /// the password. The action stays disabled until every field has text.
    static func present(
        title: String,
        message: String,
        actionTitle: String,
        actionStyle: UIAlertAction.Style = .default,
        fixedEmail: String? = nil,
        from viewController: UIViewController
    ) async throws -> Entry {
        guard viewController.viewIfLoaded?.window != nil, viewController.presentedViewController == nil else {
            throw AuthServiceError.missingPresentingViewController
        }

        return try await withCheckedThrowingContinuation { continuation in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)

            let submit = UIAlertAction(title: actionTitle, style: actionStyle) { [weak alert] _ in
                let fields = alert?.textFields ?? []
                continuation.resume(returning: Entry(
                    email: fixedEmail ?? trimmed(fields.first?.text),
                    password: fields.last?.text ?? ""
                ))
            }
            submit.isEnabled = false

            let updateSubmit = UIAction { [weak alert, weak submit] _ in
                let fields = alert?.textFields ?? []
                submit?.isEnabled = !fields.isEmpty && fields.allSatisfy { !trimmed($0.text).isEmpty }
            }

            if fixedEmail == nil {
                alert.addTextField { field in
                    field.placeholder = "Email"
                    field.textContentType = .username
                    field.keyboardType = .emailAddress
                    field.autocapitalizationType = .none
                    field.autocorrectionType = .no
                    field.addAction(updateSubmit, for: .editingChanged)
                }
            }
            alert.addTextField { field in
                field.placeholder = "Password"
                field.textContentType = .password
                field.isSecureTextEntry = true
                field.addAction(updateSubmit, for: .editingChanged)
            }

            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                continuation.resume(throwing: AuthServiceError.canceled)
            })
            alert.addAction(submit)
            viewController.present(alert, animated: true)
        }
    }

    private static func trimmed(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
