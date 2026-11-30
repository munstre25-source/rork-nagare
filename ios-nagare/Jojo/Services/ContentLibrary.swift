import Foundation

/// Loads bundled seed content (clips, dictionary, seed vocab) from JSON resources.
/// Regenerate the JSON with `python3 Tools/generate_seed.py`.
nonisolated enum ContentLibrary {
    static func loadSeedClips() -> [Clip] {
        decode([Clip].self, resource: "SeedClips") ?? []
    }

    static func loadDictionary() -> [String: DictionaryEntry] {
        let common = decode([String: DictionaryEntry].self, resource: "Dictionary") ?? [:]
        let catalog = decode([String: DictionaryEntry].self, resource: "CatalogGlosses") ?? [:]
        return common.merging(catalog) { established, _ in established }
    }

    static var englishDictionaryURL: URL? {
        resourceURL("EnglishDictionary", fileExtension: "sqlite")
    }

    static var englishNameDictionaryURL: URL? {
        resourceURL("EnglishNameDictionary", fileExtension: "sqlite")
    }

    static func loadSeedVocab() -> [SeedVocabEntry] {
        decode([SeedVocabEntry].self, resource: "SeedVocab") ?? []
    }

    private static func decode<T: Decodable>(_ type: T.Type, resource: String) -> T? {
        guard let url = resourceURL(resource) else {
            print("[Content] missing resource \(resource).json")
            return nil
        }
        do {
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        } catch {
            print("[Content] failed to decode \(resource).json: \(error)")
            return nil
        }
    }

    /// `Bundle.main` in a hosted unit test is the test bundle. The app bundle still holds the JSON.
    private static func resourceURL(_ resource: String, fileExtension: String = "json") -> URL? {
        let bundles = [Bundle.main, Bundle(for: ContentBundleLocator.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: resource, withExtension: fileExtension) {
                return url
            }
        }
        return nil
    }
}

private final class ContentBundleLocator: NSObject {}
