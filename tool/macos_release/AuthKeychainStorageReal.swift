// Copyright 2023 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// MODIFIED for Auvy (2026): the class keeps its items in a private file
// instead of the keychain. Auvy's public Mac release only: it replaces Firebase
// Auth's FirebaseAuth/Sources/Swift/Storage/AuthKeychainStorageReal.swift while
// tool/release_macos.sh builds (which first checks the original is the
// reviewed one).
//
// Firebase Auth keeps its signed-in user through this one class. The original
// passes every query to the keychain; without a paid Apple team the release
// cannot use the data-protection keychain (-34018), and the login keychain
// would ask for the Mac password after every update. This version keeps the
// same items, matched the same way, in one private file instead:
// ~/Library/Application Support/<bundle id>/firebase_auth_store.plist, owner
// only (0600, folder 0700). Same protection as the app's other secure storage
// in the release (lib/core/desktop/mac_file_secure_storage.dart).

import Foundation

/// The utility class to update the store (a private file in the Mac release).
final class AuthKeychainStorageReal: AuthKeychainStorage, @unchecked Sendable {
  static let shared: AuthKeychainStorageReal = .init()

  private let lock = NSLock()
  private var items: [[String: Any]]?

  private init() {}

  // The attributes that tell items apart; everything else in a query (match
  // limits, return flags, accessibility) is about how to answer.
  private static let identity = [
    kSecClass as String,
    kSecAttrService as String,
    kSecAttrAccount as String,
    kSecAttrAccessGroup as String,
  ]

  private var fileURL: URL? {
    guard let support = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first else { return nil }
    let folder = support.appendingPathComponent(
      Bundle.main.bundleIdentifier ?? "com.auvy.app", isDirectory: true
    )
    return folder.appendingPathComponent("firebase_auth_store.plist")
  }

  private func load() -> [[String: Any]] {
    if let items { return items }
    var loaded: [[String: Any]] = []
    if let url = fileURL, let data = try? Data(contentsOf: url),
       let list = try? PropertyListSerialization.propertyList(from: data, format: nil)
       as? [[String: Any]] {
      loaded = list
    }
    items = loaded
    return loaded
  }

  private func save(_ list: [[String: Any]]) -> OSStatus {
    guard var url = fileURL,
          let data = try? PropertyListSerialization.data(
            fromPropertyList: list, format: .binary, options: 0
          ) else { return errSecIO }
    let fm = FileManager.default
    let folder = url.deletingLastPathComponent()
    let tmp = folder.appendingPathComponent("firebase_auth_store.\(UUID().uuidString).tmp")
    do {
      try fm.createDirectory(
        at: folder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      // Atomically create an exclusive owner-only file without following symlinks.
      let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { return errSecIO }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      if fm.fileExists(atPath: url.path) {
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
      } else {
        try fm.moveItem(at: tmp, to: url)
      }
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      var rv = URLResourceValues()
      rv.isExcludedFromBackup = true
      try? url.setResourceValues(rv)
    } catch {
      try? fm.removeItem(at: tmp)
      return errSecIO
    }
    items = list
    return errSecSuccess
  }

  private static func value(_ v: Any?) -> String? {
    if let s = v as? String { return s }
    if let s = v as? NSString { return s as String }
    return nil
  }

  /// An item matches when every identifying attribute the query names is equal.
  private static func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
    for key in identity {
      guard let wanted = value(query[key]) else { continue }
      if value(item[key]) != wanted { return false }
    }
    return true
  }

  private static func stored(from query: [String: Any], data: Data) -> [String: Any] {
    var item: [String: Any] = [kSecValueData as String: data]
    for key in identity {
      if let v = value(query[key]) { item[key] = v }
    }
    return item
  }

  func get(query: [String: Any], result: inout AnyObject?) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    var found = load().filter { Self.matches($0, query) }
    if found.isEmpty { return errSecItemNotFound }
    let limit = (query[kSecMatchLimit as String] as? Int) ?? 1
    if limit > 0 { found = Array(found.prefix(limit)) }
    let wantsAttributes = (query[kSecReturnAttributes as String] as? Bool) ?? false
    if wantsAttributes {
      if limit == 1 {
        result = found[0] as NSDictionary
      } else {
        result = found.map { $0 as NSDictionary } as NSArray
      }
    } else {
      result = found[0][kSecValueData as String] as AnyObject?
    }
    return errSecSuccess
  }

  func add(query: [String: Any]) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    guard let data = query[kSecValueData as String] as? Data else { return errSecParam }
    var list = load()
    let item = Self.stored(from: query, data: data)
    // Same identity already stored → duplicate, as the keychain answers.
    if list.contains(where: { existing in
      Self.identity.allSatisfy { Self.value(existing[$0]) == Self.value(item[$0]) }
    }) {
      return errSecDuplicateItem
    }
    list.append(item)
    return save(list)
  }

  func update(query: [String: Any], attributes: [String: Any]) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    var list = load()
    var hit = false
    for i in list.indices where Self.matches(list[i], query) {
      hit = true
      if let data = attributes[kSecValueData as String] as? Data {
        list[i][kSecValueData as String] = data
      }
    }
    return hit ? save(list) : errSecItemNotFound
  }

  @discardableResult func delete(query: [String: Any]) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    let list = load()
    let kept = list.filter { !Self.matches($0, query) }
    if kept.count == list.count { return errSecItemNotFound }
    return save(kept)
  }
}
