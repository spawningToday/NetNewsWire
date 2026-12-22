//
//  ReaderBackendAccountView.swift
//  NetNewsWire-iOS
//
//  Created by NetNewsWire on 12/22/26.
//  Copyright © 2026 Ranchero Software. All rights reserved.
//

import SwiftUI
import AuthenticationServices
import RSCore
import Account
import Secrets

struct ReaderBackendAccountView: View {

	let account: Account?
	let didAddAccount: (() -> Void)?

	@Environment(\.dismiss) private var dismiss
	@State private var serverURLString = ""
	@State private var isValidating = false
	@State private var errorMessage: String?

	var body: some View {
		AccountSetupSheet(accountType: .readerBackend, isWorking: isValidating) {
			Section {
				TextField(NSLocalizedString("Server URL: https://reader.example.com", comment: "Reader Backend server URL"), text: $serverURLString)
					.textContentType(.URL)
					.keyboardType(.URL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
			} header: {
				AccountIconHeader(accountType: .readerBackend)
			}
			Section {
				Button(NSLocalizedString("Sign in with Google", comment: "Sign in with Google")) {
					Task {
						await beginGoogleSignIn()
					}
				}
				.frame(maxWidth: .infinity)
				.disabled(!canSubmit || isValidating)
			} footer: {
				Text(NSLocalizedString("Sign in to your Reader instance to sync your feeds, highlights, and reading progress across your devices.", comment: "Reader Backend"))
					.multilineTextAlignment(.center)
					.frame(maxWidth: .infinity)
			}
		}
		.errorAlert(message: $errorMessage)
		.onAppear {
			loadExistingSettings()
		}
	}

	private var canSubmit: Bool {
		!serverURLString.trimmingWhitespace.isEmpty
	}

	private func loadExistingSettings() {
		guard let account else {
			return
		}
		serverURLString = account.endpointURL?.absoluteString ?? ""
	}

	@MainActor private func beginGoogleSignIn() async {
		guard let endpoint = normalizedEndpointURL(from: serverURLString) else {
			errorMessage = NSLocalizedString("Invalid server URL.", comment: "Invalid server URL")
			return
		}

		isValidating = true
		defer {
			isValidating = false
		}

		let authURL = endpoint.appendingPathComponent("auth/google")
		let callbackScheme = "netnewswire-reader"

		do {
			let callbackURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
				let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: callbackScheme) { url, error in
					if let error {
						continuation.resume(throwing: error)
					} else if let url {
						continuation.resume(returning: url)
					} else {
						continuation.resume(throwing: AccountError.invalidParameter)
					}
				}
				session.prefersEphemeralWebBrowserSession = false
				session.start()
			}

			guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
				  let accessToken = components.queryItems?.first(where: { $0.name == "access_token" })?.value else {
				errorMessage = NSLocalizedString("Unable to authenticate with the server.", comment: "Authentication Error")
				return
			}

			let refreshToken = components.queryItems?.first(where: { $0.name == "refresh_token" })?.value
			let secret = refreshToken ?? accessToken

			let credentials = Credentials(type: .readerBackendJWT, username: "reader", secret: secret)

			if account == nil && AccountManager.shared.duplicateServiceAccount(type: .readerBackend, username: credentials.username, endpoint: endpoint) {
				errorMessage = NSLocalizedString("There is already a Reader account for this user on this server.", comment: "Duplicate Error")
				return
			}

			let account = self.account ?? AccountManager.shared.createAccount(type: .readerBackend)

			try? account.removeCredentials(type: .readerBackendJWT)
			account.endpointURL = endpoint
			do {
				try account.storeCredentials(credentials)
			} catch {
				if self.account == nil {
					AccountManager.shared.deleteAccount(account)
				}
				errorMessage = NSLocalizedString("Keychain error while storing credentials.", comment: "Credentials Error")
				return
			}

			account.triggerRefreshAll()
			dismiss()
			didAddAccount?()
		} catch {
			if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
				return
			}
			errorMessage = error.localizedDescription
		}
	}

	private func normalizedEndpointURL(from string: String) -> URL? {
		var text = string.trimmingWhitespace
		guard !text.isEmpty else {
			return nil
		}
		if !text.contains("://") {
			text = "https://" + text
		}
		while text.hasSuffix("/") {
			text.removeLast()
		}

		guard let url = URL(string: text), let host = url.host, !host.isEmpty else {
			return nil
		}
		return url
	}
}
