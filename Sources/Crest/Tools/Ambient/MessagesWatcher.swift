import Foundation
import AppKit
import SQLite3
import Contacts
import SwiftUI

/// Reads new incoming iMessages/SMS from ~/Library/Messages/chat.db (read-only; needs Full
/// Disk Access) and shows them under the notch. Off by default.
final class MessagesWatcher: ObservableObject {
    static let shared = MessagesWatcher()

    @Published private(set) var hasFullDiskAccess = false
    @Published private(set) var lastError: String?

    private let queue = DispatchQueue(label: "crest.messages", qos: .utility)
    private var timer: Timer?
    private var db: OpaquePointer?          // only touched on `queue`
    private var lastRowID: Int64 = 0         // only touched on `queue`
    private var contactCache: [String: String] = [:]

    static let dbPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Messages/chat.db")

    func start() { update() }

    func update() {
        refreshAccess()
        timer?.invalidate()
        timer = nil
        guard AmbientSettings.shared.messages else {
            queue.async { self.close() }
            return
        }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    /// Full Disk Access is the only way to read chat.db; opening it is the test.
    func refreshAccess() {
        let fd = open(Self.dbPath, O_RDONLY)
        let ok = fd >= 0
        if ok { Darwin.close(fd) }
        if ok != hasFullDiskAccess { hasFullDiskAccess = ok }
    }

    static func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }

    // MARK: Polling

    private func poll() {
        if !hasFullDiskAccess {
            refreshAccess()
            guard hasFullDiskAccess else { return }
        }
        queue.async { self.fetchNew() }
    }

    private func openIfNeeded() -> Bool {
        if db != nil { return true }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(Self.dbPath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            setError("Couldn't open Messages database")
            return false
        }
        sqlite3_busy_timeout(handle, 500)
        db = handle
        // Start after the newest existing message: never replay history.
        lastRowID = scalar("SELECT IFNULL(MAX(ROWID), 0) FROM message") ?? 0
        return true
    }

    private func close() {
        if let db { sqlite3_close(db) }
        db = nil
        lastRowID = 0
    }

    private func scalar(_ sql: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    private struct Incoming { var rowID: Int64; var text: String; var handle: String; var service: String; var chatName: String? }

    private func fetchNew() {
        guard openIfNeeded() else { return }
        let sql = """
            SELECT m.ROWID, m.text, m.attributedBody, IFNULL(h.id, ''), IFNULL(m.service, ''), c.display_name
            FROM message m
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            LEFT JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
            LEFT JOIN chat c ON c.ROWID = cmj.chat_id
            WHERE m.ROWID > ?1 AND m.is_from_me = 0
              AND IFNULL(m.associated_message_type, 0) = 0
              AND IFNULL(m.item_type, 0) = 0
            ORDER BY m.ROWID ASC LIMIT 20
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            setError(String(cString: sqlite3_errmsg(db)))
            close()
            return
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, lastRowID)
        var items: [Incoming] = []
        var maxID = lastRowID
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(stmt, 0)
            maxID = max(maxID, rowID)
            var text = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let blob = sqlite3_column_blob(stmt, 2) {
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 2)))
                text = Self.plainText(fromTypedStream: data) ?? ""
            }
            // U+FFFC is the attachment placeholder.
            text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { text = "Attachment" }
            let handle = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            let service = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
            let chat = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
            if items.contains(where: { $0.rowID == rowID }) { continue } // a message in several chats
            items.append(Incoming(rowID: rowID, text: text, handle: handle, service: service,
                                  chatName: (chat?.isEmpty ?? true) ? nil : chat))
        }
        lastRowID = maxID
        guard !items.isEmpty else { return }
        DispatchQueue.main.async {
            self.lastError = nil
            // Bursts: show at most three, newest last.
            for item in items.suffix(3) { self.announce(item) }
        }
    }

    private func setError(_ s: String) {
        DispatchQueue.main.async { self.lastError = s }
    }

    private func announce(_ m: Incoming) {
        let sender = contactName(for: m.handle) ?? Self.prettyHandle(m.handle)
        let title = m.chatName.map { "\(sender) · \($0)" } ?? sender
        let handle = m.handle
        let isSMS = m.service.uppercased() == "SMS" || m.service.uppercased() == "RCS"
        LiveActivityCenter.shared.show(banner: .init(
            icon: .app("com.apple.MobileSMS"), title: title.isEmpty ? "Message" : title,
            subtitle: m.text, tint: Palette.green,
            actionTitle: "Reply",
            action: {
                let encoded = handle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? handle
                let url = URL(string: handle.isEmpty ? "imessage://" : (isSMS ? "sms:\(encoded)" : "imessage:\(encoded)"))
                if let url, NSWorkspace.shared.open(url) { return }
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") {
                    NSWorkspace.shared.openApplication(at: app, configuration: .init())
                }
            },
            duration: 8))
    }

    // MARK: Contacts (only when already authorized)

    private func contactName(for handle: String) -> String? {
        guard !handle.isEmpty, CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return nil }
        if let hit = contactCache[handle] { return hit.isEmpty ? nil : hit }
        let store = CNContactStore()
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
        let predicate: NSPredicate = handle.contains("@")
            ? CNContact.predicateForContacts(matchingEmailAddress: handle)
            : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: handle))
        let match = (try? store.unifiedContacts(matching: predicate, keysToFetch: keys))?.first
        let name = match.flatMap { CNContactFormatter.string(from: $0, style: .fullName) } ?? ""
        contactCache[handle] = name
        return name.isEmpty ? nil : name
    }

    static func prettyHandle(_ h: String) -> String {
        h.hasPrefix("e:") || h.hasPrefix("p:") ? String(h.dropFirst(2)) : h
    }

    // MARK: attributedBody (NSArchiver typedstream)

    /// Pulls the NSString payload out of a typedstream blob: after the "NSString" class
    /// name comes a '+' marker, then a length (1 byte, or 0x81 + UInt16 LE, 0x82 + UInt32 LE).
    static func plainText(fromTypedStream data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let start = find(marker, in: bytes) else { return nil }
        var i = start + marker.count
        let limit = min(bytes.count, i + 24)
        while i < limit, bytes[i] != 0x2B { i += 1 }
        guard i < limit else { return nil }
        i += 1
        guard i < bytes.count else { return nil }
        var length = 0
        switch bytes[i] {
        case 0x81:
            guard i + 2 < bytes.count else { return nil }
            length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8
            i += 3
        case 0x82:
            guard i + 4 < bytes.count else { return nil }
            length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) << 16 | Int(bytes[i + 4]) << 24
            i += 5
        default:
            length = Int(bytes[i])
            i += 1
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(bytes: bytes[i..<(i + length)], encoding: .utf8)
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        outer: for i in 0...(hay.count - needle.count) {
            for j in 0..<needle.count where hay[i + j] != needle[j] { continue outer }
            return i
        }
        return nil
    }
}
