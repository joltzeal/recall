import Foundation
import RecallContracts

public struct Services: Sendable {
    public let storage: Storage
    public let ai: (any TextGeneration)?
    public let readers: [FeatureID: any RecordReader]

    public init(storage: Storage, ai: (any TextGeneration)? = nil,
                readers: [FeatureID: any RecordReader] = [:]) {
        self.storage = storage
        self.ai = ai
        self.readers = readers
    }
}

public struct Module: Sendable {
    public let id: FeatureID
    public let dependencies: [FeatureID]
    public let migrations: [Migration]
    public let make: @Sendable (Services) throws -> Feature

    public init(id: FeatureID, dependencies: [FeatureID] = [], migrations: [Migration] = [],
                make: @escaping @Sendable (Services) throws -> Feature) {
        self.id = id
        self.dependencies = dependencies
        self.migrations = migrations
        self.make = make
    }

    public static func ordered(_ modules: [Module]) throws -> [Module] {
        var available = Set<FeatureID>()
        for module in modules {
            let id = module.id.value
            guard id.range(of: "^[a-z][a-z0-9-]*$", options: .regularExpression) != nil,
                  available.insert(module.id).inserted,
                  module.migrations.allSatisfy({ $0.name.hasPrefix(id + ".") }),
                  Set(module.dependencies).count == module.dependencies.count else {
                throw WorkspaceError.invalidRegistration(id)
            }
        }
        var pending = modules
        var resolved = Set<FeatureID>()
        var result = [Module]()
        while !pending.isEmpty {
            guard let index = pending.firstIndex(where: { resolved.isSuperset(of: $0.dependencies) }) else {
                throw WorkspaceError.invalidRegistration(pending.map(\.id.value).joined(separator: ", "))
            }
            let next = pending.remove(at: index)
            resolved.insert(next.id)
            result.append(next)
        }
        return result
    }
}
