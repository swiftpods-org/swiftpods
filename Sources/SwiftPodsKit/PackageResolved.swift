import Foundation
import SwiftPodsManifest

/// The package versions Xcode resolved for a project, from its `Package.resolved`.
struct PackageResolved {
    struct Pin: Equatable {
        let location: String
        let version: Version?
        let branch: String?
        let revision: String?
    }

    let pins: [Pin]

    /// Where Xcode keeps the file for a project opened on its own. A workspace keeps its own copy.
    static func location(project: URL) -> URL {
        project.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    }

    init(pins: [Pin]) { self.pins = pins }

    init(contentsOf file: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw SwiftPodsError("Cannot read \(file.path)", hint: "Commit Package.resolved, or run `swiftpods install --resolve`")
        }
        try self.init(data: data, file: file)
    }

    /// Reads schema versions 1 to 3. Fields Xcode may add later are ignored; registry pins are not compared.
    init(data: Data, file: URL) throws {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let schema = root["version"] as? Int
        else {
            throw SwiftPodsError(
                "Package.resolved is not valid", file: file.path, hint: "Regenerate it with `swiftpods install --resolve`")
        }
        let entries: [[String: Any]]
        let locationKey: String
        switch schema {
        case 1:
            entries = (root["object"] as? [String: Any])?["pins"] as? [[String: Any]] ?? []
            locationKey = "repositoryURL"
        case 2, 3:
            entries = root["pins"] as? [[String: Any]] ?? []
            locationKey = "location"
        default:
            throw SwiftPodsError("Package.resolved has unsupported schema version \(schema)", file: file.path)
        }
        pins = entries.compactMap { entry in
            guard let location = entry[locationKey] as? String, let state = entry["state"] as? [String: Any] else { return nil }
            if let kind = entry["kind"] as? String, kind != "remoteSourceControl", kind != "localSourceControl" { return nil }
            return Pin(
                location: location, version: (state["version"] as? String).flatMap(Version.init),
                branch: state["branch"] as? String, revision: (state["revision"] as? String)?.lowercased())
        }
    }

    /// Unlock only declared, movable requirements. Keep unrelated project pins,
    /// registry entries and unknown fields in the input passed to Xcode.
    static func unlocking(_ locations: Set<String>, in data: Data, file: URL) throws -> Data {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let schema = root["version"] as? Int, (1...3).contains(schema)
        else { throw SwiftPodsError("Invalid or unsupported Package.resolved", file: file.path) }
        let legacy = schema == 1
        guard var container = legacy ? root["object"] as? [String: Any] : root,
            let pins = container["pins"] as? [[String: Any]] else {
            throw SwiftPodsError("Package.resolved has no pin list", file: file.path)
        }
        let retained = pins.filter { pin in
            if let kind = pin["kind"] as? String, kind != "remoteSourceControl", kind != "localSourceControl" { return true }
            guard let url = pin[legacy ? "repositoryURL" : "location"] as? String else { return true }
            return !locations.contains(PackageLocation.fetchIdentity(url))
        }
        guard retained.count != pins.count else { return data }
        if legacy {
            container["pins"] = retained
            root["object"] = container
        } else {
            root["pins"] = retained
            root["originHash"] = nil
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// What keeps the pins from satisfying the Podfile's packages.
    func problems(for packages: [Package]) -> [String] {
        let pinsByOrigin = Dictionary(grouping: pins) { PackageLocation.fetchIdentity($0.location) }
        let remoteIdentities = Set(pins.map { PackageLocation.identity($0.location) })
        var result: [String] = []
        for package in packages {
            if package.isOverride, remoteIdentities.contains(package.identity) {
                result.append("\(package.name) is a local override and must not have a remote pin")
            }
            guard case .remote(let url) = package.location, let requirement = package.requirement else { continue }
            let matching = pinsByOrigin[PackageLocation.fetchIdentity(url)] ?? []
            guard matching.count == 1, let pin = matching.first else {
                result.append(matching.isEmpty ? "\(package.name) (\(url)) has no pin" : "\(package.name) has duplicate pins for \(url)")
                continue
            }
            switch requirement {
            case .branch(let branch):
                if pin.branch != branch {
                    result.append("\(package.name) is pinned to \(pin.branch.map { "branch " + $0 } ?? "a version"), the Podfile requires branch \(branch)")
                }
            case .revision(let revision):
                if pin.revision != revision.lowercased() {
                    result.append("\(package.name) is pinned to revision \(pin.revision ?? "none"), the Podfile requires \(revision)")
                }
            default:
                guard let version = pin.version else {
                    result.append("\(package.name) is pinned to \(pin.branch.map { "branch " + $0 } ?? "a revision"), the Podfile requires \(requirement)")
                    continue
                }
                if !requirement.allows(version) {
                    result.append("\(package.name) is pinned to \(version), the Podfile requires \(requirement)")
                }
            }
        }
        return result
    }
}
