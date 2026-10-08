import Foundation

/// The iCloud key-value store, abstracted so tests can use an in-memory store.
@MainActor
protocol CloudKeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudKeyValueStore {}

/// Mirrors a fixed set of user defaults keys through the iCloud key-value store, so settings follow the
/// listener to their other devices and come back on a new phone. The last write wins, as the store resolves it.
/// Without an iCloud account (or the entitlement, in unsigned builds) the store stays empty and nothing changes.
@MainActor
final class CloudSettingsSync {
    private let keys: Set<String>
    private let defaults: UserDefaults
    private let cloud: CloudKeyValueStore
    private var observers: [NSObjectProtocol] = []
    private var isRunning = false

    init(keys: Set<String>, defaults: UserDefaults = .standard, cloud: CloudKeyValueStore) {
        self.keys = keys
        self.defaults = defaults
        self.cloud = cloud
    }

    convenience init(keys: Set<String>) {
        self.init(keys: keys, cloud: NSUbiquitousKeyValueStore.default)
    }

    /// Takes what iCloud already has (another device's settings win over this one's defaults), pushes the rest,
    /// then follows changes both ways.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        cloud.synchronize()
        pull(keys)
        push()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
        ) { [weak self] notification in
            let changed = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            Task { @MainActor [weak self] in
                guard let self else { return }
                receiveExternalChange(changed.map(Set.init) ?? keys)
            }
        })
        observers.append(center.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.push() }
        })
    }

    /// Stops following changes. Values already in iCloud stay there.
    func stop() {
        isRunning = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func receiveExternalChange(_ changedKeys: Set<String>) {
        guard isRunning else { return }
        pull(changedKeys.intersection(keys))
    }

    /// Sends local values iCloud doesn't have yet. An unset local value never clears iCloud's.
    /// Nothing is sent unless the sync is running, which it is only while iCloud Backup is on.
    func push() {
        guard isRunning else { return }
        var changed = false
        for key in keys {
            guard let local = defaults.object(forKey: key), !Self.equal(local, cloud.object(forKey: key)) else { continue }
            cloud.set(local, forKey: key)
            changed = true
        }
        if changed { cloud.synchronize() }
    }

    private func pull(_ changedKeys: Set<String>) {
        for key in changedKeys {
            guard let remote = cloud.object(forKey: key), !Self.equal(remote, defaults.object(forKey: key)) else { continue }
            defaults.set(remote, forKey: key)
        }
    }

    private static func equal(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs as? NSObject, rhs as? NSObject) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.isEqual(rhs)
        default: false
        }
    }
}
