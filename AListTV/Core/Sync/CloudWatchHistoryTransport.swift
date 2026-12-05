import CloudKit
import Foundation
import os
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Sends watch history through the user's private CloudKit database, one
/// record per file in a zone of its own, with `CKSyncEngine` doing the
/// scheduling, retries and push-driven fetches.
@MainActor
final class CloudWatchHistoryTransport: WatchHistoryTransport {
    static let zoneID = CKRecordZone.ID(zoneName: "WatchHistory", ownerName: CKCurrentUserDefaultName)
    static let recordType = "FileHistory"
    private enum Field {
        static let key = "key"
        static let entry = "entry"
        static let schema = "schema"
    }

    /// Set per developer in Config/Signing.xcconfig (`MARQUEE_ICLOUD`) and
    /// exposed through Info.plist; empty in builds without iCloud.
    static var containerIdentifier: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "MarqueeCloudContainer") as? String,
              !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }

    private static let log = Logger(subsystem: "com.alist.tv", category: "icloud-sync")
    private let sync: WatchHistorySync
    private let stateURL: URL?
    private let delegate = Delegate()
    private var engine: CKSyncEngine?
    private var observers: [NSObjectProtocol] = []

    init(containerIdentifier: String, sync: WatchHistorySync, stateURL: URL?) {
        self.sync = sync
        self.stateURL = stateURL
        delegate.owner = self
        // Without the mirror, the engine's change token would skip records
        // already fetched once, so start the engine over too.
        let saved = sync.restoredState ? stateURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) } : nil
        let container = CKContainer(identifier: containerIdentifier)
        let engine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: saved,
            delegate: delegate
        ))
        self.engine = engine
        if saved == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        sync.transport = self
        observeAppActivity()
    }

    static func defaultStateURL() -> URL? {
        WatchHistorySync.defaultFileURL()?.deletingLastPathComponent().appendingPathComponent("engine-state.json")
    }

    // MARK: WatchHistoryTransport

    func enqueueSaves(_ keys: [WatchHistoryKey]) {
        guard let engine, !keys.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: keys.map {
            .saveRecord(CKRecord.ID(recordName: $0.recordName, zoneID: Self.zoneID))
        })
    }

    func fetchChanges() {
        guard let engine else { return }
        Task {
            do { try await engine.fetchChanges() } catch { Self.log.error("Fetch failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func sendChanges() {
        guard let engine, !engine.state.pendingRecordZoneChanges.isEmpty || !engine.state.pendingDatabaseChanges.isEmpty else { return }
        Task {
            do { try await engine.sendChanges() } catch { Self.log.error("Send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func observeAppActivity() {
        let center = NotificationCenter.default
#if canImport(UIKit)
        let active = UIApplication.didBecomeActiveNotification
        let inactive = UIApplication.didEnterBackgroundNotification
#else
        let active = NSApplication.didBecomeActiveNotification
        let inactive = NSApplication.willTerminateNotification
#endif
        observers.append(center.addObserver(forName: active, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetchChanges() }
        })
        observers.append(center.addObserver(forName: inactive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync.flush() }
        })
#if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
#else
        NSApplication.shared.registerForRemoteNotifications()
#endif
    }

    // MARK: Engine events

    fileprivate func handle(_ event: CKSyncEngine.Event) {
        switch event {
        case let .stateUpdate(update):
            saveState(update.stateSerialization)

        case let .accountChange(change):
            switch change.changeType {
            case .signIn:
                enqueueSaves(sync.allKeys)
                sync.flush()
            case .signOut, .switchAccounts:
                sync.resetCloudState()
            @unknown default:
                break
            }

        case let .fetchedDatabaseChanges(changes):
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                // The history was deleted from iCloud (e.g. in Settings): start over from this device.
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                sync.resetCloudState()
                enqueueSaves(sync.allKeys)
            }

        case let .fetchedRecordZoneChanges(changes):
            let records = changes.modifications.compactMap { modification -> (entry: WatchHistoryEntry, systemFields: Data?)? in
                let record = modification.record
                guard record.recordType == Self.recordType, let entry = Self.entry(from: record) else { return nil }
                return (entry, Self.systemFields(of: record))
            }
            sync.receive(records)

        case let .sentRecordZoneChanges(sent):
            for record in sent.savedRecords {
                sync.didSave(recordName: record.recordID.recordName, systemFields: Self.systemFields(of: record))
            }
            var retry: [CKRecord.ID] = []
            var needsZone = false
            for failure in sent.failedRecordSaves {
                let recordID = failure.record.recordID
                switch failure.error.code {
                case .serverRecordChanged:
                    if let server = failure.error.serverRecord, let entry = Self.entry(from: server) {
                        // Merges the server's copy; receive queues the record
                        // again when this device holds anything newer.
                        sync.receive([(entry, Self.systemFields(of: server))])
                    } else {
                        retry.append(recordID)
                    }
                case .zoneNotFound:
                    needsZone = true
                    sync.didSave(recordName: recordID.recordName, systemFields: nil)
                    retry.append(recordID)
                case .unknownItem:
                    sync.didSave(recordName: recordID.recordName, systemFields: nil)
                    retry.append(recordID)
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated, .operationCancelled, .requestRateLimited:
                    // The engine retries these on its own.
                    break
                default:
                    Self.log.error("Save of \(recordID.recordName, privacy: .public) failed: \(failure.error.localizedDescription, privacy: .public)")
                }
            }
            if needsZone {
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
            if !retry.isEmpty {
                engine?.state.add(pendingRecordZoneChanges: retry.map { .saveRecord($0) })
            }

        case let .sentDatabaseChanges(sent):
            for failure in sent.failedZoneSaves {
                Self.log.error("Zone save failed: \(failure.error.localizedDescription, privacy: .public)")
            }

        default:
            break
        }
    }

    fileprivate func records(for pending: [CKSyncEngine.PendingRecordZoneChange]) -> [CKRecord.ID: CKRecord] {
        var records: [CKRecord.ID: CKRecord] = [:]
        var stale: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in pending {
            guard case let .saveRecord(recordID) = change else { continue }
            guard let entry = sync.entry(forRecordName: recordID.recordName),
                  let payload = try? JSONEncoder().encode(entry) else {
                stale.append(change)
                continue
            }
            let record = sync.systemFields(forRecordName: recordID.recordName).flatMap(Self.record(fromSystemFields:))
                ?? CKRecord(recordType: Self.recordType, recordID: recordID)
            record[Field.key] = entry.key.rawValue as NSString
            record[Field.entry] = payload as NSData
            record[Field.schema] = 1 as NSNumber
            records[recordID] = record
        }
        if !stale.isEmpty { engine?.state.remove(pendingRecordZoneChanges: stale) }
        return records
    }

    // MARK: Coding

    private func saveState(_ serialization: CKSyncEngine.State.Serialization) {
        guard let stateURL, let data = try? JSONEncoder().encode(serialization) else { return }
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
    }

    private static func entry(from record: CKRecord) -> WatchHistoryEntry? {
        guard let data = record[Field.entry] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchHistoryEntry.self, from: data)
    }

    private static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    /// The engine calls its delegate off the main actor; this hops back.
    private final class Delegate: CKSyncEngineDelegate, @unchecked Sendable {
        weak var owner: CloudWatchHistoryTransport?

        func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
            await owner?.handle(event)
        }

        func nextRecordZoneChangeBatch(
            _ context: CKSyncEngine.SendChangesContext,
            syncEngine: CKSyncEngine
        ) async -> CKSyncEngine.RecordZoneChangeBatch? {
            let scope = context.options.scope
            let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
            guard !pending.isEmpty, let owner else { return nil }
            let records = await owner.records(for: pending)
            return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { records[$0] }
        }
    }
}
