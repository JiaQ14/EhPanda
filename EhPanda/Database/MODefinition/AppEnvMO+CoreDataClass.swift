//
//  AppEnvMO+CoreDataClass.swift
//  EhPanda
//

import CoreData

public class AppEnvMO: NSManagedObject {}

// Only the initial scene needs a head start. Never send the managed object,
// settings or account data to the decoding task.
@MainActor final class LaunchTagPreparation {
    private var pending: Task<Snapshot, Never>?

    struct Snapshot: Sendable {
        let data: Data
        let translator: TagTranslator
    }

    func start(_ data: Data?) {
        pending?.cancel()
        pending = nil
        guard let data, data.count >= 64 * 1024 else { return }
        pending = Task.detached(priority: .userInitiated) {
            Snapshot(data: data, translator: data.toObject() ?? TagTranslator())
        }
    }

    func take() async -> Snapshot? {
        guard let task = pending else { return nil }
        pending = nil
        return await task.value
    }
}

extension AppEnvMO: ManagedObjectProtocol {
    func applyQuickSearchChange(_ change: QuickSearchChange) -> Bool {
        let current: [QuickSearchWord]
        if let quickSearchWords {
            guard let decoded: [QuickSearchWord] = quickSearchWords.toObject() else { return false }
            current = decoded
        } else {
            current = []
        }
        let updated = change.applying(to: current)
        guard updated != current, let data = updated.toData() else { return false }
        quickSearchWords = data
        return true
    }

    // A search refresh does not need to deserialize settings or the tag dictionary.
    func searchPreferences() -> AppEnv.SearchPreferences {
        .init(
            searchFilter: searchFilter?.toObject() ?? Filter(),
            historyKeywords: historyKeywords?.toObject() ?? [],
            quickSearchWords: quickSearchWords?.toObject() ?? []
        )
    }

    func toEntity() -> AppEnv {
        toEntity(prepared: nil)
    }

    func toEntity(prepared: LaunchTagPreparation.Snapshot?) -> AppEnv {
        // The stored translation may have been replaced by another scene, even
        // with identical timestamps, language and number of entries.
        let data = tagTranslator
        let translator: TagTranslator
        if let prepared, prepared.data == data {
            translator = prepared.translator
        } else {
            translator = data?.toObject() ?? TagTranslator()
        }
        return AppEnv(
            user: user?.toObject() ?? User(),
            setting: setting?.toObject() ?? Setting(),
            searchFilter: searchFilter?.toObject() ?? Filter(),
            globalFilter: globalFilter?.toObject() ?? Filter(),
            watchedFilter: watchedFilter?.toObject() ?? Filter(),
            tagTranslator: translator,
            historyKeywords: historyKeywords?.toObject() ?? [String](),
            quickSearchWords: quickSearchWords?.toObject() ?? [QuickSearchWord]()
        )
    }
}

extension AppEnv: ManagedObjectConvertible {
    @discardableResult func toManagedObject(in context: NSManagedObjectContext) -> AppEnvMO {
        let appEnvMO = AppEnvMO(context: context)

        appEnvMO.user = user.toData()
        appEnvMO.setting = setting.toData()
        appEnvMO.searchFilter = searchFilter.toData()
        appEnvMO.globalFilter = globalFilter.toData()
        appEnvMO.watchedFilter = watchedFilter.toData()
        appEnvMO.tagTranslator = tagTranslator.toData()
        appEnvMO.historyKeywords = historyKeywords.toData()
        appEnvMO.quickSearchWords = quickSearchWords.toData()

        return appEnvMO
    }
}
