//
//  ReaderBackendModels.swift
//  Account
//
//  Created by NetNewsWire on 12/22/26.
//  Copyright © 2026 Ranchero Software, LLC. All rights reserved.
//

import Foundation

// MARK: - Sync

struct ReaderBackendSyncResponse: Decodable, Sendable {
	let feeds: [ReaderBackendFeed]
	let folders: [ReaderBackendFolder]
	let entries: [ReaderBackendEntry]
	let deletedEntryIDs: [String]?
	let cursor: String?
	let hasMore: Bool?

	enum CodingKeys: String, CodingKey {
		case feeds
		case folders
		case entries
		case deletedEntryIDs = "deleted_entry_ids"
		case cursor
		case hasMore = "has_more"
	}
}

// MARK: - Entries

struct ReaderBackendEntry: Decodable, Sendable {
	let id: String
	let feedID: String?
	let sourceType: String?
	let title: String?
	let url: String?
	let author: String?
	let contentHTML: String?
	let summary: String?
	let imageURL: String?
	let datePublished: String?
	let dateModified: String?
	let isRead: Bool
	let isStarred: Bool

	enum CodingKeys: String, CodingKey {
		case id
		case feedID = "feed_id"
		case sourceType = "source_type"
		case title
		case url
		case author
		case contentHTML = "content_html"
		case summary
		case imageURL = "image_url"
		case datePublished = "date_published"
		case dateModified = "date_modified"
		case isRead = "is_read"
		case isStarred = "is_starred"
	}
}

struct ReaderBackendEntriesResponse: Decodable, Sendable {
	let total: Int
	let entries: [ReaderBackendEntry]
}

struct ReaderBackendUpdateEntryPayload: Encodable, Sendable {
	let isRead: Bool?
	let isStarred: Bool?

	enum CodingKeys: String, CodingKey {
		case isRead = "is_read"
		case isStarred = "is_starred"
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encodeIfPresent(isRead, forKey: .isRead)
		try container.encodeIfPresent(isStarred, forKey: .isStarred)
	}
}

struct ReaderBackendBatchUpdatePayload: Encodable, Sendable {
	let entryIDs: [String]
	let isRead: Bool?
	let isStarred: Bool?

	enum CodingKeys: String, CodingKey {
		case entryIDs = "entry_ids"
		case isRead = "is_read"
		case isStarred = "is_starred"
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encode(entryIDs, forKey: .entryIDs)
		try container.encodeIfPresent(isRead, forKey: .isRead)
		try container.encodeIfPresent(isStarred, forKey: .isStarred)
	}
}

// MARK: - Feeds

struct ReaderBackendFeed: Decodable, Sendable {
	let id: String
	let url: String
	let title: String?
	let homePageURL: String?
	let folderID: String?

	enum CodingKeys: String, CodingKey {
		case id
		case url
		case title
		case homePageURL = "home_page_url"
		case folderID = "folder_id"
	}
}

struct ReaderBackendCreateFeedPayload: Encodable, Sendable {
	let url: String
	let folderID: String?

	enum CodingKeys: String, CodingKey {
		case url
		case folderID = "folder_id"
	}
}

struct ReaderBackendCreateFeedResponse: Decodable, Sendable {
	let feed: ReaderBackendFeed
}

struct ReaderBackendFeedsListResponse: Decodable, Sendable {
	let feeds: [ReaderBackendFeed]
}

struct ReaderBackendFeedDiscoveryResponse: Decodable, Sendable {
	let candidates: [ReaderBackendFeedCandidate]
}

struct ReaderBackendFeedCandidate: Decodable, Sendable {
	let url: String
	let title: String?
}

// MARK: - Folders

struct ReaderBackendFolder: Decodable, Sendable {
	let id: String
	let title: String
}

struct ReaderBackendFeedPatchPayload: Encodable, Sendable {
	let title: String?
	let folder: String?

	func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encodeIfPresent(title, forKey: .title)
		try container.encodeIfPresent(folder, forKey: .folder)
	}

	enum CodingKeys: String, CodingKey {
		case title
		case folder
	}
}

// MARK: - OPML

struct ReaderBackendOpmlImportResponse: Decodable, Sendable {
	let imported: Int
	let skipped: Int?

	enum CodingKeys: String, CodingKey {
		case imported
		case skipped
	}
}

// MARK: - Highlights

struct ReaderBackendHighlightCreatePayload: Encodable, Sendable {
	let text: String
	let note: String?
}

struct ReaderBackendHighlightResponse: Decodable, Sendable {
	let id: String
	let entryID: String
	let text: String
	let note: String?
	let createdAt: String?

	enum CodingKeys: String, CodingKey {
		case id
		case entryID = "entry_id"
		case text
		case note
		case createdAt = "created_at"
	}
}

// MARK: - Settings

struct ReaderBackendSettingsResponse: Decodable, Sendable {
	let gmailLabel: String?
	let gmailPollMinutes: Int?
	let readwiseConnected: Bool?
	let cacheMaxDays: Int?
	let cacheMaxItems: Int?
	let cacheImages: Bool?

	enum CodingKeys: String, CodingKey {
		case gmailLabel = "gmail_label"
		case gmailPollMinutes = "gmail_poll_minutes"
		case readwiseConnected = "readwise_connected"
		case cacheMaxDays = "cache_max_days"
		case cacheMaxItems = "cache_max_items"
		case cacheImages = "cache_images"
	}
}

struct ReaderBackendSettingsUpdate: Encodable, Sendable {
	let gmailLabel: String?
	let gmailPollMinutes: Int?
	let readwiseToken: String?
	let cacheMaxDays: Int?
	let cacheMaxItems: Int?
	let cacheImages: Bool?

	enum CodingKeys: String, CodingKey {
		case gmailLabel = "gmail_label"
		case gmailPollMinutes = "gmail_poll_minutes"
		case readwiseToken = "readwise_token"
		case cacheMaxDays = "cache_max_days"
		case cacheMaxItems = "cache_max_items"
		case cacheImages = "cache_images"
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encodeIfPresent(gmailLabel, forKey: .gmailLabel)
		try container.encodeIfPresent(gmailPollMinutes, forKey: .gmailPollMinutes)
		try container.encodeIfPresent(readwiseToken, forKey: .readwiseToken)
		try container.encodeIfPresent(cacheMaxDays, forKey: .cacheMaxDays)
		try container.encodeIfPresent(cacheMaxItems, forKey: .cacheMaxItems)
		try container.encodeIfPresent(cacheImages, forKey: .cacheImages)
	}
}

// MARK: - Auth

struct ReaderBackendAuthRefreshResponse: Decodable, Sendable {
	let accessToken: String
	let expiresIn: Int?

	enum CodingKeys: String, CodingKey {
		case accessToken = "access_token"
		case expiresIn = "expires_in"
	}
}

struct ReaderBackendErrorResponse: Decodable, Sendable {
	let error: String
}

struct ReaderBackendUserResponse: Decodable, Sendable {
	let id: String
	let email: String?
	let displayName: String?

	enum CodingKeys: String, CodingKey {
		case id
		case email
		case displayName = "display_name"
	}
}
