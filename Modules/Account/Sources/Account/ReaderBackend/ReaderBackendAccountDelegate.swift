//
//  ReaderBackendAccountDelegate.swift
//  Account
//
//  Created by NetNewsWire on 12/22/26.
//  Copyright © 2026 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import Articles
import RSCore
import RSParser
import RSWeb
import SyncDatabase
import os
import Secrets

@MainActor final class ReaderBackendAccountDelegate: AccountDelegate {

	weak var account: Account?
	let behaviors: AccountBehaviors = []
	var isOPMLImportInProgress = false

	var server: String? {
		caller.server
	}

	var progressInfo = ProgressInfo() {
		didSet {
			if progressInfo != oldValue {
				postProgressInfoDidChangeNotification()
			}
		}
	}
	let refreshProgress = RSProgress()

	var credentials: Credentials? {
		didSet {
			caller.credentials = credentials
		}
	}

	var accountSettings: AccountSettings? {
		didSet {
			caller.accountSettings = accountSettings
		}
	}

	private let syncDatabase: SyncDatabase
	private let caller: ReaderBackendAPICaller
	private var isSendingArticleStatus = false
	private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NetNewsWire", category: "ReaderBackend")
	private static let sendStatusBatchThreshold = 100
	private static let refreshAllTaskCount = 3

	init(dataFolder: String) {
		let databaseFilePath = (dataFolder as NSString).appendingPathComponent("Sync.sqlite3")
		syncDatabase = SyncDatabase(databasePath: databaseFilePath)
		caller = ReaderBackendAPICaller()

		NotificationCenter.default.addObserver(self, selector: #selector(progressInfoDidChange(_:)), name: .progressInfoDidChange, object: refreshProgress)
	}

	func receiveRemoteNotification(userInfo: [AnyHashable: Any]) async {
	}

	func refreshAll() async throws {
		guard let account else {
			return
		}
		retrieveCredentialsIfNeeded(account)

		refreshProgress.reset()
		refreshProgress.addTasks(Self.refreshAllTaskCount)

		do {
			try await account.logActivity(kind: .refreshAll) {
				try await performSync(account)
			}
		} catch {
			refreshProgress.reset()
			throw AccountError.wrapped(error, account)
		}
	}

	func syncArticleStatus() async throws -> Bool {
		guard let account else {
			return false
		}
		let sentCount = try await sendArticleStatusReturningCount(for: account)
		return sentCount > 0
	}

	func sendArticleStatus() async throws {
		guard let account else {
			return
		}
		_ = try await sendArticleStatusReturningCount(for: account)
	}

	func refreshArticleStatus() async throws {
		guard let account else {
			return
		}
		try await performSync(account)
	}

	func importOPML(opmlFile: URL) async throws {
		guard let account else {
			return
		}
		let opmlData = try Data(contentsOf: opmlFile)
		guard !opmlData.isEmpty else {
			return
		}

		Self.logger.info("ReaderBackend: Importing OPML")
		isOPMLImportInProgress = true
		refreshProgress.addTask()
		defer {
			isOPMLImportInProgress = false
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .importOPML, detail: opmlFile.lastPathComponent) {
				_ = try await caller.importOPML(opmlData: opmlData)
				Self.logger.info("ReaderBackend: Finished importing OPML")
			}
		} catch {
			Self.logger.error("ReaderBackend: OPML import failed: \(error.localizedDescription)")
			throw AccountError.wrapped(error, account)
		}
	}

	func createFolder(name: String) async throws -> Folder {
		guard let account else {
			throw AccountError.invalidParameter
		}
		guard !name.isEmpty else {
			throw AccountError.invalidParameter
		}

		guard let folder = account.ensureFolder(with: name) else {
			throw AccountError.invalidParameter
		}
		folder.externalID = name
		return folder
	}

	func renameFolder(with folder: Folder, to name: String) async throws {
		guard let account else {
			return
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .renameFolder, detail: folder.name) {
				for feed in folder.topLevelFeeds {
					if let feedExternalID = feed.externalID {
						try await caller.moveFeed(feedID: feedExternalID, folderID: name)
					}
				}
				folder.name = name
				folder.externalID = name
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func removeFolder(with folder: Folder) async throws {
		guard let account else {
			return
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .removeFolder, detail: folder.name) {
				for feed in folder.topLevelFeeds {
					if let feedExternalID = feed.externalID {
						try await caller.moveFeed(feedID: feedExternalID, folderID: "")
					}
					account.addFeedToTreeAtTopLevel(feed)
				}
				account.removeFolderFromTree(folder)
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	@discardableResult
	func createFeed(url urlString: String, name: String?, container: Container, validateFeed: Bool) async throws -> Feed {
		guard let account else {
			throw AccountError.invalidParameter
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			return try await account.logActivity(kind: .subscribeFeed, detail: urlString) {
				let folderID = (container as? Folder)?.externalID
				let response = try await caller.createFeed(url: urlString, folderID: folderID)
				let serverFeed = response.feed

				let feed = account.createFeed(with: serverFeed.title, url: serverFeed.url, feedID: serverFeed.id, homePageURL: serverFeed.homePageURL)
				feed.externalID = serverFeed.id

				if let folder = container as? Folder {
					folder.addFeedToTreeAtTopLevel(feed)
				} else {
					account.addFeedToTreeAtTopLevel(feed)
				}

				if let name {
					try await renameFeed(with: feed, to: name)
				}

				return feed
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func renameFeed(with feed: Feed, to name: String) async throws {
		guard let account else {
			return
		}
		guard let externalID = feed.externalID else {
			throw AccountError.invalidParameter
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .renameFeed, detail: feed.url) {
				try await caller.renameFeed(feedID: externalID, title: name)
				feed.editedName = name
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func removeFeed(feed: Feed, container: Container) async throws {
		guard let account else {
			return
		}
		guard let externalID = feed.externalID else {
			throw AccountError.invalidParameter
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .removeFeed, detail: feed.url) {
				try await caller.deleteFeed(feedID: externalID)
				account.clearFeedSettings(feed)
				account.removeAllInstancesOfFeedFromTreeAtAllLevels(feed)
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func addFeed(feed: Feed, container: Container) async throws {
		guard let account else {
			return
		}
		try await account.logActivity(kind: .addFeed, detail: feed.url) {
			if let folder = container as? Folder {
				guard let feedExternalID = feed.externalID else {
					throw AccountError.invalidParameter
				}
				let folderName = folder.externalID ?? folder.name ?? ""

				refreshProgress.addTask()
				defer {
					refreshProgress.completeTask()
				}

				do {
					try await caller.moveFeed(feedID: feedExternalID, folderID: folderName)
					account.removeFeedFromTreeAtTopLevel(feed)
					for otherFolder in account.folders ?? [] where otherFolder !== folder {
						otherFolder.removeFeedFromTreeAtTopLevel(feed)
					}
					folder.addFeedToTreeAtTopLevel(feed)
				} catch {
					throw AccountError.wrapped(error, account)
				}
			} else if let containerAccount = container as? Account {
				containerAccount.addFeedIfNotInAnyFolder(feed)
			}
		}
	}

	func moveFeed(feed: Feed, sourceContainer: Container, destinationContainer: Container) async throws {
		guard let account else {
			return
		}
		guard let feedExternalID = feed.externalID else {
			throw AccountError.invalidParameter
		}
		let folderName: String
		if let folder = destinationContainer as? Folder {
			folderName = folder.externalID ?? folder.name ?? ""
		} else {
			folderName = ""
		}

		refreshProgress.addTask()
		defer {
			refreshProgress.completeTask()
		}

		do {
			try await account.logActivity(kind: .moveFeed, detail: feed.url) {
				try await caller.moveFeed(feedID: feedExternalID, folderID: folderName)
				sourceContainer.removeFeedFromTreeAtTopLevel(feed)
				destinationContainer.addFeedToTreeAtTopLevel(feed)
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func restoreFeed(feed: Feed, container: Container) async throws {
		guard let account else {
			return
		}
		if let existingFeed = account.existingFeed(withURL: feed.url) {
			try await account.addFeed(existingFeed, container: container)
		} else {
			try await createFeed(url: feed.url, name: feed.editedName, container: container, validateFeed: true)
		}
	}

	func restoreFolder(folder: Folder) async throws {
		guard let account else {
			return
		}
		guard let folderName = folder.name, !folderName.isEmpty else {
			throw AccountError.invalidParameter
		}

		do {
			try await account.logActivity(kind: .restoreFolder, detail: folderName) {
				folder.externalID = folderName

				let feeds = folder.topLevelFeeds
				folder.topLevelFeeds.removeAll()
				account.addFolderToTree(folder)

				for feed in feeds {
					do {
						try await restoreFeed(feed: feed, container: folder)
					} catch {
						Self.logger.error("ReaderBackend: Restore folder feed error: \(error.localizedDescription)")
						account.postSyncError(error, operation: "Restoring feed")
					}
				}
			}
		} catch {
			throw AccountError.wrapped(error, account)
		}
	}

	func markArticles(articleIDs: Set<String>, statusKey: ArticleStatus.Key, flag: Bool) async throws {
		guard let account else {
			return
		}
		let changedArticleIDs = await account.updateStatusesAsync(articleIDs: articleIDs, statusKey: statusKey, flag: flag)
		let syncStatuses = Set(changedArticleIDs.map { articleID in
			SyncStatus(articleID: articleID, key: SyncStatus.Key(statusKey), flag: flag)
		})

		await syncDatabase.insertStatuses(syncStatuses)
		if !syncStatuses.isEmpty {
			NotificationCenter.default.post(name: .AccountDidQueueArticleStatuses, object: account)
		}
		if let count = try? await syncDatabase.selectPendingCount(), count > Self.sendStatusBatchThreshold {
			Task { try? await sendArticleStatus() }
		}
	}

	func accountDidInitialize() {
		guard let account else {
			return
		}
		retrieveCredentialsIfNeeded(account)
		syncDatabase.resetAllSelectedForProcessing()
	}

	func accountWillBeDeleted() {
	}

	static func validateCredentials(credentials: Credentials, endpoint: URL?) async throws -> Credentials? {
		guard let endpoint else {
			throw WebserviceError.noURL
		}

		let caller = ReaderBackendAPICaller()
		caller.credentials = credentials
		return try await caller.validateCredentials(endpoint: endpoint)
	}

	func vacuumDatabases() async {
		guard let account else {
			return
		}
		await account.logActivity(kind: .vacuumDatabase, detail: AppConfig.relativeDataPath(syncDatabase.databasePath)) {
			await syncDatabase.vacuum()
		}
	}

	// MARK: Suspend and Resume

	func suspendNetwork() {
		caller.suspend()
	}

	func resume() {
		if let account {
			retrieveCredentialsIfNeeded(account)
		}
		caller.resume()
	}

	// MARK: - Notifications

	@objc func progressInfoDidChange(_ notification: Notification) {
		progressInfo = refreshProgress.progressInfo
	}
}

// MARK: Private

private extension ReaderBackendAccountDelegate {

	func retrieveCredentialsIfNeeded(_ account: Account) {
		guard credentials == nil else {
			return
		}
		credentials = try? account.retrieveCredentials(type: .readerBackendJWT)
	}

	func performSync(_ account: Account) async throws {
		do {
			try await account.logActivity(kind: .refreshFeedList, successMessage: { "\($0.feeds) feeds, \($0.folders) folders" }, { () -> (folders: Int, feeds: Int) in
				let storedCursor = UserDefaults.standard.string(forKey: "ReaderBackend.syncCursor.\(account.accountID)")
				var cursor = storedCursor
				var allEntries: [ReaderBackendEntry] = []
				var folderCount = 0
				var feedCount = 0

				var hasMore = true
				while hasMore {
					let response = try await self.caller.sync(cursor: cursor)

					if cursor == storedCursor {
						BatchUpdate.shared.perform {
							self.syncFolders(account, response.folders)
							self.syncFeeds(account, response.feeds)
						}
						folderCount = response.folders.count
						feedCount = response.feeds.count
						self.refreshProgress.completeTask()
					}

					allEntries.append(contentsOf: response.entries)
					cursor = response.cursor
					hasMore = response.hasMore ?? false

					if let newCursor = response.cursor {
						UserDefaults.standard.set(newCursor, forKey: "ReaderBackend.syncCursor.\(account.accountID)")
					}
				}

				self.refreshProgress.completeTask()

				await self.processEntries(account: account, entries: allEntries)
				self.refreshProgress.completeTask()

				return (folders: folderCount, feeds: feedCount)
			})
		} catch {
			account.postSyncError(error, operation: "Syncing account")
			throw error
		}
	}

	func syncFolders(_ account: Account, _ serverFolders: [ReaderBackendFolder]) {
		assert(Thread.isMainThread)

		Self.logger.info("ReaderBackend: Syncing folders with \(serverFolders.count) folders")

		let serverFolderIDs = Set(serverFolders.map(\.id))

		if let folders = account.folders {
			for folder in folders {
				if !serverFolderIDs.contains(folder.externalID ?? "") {
					account.removeFolderFromTree(folder)
				}
			}
		}

		let folderDict = externalIDToFolderDictionary(with: account.folders)

		for serverFolder in serverFolders {
			if let folder = folderDict[serverFolder.id] {
				if folder.name != serverFolder.title {
					folder.name = serverFolder.title
				}
			} else {
				let folder = Folder(account: account, name: serverFolder.title)
				folder.externalID = serverFolder.id
				account.addFolderToTree(folder)
			}
		}
	}

	func syncFeeds(_ account: Account, _ serverFeeds: [ReaderBackendFeed]) {
		assert(Thread.isMainThread)

		Self.logger.info("ReaderBackend: Syncing feeds with \(serverFeeds.count) feeds")

		let serverFeedIDs = Set(serverFeeds.map(\.id))

		// Remove feeds no longer on the server.
		if let folders = account.folders {
			for folder in folders {
				for feed in folder.topLevelFeeds {
					if !serverFeedIDs.contains(feed.feedID) {
						account.clearFeedSettings(feed)
						folder.removeFeedFromTreeAtTopLevel(feed)
					}
				}
			}
		}
		for feed in account.topLevelFeeds {
			if !serverFeedIDs.contains(feed.feedID) {
				account.clearFeedSettings(feed)
				account.removeFeedFromTreeAtTopLevel(feed)
			}
		}

		let folderDict = externalIDToFolderDictionary(with: account.folders)

		for serverFeed in serverFeeds {
			let feedID = serverFeed.id
			if let existingFeed = account.existingFeed(withFeedID: feedID) {
				existingFeed.name = serverFeed.title
				existingFeed.editedName = nil
				existingFeed.homePageURL = serverFeed.homePageURL

				// Move to correct folder.
				if let folderID = serverFeed.folderID, let folder = folderDict[folderID] {
					if !folder.topLevelFeeds.contains(existingFeed) {
						account.removeFeedFromTreeAtTopLevel(existingFeed)
						for otherFolder in account.folders ?? [] where otherFolder !== folder {
							otherFolder.removeFeedFromTreeAtTopLevel(existingFeed)
						}
						folder.addFeedToTreeAtTopLevel(existingFeed)
					}
				}
			} else {
				let newFeed = account.createFeed(with: serverFeed.title, url: serverFeed.url, feedID: feedID, homePageURL: serverFeed.homePageURL)
				newFeed.externalID = feedID

				if let folderID = serverFeed.folderID, let folder = folderDict[folderID] {
					folder.addFeedToTreeAtTopLevel(newFeed)
				} else {
					account.addFeedToTreeAtTopLevel(newFeed)
				}
			}
		}
	}

	func externalIDToFolderDictionary(with folders: Set<Folder>?) -> [String: Folder] {
		guard let folders else {
			return [:]
		}

		let pairs = folders.compactMap { folder -> (String, Folder)? in
			guard let externalID = folder.externalID else {
				return nil
			}
			return (externalID, folder)
		}
		return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
	}

	func processEntries(account: Account, entries: [ReaderBackendEntry]) async {
		let parsedItems = mapEntriesToParsedItems(entries: entries)
		let feedIDsAndItems = Dictionary(grouping: parsedItems, by: { item in item.feedURL }).mapValues { Set($0) }
		await account.updateAsync(feedIDsAndItems: feedIDsAndItems, defaultRead: true)
		await applyEntryStatuses(account: account, entries: entries)
	}

	func applyEntryStatuses(account: Account, entries: [ReaderBackendEntry]) async {
		guard !entries.isEmpty else {
			return
		}

		let pendingReadArticleIDs = try? await syncDatabase.selectPendingReadStatusArticleIDs()
		let pendingStarredArticleIDs = try? await syncDatabase.selectPendingStarredStatusArticleIDs()

		var unreadIDs = Set<String>()
		var readIDs = Set<String>()
		var starredIDs = Set<String>()
		var unstarredIDs = Set<String>()

		for entry in entries {
			if entry.isRead {
				readIDs.insert(entry.id)
			} else {
				unreadIDs.insert(entry.id)
			}
			if entry.isStarred {
				starredIDs.insert(entry.id)
			} else {
				unstarredIDs.insert(entry.id)
			}
		}

		if let pendingReadArticleIDs {
			await account.updateStatusesAsync(articleIDs: unreadIDs.subtracting(pendingReadArticleIDs), statusKey: .read, flag: false)
			await account.updateStatusesAsync(articleIDs: readIDs.subtracting(pendingReadArticleIDs), statusKey: .read, flag: true)
		}
		if let pendingStarredArticleIDs {
			await account.updateStatusesAsync(articleIDs: starredIDs.subtracting(pendingStarredArticleIDs), statusKey: .starred, flag: true)
			await account.updateStatusesAsync(articleIDs: unstarredIDs.subtracting(pendingStarredArticleIDs), statusKey: .starred, flag: false)
		}
	}

	static let iso8601Formatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return formatter
	}()

	static let iso8601FallbackFormatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime]
		return formatter
	}()

	func parseDate(_ string: String?) -> Date? {
		guard let string else {
			return nil
		}
		return Self.iso8601Formatter.date(from: string) ?? Self.iso8601FallbackFormatter.date(from: string)
	}

	func mapEntriesToParsedItems(entries: [ReaderBackendEntry]) -> Set<ParsedItem> {
		let parsedItems: [ParsedItem] = entries.compactMap { entry in
			let feedURL = entry.feedID ?? "reader-backend-\(entry.sourceType ?? "unknown")"
			let authors = entry.author.map { Set([ParsedAuthor(name: $0, url: nil, avatarURL: nil, emailAddress: nil)]) }
			return ParsedItem(syncServiceID: entry.id, uniqueID: entry.id, feedURL: feedURL, url: entry.url, externalURL: nil, title: entry.title, language: nil, contentHTML: entry.contentHTML, contentText: nil, markdown: nil, summary: entry.summary, imageURL: entry.imageURL, thumbnailURL: nil, bannerImageURL: nil, datePublished: parseDate(entry.datePublished), dateModified: parseDate(entry.dateModified), authors: authors, tags: nil, attachments: nil)
		}

		return Set(parsedItems)
	}

	/// Returns the count of statuses successfully sent.
	func sendArticleStatusReturningCount(for account: Account) async throws -> Int {
		guard !isSendingArticleStatus else {
			Self.logger.info("ReaderBackend: Skipping article status send because one is in progress")
			return 0
		}
		isSendingArticleStatus = true
		Self.logger.info("ReaderBackend: Sending article statuses")
		defer {
			isSendingArticleStatus = false
			Self.logger.info("ReaderBackend: Finished sending article statuses")
		}

		do {
			return try await account.logActivity(kind: .sendArticleStatuses) { () -> Int in
				guard let syncStatuses = try? await syncDatabase.selectForProcessing() else {
					Self.logger.error("ReaderBackend: Sync database selectForProcessing failed")
					return 0
				}

				var sentCount = 0
				var savedError: Error?

				for (key, flag) in [(SyncStatus.Key.read, true), (.read, false), (.starred, true), (.starred, false)] {
					let articleIDs = syncStatuses.filter { $0.key == key && $0.flag == flag }.map(\.articleID)
					guard !articleIDs.isEmpty else {
						continue
					}

					for chunk in articleIDs.chunked(into: ReaderBackendAPICaller.statusChunkSize) {
						let chunkSet = Set(chunk)
						do {
							if key == .read {
								try await caller.batchUpdateEntries(ids: chunk, isRead: flag, isStarred: nil)
							} else {
								try await caller.batchUpdateEntries(ids: chunk, isRead: nil, isStarred: flag)
							}
							await syncDatabase.deleteSelectedForProcessing(chunkSet, key: key)
							sentCount += chunk.count
						} catch {
							savedError = error
							Self.logger.error("ReaderBackend: Status sync call failed: \(error.localizedDescription)")
							await syncDatabase.resetSelectedForProcessing(chunkSet, key: key)
						}
					}
				}

				if let savedError {
					throw savedError
				}
				return sentCount
			}
		} catch {
			account.postSyncError(error, operation: "Sending article status")
			throw error
		}
	}
}
