import Foundation

typealias TopicProfileFile = LocalModelFile<TopicProfiles.Snapshot>

extension LocalModelFile where Snapshot == TopicProfiles.Snapshot {
    convenience init(url: URL) {
        self.init(url: url, maxBytes: 2 * 1024 * 1024) { snapshot in
            let record = snapshot.confirmed()
            return record.profiles.isEmpty ? nil : try JSONEncoder().encode(record)
        }
    }
}
