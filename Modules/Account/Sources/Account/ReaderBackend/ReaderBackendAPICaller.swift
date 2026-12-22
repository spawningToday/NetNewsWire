//
//  ReaderBackendAPICaller.swift
//  Account
//
//  Created by NetNewsWire on 12/22/26.
//  Copyright © 2026 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import RSWeb
import Secrets

@MainActor final class ReaderBackendAPICaller {

	static let statusChunkSize = 500
	private static let jsonContentType = "application/json; charset=utf-8"

	private let session = URLSession.makeWebserviceSession()
	private var suspended = false

	var credentials: Credentials?
	var accountSettings: AccountSettings?

	/// Keychain server key: host, port, and path, so accounts on one host don't share credentials.
	var server: String? {
		guard let apiBaseURL, let host = apiBaseURL.host else {
			return nil
		}
		var server = host
		if let port = apiBaseURL.port {
			server += ":\(port)"
		}
		var path = apiBaseURL.path
		while path.hasSuffix("/") {
			path.removeLast()
		}
		server += path
		return server
	}

	private var apiBaseURL: URL? {
		accountSettings?.endpointURL
	}

	func suspend() {
		session.cancelAll()
		suspended = true
	}

	func resume() {
		suspended = false
	}

	// MARK: - Auth

	func validateCredentials(endpoint: URL) async throws -> Credentials? {
		if suspended {
			throw WebserviceError.suspended
		}
		guard let credentials else {
			throw CredentialsError.missingAccessToken
		}

		let callURL = endpoint.appendingPathComponent("auth/me")
		let request = URLRequest(url: callURL, credentials: credentials)

		do {
			let (_, user) = try await session.send(request: request, resultType: ReaderBackendUserResponse.self)
			guard let user else {
				throw WebserviceError.noData
			}
			return Credentials(type: credentials.type, username: user.email ?? user.id, secret: credentials.secret)
		} catch {
			if case WebserviceError.httpError(let status, _) = error {
				if status == HTTPResponseCode.unauthorized {
					return nil
				}
				if status == HTTPResponseCode.notFound {
					throw AccountError.urlNotFound
				}
			}
			throw error
		}
	}

	func refreshToken() async throws -> String {
		if suspended {
			throw WebserviceError.suspended
		}
		guard let apiBaseURL else {
			throw CredentialsError.missingEndpointURL
		}
		let callURL = apiBaseURL.appendingPathComponent("auth/refresh")
		var request = URLRequest(url: callURL, credentials: credentials)
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)

		guard let credentials else {
			throw CredentialsError.missingAccessToken
		}
		let payload = ["refresh_token": credentials.secret]
		let data = try JSONEncoder().encode(payload)

		let (_, response) = try await session.send(request: request, method: HTTPMethod.post, data: data, resultType: ReaderBackendAuthRefreshResponse.self)
		guard let response else {
			throw WebserviceError.noData
		}
		return response.accessToken
	}

	// MARK: - Sync

	func sync(cursor: String?) async throws -> ReaderBackendSyncResponse {
		var query = [URLQueryItem]()
		if let cursor {
			query.append(URLQueryItem(name: "cursor", value: cursor))
		}
		return try await fetch("sync", query: query)
	}

	// MARK: - Feeds

	func createFeed(url: String, folderID: String?) async throws -> ReaderBackendCreateFeedResponse {
		let payload = ReaderBackendCreateFeedPayload(url: url, folderID: folderID)
		var request = try makeRequest(path: "feeds")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let data = try JSONEncoder().encode(payload)
		let (_, response) = try await session.send(request: request, method: HTTPMethod.post, data: data, resultType: ReaderBackendCreateFeedResponse.self)
		guard let response else {
			throw WebserviceError.noData
		}
		return response
	}

	func deleteFeed(feedID: String) async throws {
		try await session.send(request: makeRequest(path: "feeds/\(feedID)"), method: HTTPMethod.delete)
	}

	func renameFeed(feedID: String, title: String) async throws {
		let patchPayload = ReaderBackendFeedPatchPayload(title: title, folder: nil)
		var request = try makeRequest(path: "feeds/\(feedID)")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let encoded = try JSONEncoder().encode(patchPayload)
		_ = try await session.send(request: request, method: HTTPMethod.patch, payload: encoded)
	}

	func moveFeed(feedID: String, folderID: String) async throws {
		let patchPayload = ReaderBackendFeedPatchPayload(title: nil, folder: folderID)
		var request = try makeRequest(path: "feeds/\(feedID)")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let encoded = try JSONEncoder().encode(patchPayload)
		_ = try await session.send(request: request, method: HTTPMethod.patch, payload: encoded)
	}

	// MARK: - Folders

	func createFolder(title: String) async throws -> ReaderBackendFolder {
		ReaderBackendFolder(id: title, title: title)
	}

	func renameFolder(folderID: String, title: String) async throws {
		let feedsResponse: ReaderBackendFeedsListResponse = try await fetch("feeds")
		for feed in feedsResponse.feeds where feed.folderID == folderID {
			try await moveFeed(feedID: feed.id, folderID: title)
		}
	}

	func deleteFolder(folderID: String) async throws {
		let feedsResponse: ReaderBackendFeedsListResponse = try await fetch("feeds")
		for feed in feedsResponse.feeds where feed.folderID == folderID {
			try await moveFeed(feedID: feed.id, folderID: "")
		}
	}

	// MARK: - Entries / Article Status

	func updateEntry(id: String, isRead: Bool?, isStarred: Bool?) async throws {
		let payload = ReaderBackendUpdateEntryPayload(isRead: isRead, isStarred: isStarred)
		try await session.send(request: makeRequest(path: "entries/\(id)"), method: HTTPMethod.patch, payload: payload)
	}

	func batchUpdateEntries(ids: [String], isRead: Bool?, isStarred: Bool?) async throws {
		guard !ids.isEmpty else {
			return
		}
		let batchPayload = ReaderBackendBatchUpdatePayload(entryIDs: ids, isRead: isRead, isStarred: isStarred)
		var request = try makeRequest(path: "entries/batch")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let encoded = try JSONEncoder().encode(batchPayload)
		_ = try await session.send(request: request, method: HTTPMethod.post, payload: encoded)
	}

	// MARK: - OPML

	func importOPML(opmlData: Data) async throws -> ReaderBackendOpmlImportResponse {
		let boundary = "Boundary-\(UUID().uuidString)"
		var request = try makeRequest(path: "opml/import")
		request.addValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: HTTPRequestHeader.contentType)

		var body = Data()
		body.append("--\(boundary)\r\n".data(using: .utf8)!)
		body.append("Content-Disposition: form-data; name=\"file\"; filename=\"subscriptions.opml\"\r\n".data(using: .utf8)!)
		body.append("Content-Type: text/xml\r\n\r\n".data(using: .utf8)!)
		body.append(opmlData)
		body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

		let (_, response) = try await session.send(request: request, method: HTTPMethod.post, data: body, resultType: ReaderBackendOpmlImportResponse.self)
		guard let response else {
			throw WebserviceError.noData
		}
		return response
	}

	// MARK: - Highlights

	func createHighlight(entryID: String, text: String, note: String?) async throws -> ReaderBackendHighlightResponse {
		let payload = ReaderBackendHighlightCreatePayload(text: text, note: note)
		var request = try makeRequest(path: "entries/\(entryID)/highlights")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let data = try JSONEncoder().encode(payload)
		let (_, response) = try await session.send(request: request, method: HTTPMethod.post, data: data, resultType: ReaderBackendHighlightResponse.self)
		guard let response else {
			throw WebserviceError.noData
		}
		return response
	}

	// MARK: - Settings

	func getSettings() async throws -> ReaderBackendSettingsResponse {
		try await fetch("settings")
	}

	func updateSettings(_ settings: ReaderBackendSettingsUpdate) async throws {
		var request = try makeRequest(path: "settings")
		request.addValue(Self.jsonContentType, forHTTPHeaderField: HTTPRequestHeader.contentType)
		let encoded = try JSONEncoder().encode(settings)
		_ = try await session.send(request: request, method: HTTPMethod.patch, payload: encoded)
	}
}

// MARK: Private

private extension ReaderBackendAPICaller {

	func makeRequest(path: String, query: [URLQueryItem] = []) throws -> URLRequest {
		if suspended {
			throw WebserviceError.suspended
		}
		return URLRequest(url: try apiURL(path: path, queryItems: query), credentials: credentials)
	}

	func fetch<R: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> R {
		let (_, result) = try await session.send(request: makeRequest(path: path, query: query), resultType: R.self)
		guard let result else {
			throw WebserviceError.noData
		}
		return result
	}

	func apiURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
		guard let apiBaseURL else {
			throw CredentialsError.missingEndpointURL
		}

		let base = apiBaseURL.appendingPathComponent("v1/\(path)")
		guard !queryItems.isEmpty else {
			return base
		}

		guard let url = base.appendingQueryItems(queryItems) else {
			throw WebserviceError.noURL
		}
		return url
	}
}
