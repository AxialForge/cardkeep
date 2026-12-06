import CloudKit
import Flutter
import Foundation
import Security

/// Cloud sync on iPhone (lib/core/sync/cloud): the files of the shared sync folder kept in
/// either CardKeep's iCloud Drive folder ("icloud.*") or CloudKit ("cloudkit.*"), and the
/// sync passphrase in iCloud Keychain ("passphrase.*"). Nothing here runs unless the owner
/// turned the option on in Settings > Sync; the Dart side decides when.
final class CloudSync: NSObject, FlutterPlugin {
  static let containerId = "iCloud.com.axialforge.cardkeep"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cardkeep/cloud", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CloudSync(), channel: channel)
  }

  private let drive = ICloudDriveFolder()
  private lazy var kit = CloudKitFolder()

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let path = args["path"] as? String ?? ""
    Task.detached {
      do {
        let value: Any? = try await self.run(call.method, path: path, args: args)
        DispatchQueue.main.async { result(value) }
      } catch {
        let code = (error as? CloudSyncError)?.code ?? "failed"
        DispatchQueue.main.async {
          result(FlutterError(code: code, message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private func run(_ method: String, path: String, args: [String: Any]) async throws -> Any? {
    switch method {
    // iCloud Drive: CardKeep's folder, visible in Files and on a PC with iCloud for Windows.
    case "icloud.status": return drive.status()
    case "icloud.list": return try drive.list(path)
    case "icloud.read": return try await drive.read(path).map { FlutterStandardTypedData(bytes: $0) }
    case "icloud.write":
      try drive.write(path, (args["bytes"] as? FlutterStandardTypedData)?.data ?? Data())
      return nil
    case "icloud.delete":
      try drive.delete(path)
      return nil
    case "icloud.saveFile":
      // A backup or export copied into iCloud Drive > CardKeep > <folder>.
      return try drive.saveFile(
        name: args["name"] as? String ?? "CardKeep backup.zip",
        folder: args["folder"] as? String ?? "Backups",
        data: (args["bytes"] as? FlutterStandardTypedData)?.data ?? Data())

    // CloudKit: Apple's database, private to the owner's Apple Account.
    case "cloudkit.status": return await kit.status()
    case "cloudkit.list": return try await kit.list(path)
    case "cloudkit.read": return try await kit.read(path).map { FlutterStandardTypedData(bytes: $0) }
    case "cloudkit.write":
      try await kit.write(path, (args["bytes"] as? FlutterStandardTypedData)?.data ?? Data())
      return nil
    case "cloudkit.delete":
      try await kit.delete(path)
      return nil
    case "cloudkit.reset":
      try await kit.reset()
      return nil

    // The sync passphrase, in iCloud Keychain (syncs to the owner's other Apple devices).
    case "passphrase.save": return Passphrase.save(args["value"] as? String ?? "")
    case "passphrase.load": return Passphrase.load()
    case "passphrase.delete":
      Passphrase.delete()
      return nil
    default: throw CloudSyncError("unknown", "Unknown method \(method)")
    }
  }
}

struct CloudSyncError: LocalizedError {
  let code: String
  let message: String
  init(_ code: String, _ message: String) {
    self.code = code
    self.message = message
  }
  var errorDescription: String? { message }
}

// MARK: - iCloud Drive

/// The sync folder inside CardKeep's iCloud container: Documents/Sync. Documents is what
/// iCloud Drive shows as the "CardKeep" folder (NSUbiquitousContainers in Info.plist), so
/// iCloud for Windows sees the same files. Reads and writes are coordinated, as Apple asks,
/// so the iCloud daemon never uploads half a file.
final class ICloudDriveFolder {
  private var cachedRoot: URL?

  private func container() -> URL? {
    // Can block while iCloud sets up: never called on the main thread (see handle).
    FileManager.default.url(forUbiquityContainerIdentifier: CloudSync.containerId)
  }

  private func root() throws -> URL {
    if let r = cachedRoot { return r }
    guard let c = container() else {
      throw CloudSyncError("no_icloud", "iCloud Drive is off for CardKeep, or this iPhone is not signed in to iCloud.")
    }
    let r = c.appendingPathComponent("Documents/Sync", isDirectory: true)
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    cachedRoot = r
    return r
  }

  func status() -> [String: Any] {
    let signedIn = FileManager.default.ubiquityIdentityToken != nil
    return ["signedIn": signedIn, "available": signedIn && container() != nil]
  }

  private func url(_ path: String) throws -> URL {
    var u = try root()
    for part in path.split(separator: "/") where part != ".." && part != "." {
      u.appendPathComponent(String(part))
    }
    return u
  }

  /// Files in a folder, including ones iCloud has not brought down yet (".name.icloud"),
  /// which it is asked to download now so a read soon after finds them.
  func list(_ dir: String) throws -> [String] {
    let d = try url(dir)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
    var out = Set<String>()
    for n in names {
      if n.hasPrefix(".") && n.hasSuffix(".icloud") {
        let real = String(n.dropFirst().dropLast(".icloud".count))
        out.insert(real)
        try? FileManager.default.startDownloadingUbiquitousItem(at: d.appendingPathComponent(real))
        continue
      }
      if n.hasPrefix(".") || n.hasSuffix(".tmp") { continue }
      var isDir: ObjCBool = false
      if FileManager.default.fileExists(atPath: d.appendingPathComponent(n).path, isDirectory: &isDir), isDir.boolValue {
        continue
      }
      out.insert(n)
    }
    return out.sorted()
  }

  func read(_ path: String) async throws -> Data? {
    let u = try url(path)
    let placeholder = u.deletingLastPathComponent().appendingPathComponent(".\(u.lastPathComponent).icloud")
    if !FileManager.default.fileExists(atPath: u.path) {
      guard FileManager.default.fileExists(atPath: placeholder.path) else { return nil }
      try? FileManager.default.startDownloadingUbiquitousItem(at: u)
      // Wait a little for it; if it is slow, the next round finds it.
      for _ in 0..<40 {
        try await Task.sleep(nanoseconds: 250_000_000)
        if FileManager.default.fileExists(atPath: u.path) { break }
      }
      if !FileManager.default.fileExists(atPath: u.path) { return nil }
    }
    var out: Data?
    var coordError: NSError?
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: u, options: [], error: &coordError) { real in
      out = try? Data(contentsOf: real)
    }
    if let e = coordError { throw e }
    return out
  }

  func write(_ path: String, _ data: Data) throws {
    let u = try url(path)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    var coordError: NSError?
    var writeError: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: u, options: .forReplacing, error: &coordError) {
      real in
      do { try data.write(to: real, options: .atomic) } catch { writeError = error }
    }
    if let e = coordError { throw e }
    if let e = writeError { throw e }
  }

  func delete(_ path: String) throws {
    let u = try url(path)
    var coordError: NSError?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: u, options: .forDeleting, error: &coordError) {
      real in
      try? FileManager.default.removeItem(at: real)
    }
    if let e = coordError, e.code != NSFileNoSuchFileError { throw e }
  }

  /// Copies a file into iCloud Drive > CardKeep > [folder] and returns where it went.
  func saveFile(name: String, folder: String, data: Data) throws -> String {
    guard let c = container() else {
      throw CloudSyncError("no_icloud", "iCloud Drive is off for CardKeep, or this iPhone is not signed in to iCloud.")
    }
    let dir = c.appendingPathComponent("Documents", isDirectory: true).appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
    var coordError: NSError?
    var writeError: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) {
      real in
      do { try data.write(to: real, options: .atomic) } catch { writeError = error }
    }
    if let e = coordError { throw e }
    if let e = writeError { throw e }
    return "iCloud Drive/CardKeep/\(folder)/\(target.lastPathComponent)"
  }
}

// MARK: - CloudKit

/// The sync folder as CloudKit records: one "SyncFile" record per file (its path and an
/// asset with the bytes) in a custom zone of the owner's private database. Listing reads
/// the zone's changes since the last time (no query index needed in the schema) and keeps
/// the paths on the phone.
final class CloudKitFolder {
  private let container = CKContainer(identifier: CloudSync.containerId)
  private var db: CKDatabase { container.privateCloudDatabase }
  private let zoneID = CKRecordZone.ID(zoneName: "CardKeepSync", ownerName: CKCurrentUserDefaultName)
  private var paths = Set<String>()
  private var token: CKServerChangeToken?
  private var loaded = false
  private var zoneReady = false
  private let lock = NSLock()

  private var stateURL: URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("cloudkit-sync-state.plist")
  }

  func status() async -> [String: Any] {
    do {
      let s = try await container.accountStatus()
      return ["available": s == .available, "status": "\(s.rawValue)"]
    } catch {
      return ["available": false, "error": error.localizedDescription]
    }
  }

  private func recordID(_ path: String) -> CKRecord.ID {
    // Record names are ASCII: the path, base64url without padding.
    let name = Data(path.utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    return CKRecord.ID(recordName: "f-" + name, zoneID: zoneID)
  }

  private func ensureZone() async throws {
    if zoneReady { return }
    _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
    zoneReady = true
  }

  private func loadState() {
    if loaded { return }
    loaded = true
    guard let data = try? Data(contentsOf: stateURL),
      let dict = try? NSKeyedUnarchiver.unarchivedObject(
        ofClasses: [NSDictionary.self, NSArray.self, NSString.self, CKServerChangeToken.self], from: data)
        as? [String: Any]
    else { return }
    paths = Set(dict["paths"] as? [String] ?? [])
    token = dict["token"] as? CKServerChangeToken
  }

  private func saveState() {
    var dict: [String: Any] = ["paths": Array(paths)]
    if let t = token { dict["token"] = t }
    if let data = try? NSKeyedArchiver.archivedData(withRootObject: dict, requiringSecureCoding: true) {
      try? data.write(to: stateURL, options: .atomic)
    }
  }

  /// Brings the list of paths up to date with the zone.
  private func refresh() async throws {
    loadState()
    try await ensureZone()
    var more = true
    while more {
      do {
        let (changed, deleted, newToken, moreComing) = try await fetchChanges(since: token)
        for p in changed { paths.insert(p) }
        for p in deleted { paths.remove(p) }
        token = newToken
        more = moreComing
      } catch let e as CKError where e.code == .changeTokenExpired {
        token = nil
        paths.removeAll()
      } catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {
        zoneReady = false
        token = nil
        paths.removeAll()
        try await ensureZone()
      }
    }
    saveState()
  }

  private func fetchChanges(since: CKServerChangeToken?) async throws -> ([String], [String], CKServerChangeToken?, Bool) {
    try await withCheckedThrowingContinuation { cont in
      var changed = [String]()
      var deleted = [String]()
      var latest: CKServerChangeToken? = since
      var more = false
      var failure: Error?
      let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
      config.previousServerChangeToken = since
      config.desiredKeys = ["path"]
      let op = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zoneID], configurationsByRecordZoneID: [zoneID: config])
      op.recordWasChangedBlock = { _, r in
        if case .success(let rec) = r, let p = rec["path"] as? String { changed.append(p) }
      }
      op.recordWithIDWasDeletedBlock = { id, _ in
        if let p = Self.pathOf(id.recordName) { deleted.append(p) }
      }
      op.recordZoneChangeTokensUpdatedBlock = { _, t, _ in latest = t }
      op.recordZoneFetchResultBlock = { _, r in
        switch r {
        case .success(let s):
          latest = s.serverChangeToken
          more = s.moreComing
        case .failure(let e): failure = e
        }
      }
      op.fetchRecordZoneChangesResultBlock = { r in
        if case .failure(let e) = r, failure == nil { failure = e }
        if let f = failure { cont.resume(throwing: f) } else { cont.resume(returning: (changed, deleted, latest, more)) }
      }
      op.qualityOfService = .userInitiated
      db.add(op)
    }
  }

  private static func pathOf(_ recordName: String) -> String? {
    guard recordName.hasPrefix("f-") else { return nil }
    var b = String(recordName.dropFirst(2)).replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    while b.count % 4 != 0 { b += "=" }
    guard let d = Data(base64Encoded: b) else { return nil }
    return String(data: d, encoding: .utf8)
  }

  func list(_ dir: String) async throws -> [String] {
    try await refresh()
    let prefix = dir.isEmpty ? "" : dir + "/"
    return paths.compactMap { p -> String? in
      guard p.hasPrefix(prefix) else { return nil }
      let rest = String(p.dropFirst(prefix.count))
      return rest.contains("/") ? nil : rest
    }.sorted()
  }

  func read(_ path: String) async throws -> Data? {
    try await ensureZone()
    do {
      let rec = try await db.record(for: recordID(path))
      guard let asset = rec["data"] as? CKAsset, let url = asset.fileURL else { return nil }
      return try Data(contentsOf: url)
    } catch let e as CKError where e.code == .unknownItem {
      paths.remove(path)
      return nil
    }
  }

  func write(_ path: String, _ data: Data) async throws {
    try await ensureZone()
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: tmp)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let rec = CKRecord(recordType: "SyncFile", recordID: recordID(path))
    rec["path"] = path as CKRecordValue
    rec["data"] = CKAsset(fileURL: tmp)
    let (saved, _) = try await db.modifyRecords(saving: [rec], deleting: [], savePolicy: .allKeys)
    if case .failure(let e)? = saved[rec.recordID] { throw e }
    paths.insert(path)
  }

  func delete(_ path: String) async throws {
    try await ensureZone()
    let id = recordID(path)
    let (_, deleted) = try await db.modifyRecords(saving: [], deleting: [id])
    if case .failure(let e)? = deleted[id], (e as? CKError)?.code != .unknownItem { throw e }
    paths.remove(path)
  }

  /// Deletes the whole zone (Settings > Sync > Remove CardKeep's data from iCloud).
  func reset() async throws {
    _ = try? await db.modifyRecordZones(saving: [], deleting: [zoneID])
    zoneReady = false
    token = nil
    paths.removeAll()
    saveState()
  }
}

// MARK: - Passphrase

/// The sync passphrase as an iCloud Keychain item: it syncs to the owner's other Apple
/// devices (the Mac app reads it there), end-to-end encrypted by Apple.
enum Passphrase {
  private static let base: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "com.axialforge.cardkeep.sync",
    kSecAttrAccount as String: "Sync passphrase",
    kSecAttrSynchronizable as String: kCFBooleanTrue!,
  ]

  static func save(_ value: String) -> Bool {
    delete()
    var q = base
    q[kSecValueData as String] = Data(value.utf8)
    q[kSecAttrLabel as String] = "CardKeep sync passphrase"
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
  }

  static func load() -> String? {
    var q = base
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }

  static func delete() {
    SecItemDelete(base as CFDictionary)
  }
}
