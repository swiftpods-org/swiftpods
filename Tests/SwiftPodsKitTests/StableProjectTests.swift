import CryptoKit
import Foundation
@testable import SwiftPodsKit
import SwiftPodsTestSupport
import SwiftPodsXcode
import XCTest

final class StableProjectTests: XCTestCase {
    /// Detect both changes in content and unnecessary in-place/atomic writes of identical bytes.
    private struct Snapshot: Equatable {
        let digest: Data
        let inode: UInt64
        let modified: Date

        init(_ file: URL) throws {
            digest = Data(SHA256.hash(data: try Data(contentsOf: file)))
            let fields = try FileManager.default.attributesOfItem(atPath: file.path)
            inode = try XCTUnwrap(fields[.systemFileNumber] as? NSNumber).uint64Value
            modified = try XCTUnwrap(fields[.modificationDate] as? Date)
        }
    }

    func testChangingPackageGraphDoesNotWriteTheProject() throws {
        let directory = try Fixtures.directory(files: [
            "Vendor/Ads.xcframework/Info.plist": "<plist version=\"1.0\"><dict/></plist>",
            "Vendor/More.xcframework/Info.plist": "<plist version=\"1.0\"><dict/></plist>",
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        let installer = Installer(directory: directory)
        let project = directory.appendingPathComponent("App.xcodeproj/project.pbxproj")
        let podfile = directory.appendingPathComponent("Podfile")
        let package = directory.appendingPathComponent("SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-App/Package.swift")
        let binary = directory.appendingPathComponent("SwiftPods/SwiftPodsBinaries")
        func write(_ app: String, _ plugin: String = "") throws {
            try "target 'App' do\n\(app)\nend\ntarget 'Plugin' do\n\(plugin)\nend\n"
                .write(to: podfile, atomically: true, encoding: .utf8)
        }
        try write("")
        _ = try installer.install(.init())
        let baseline = try Snapshot(project)
        func verify(_ app: String, _ plugin: String = "", contains: [String] = [], excludes: [String] = [],
                    line: UInt = #line) throws {
            try write(app, plugin)
            let report = try installer.install(.init())
            XCTAssertEqual(report.projects.flatMap(\.changes), [], line: line)
            XCTAssertEqual(try Snapshot(project), baseline, line: line)
            let pluginPackage = directory.appendingPathComponent("SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-Plugin/Package.swift")
            let manifest = try String(contentsOf: package, encoding: .utf8) + String(contentsOf: pluginPackage, encoding: .utf8)
            for match in contains { XCTAssertTrue(manifest.contains(match), match, line: line) }
            for match in excludes { XCTAssertFalse(manifest.contains(match), match, line: line) }
        }
        try verify("")
        let kit = "spm 'https://example.com/Kit.git', "
        let extra = "spm 'https://example.com/Extra.git', branch: 'main'"
        try verify(kit + "'1.0.0'", contains: [#"exact: "1.0.0""#, #".product(name: "Kit", package: "kit")"#])
        try verify(kit + "'1.1.0'", contains: [#"exact: "1.1.0""#], excludes: ["1.0.0"])
        try verify(kit + "'1.1.0'\n" + extra, contains: ["Extra.git", #"branch: "main""#])
        try verify(kit + "'1.1.0', products: %w[Core Logs]", contains: [#"name: "Core""#, #"name: "Logs""#],
                   excludes: ["Extra.git", #"name: "Kit""#])
        try verify(kit + "'~> 1.2'", contains: [#"from: "1.2.0""#])
        try verify(kit + "'~> 1.2.3'", contains: [#".upToNextMinor(from: "1.2.3")"#])
        try verify(kit + "range: ['1.2', '1.8']", contains: [#""1.2.0"..<"1.8.0""#])
        let revision = String(repeating: "a", count: 40)
        try verify(kit + "revision: '\(revision)'", contains: ["revision: \"\(revision)\""])
        try verify("", excludes: ["Kit.git"])
        let ads = "binary 'Ads', path: 'Vendor/Ads.xcframework'"
        let more = "binary 'More', path: 'Vendor/More.xcframework'"
        try verify(ads, contains: [#".package(path: "../../SwiftPodsBinaries")"#, #".product(name: "Ads""#])
        try verify(ads + "\n" + more, contains: [#".product(name: "More""#])
        try verify(more, excludes: [#".product(name: "Ads""#])
        XCTAssertFalse(FileManager.default.fileExists(atPath: binary.appendingPathComponent("Artifacts/Ads").path))
        try verify("", excludes: ["SwiftPodsBinaries"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: binary.appendingPathComponent("Artifacts").path))
        try verify("spm 'Local', path: 'First/Local'", contains: ["../../../First/Local"])
        try verify("spm 'Local', path: 'Second/Local'", contains: ["../../../Second/Local"], excludes: ["First/Local"])
        try verify(extra, kit + "'1.1.0', link: false", contains: ["Extra.git", "Kit.git", #"name: "SwiftPodsCompileOnly_Plugin","#])
        try verify(kit + "'1.2.0'", extra, contains: [#"exact: "1.2.0""#, #"name: "SwiftPods_Plugin","#])
        try "target 'Plugin' do\nend\ntarget 'App' do\nend\n".write(to: podfile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try installer.install(.init()).projects.flatMap(\.changes), [])
        XCTAssertEqual(try Snapshot(project), baseline)
        try verify("", "", excludes: ["Extra.git", "Kit.git"])

        let checkout = try Fixtures.directory(podfile: try String(contentsOf: podfile, encoding: .utf8),
                                              project: try String(contentsOf: project, encoding: .utf8))
        defer { try? FileManager.default.removeItem(at: checkout) }
        let clonedProject = checkout.appendingPathComponent("App.xcodeproj/project.pbxproj")
        let beforeInstall = try Snapshot(clonedProject)
        XCTAssertEqual(beforeInstall.digest, baseline.digest)
        XCTAssertEqual(try Installer(directory: checkout).install(.init()).projects.flatMap(\.changes), [])
        XCTAssertEqual(try Snapshot(clonedProject), beforeInstall)
        XCTAssertEqual(try Data(contentsOf: checkout.appendingPathComponent("SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-App/Package.swift")),
                       try Data(contentsOf: package))
    }

    func testSeparateProjectsWithTheSameTargetNameKeepIndependentGraphs() throws {
        let directory = try Fixtures.directory(files: ["Tools/Other.xcodeproj/project.pbxproj": Fixtures.project])
        defer { try? FileManager.default.removeItem(at: directory) }
        let installer = Installer(directory: directory)
        let files = ["App", "Tools/Other"].map { directory.appendingPathComponent($0 + ".xcodeproj/project.pbxproj") }
        var snapshots: [Snapshot] = []
        for (index, package) in ["First", "Second"].enumerated() {
            try """
                target 'App' do
                  project 'App.xcodeproj'
                  spm 'https://example.com/\(package).git', '1.0.0'
                end
                target 'App' do
                  project 'Tools/Other.xcodeproj'
                  spm 'Local', path: 'Vendor/Local'
                end
                """.write(to: directory.appendingPathComponent("Podfile"), atomically: true, encoding: .utf8)
            let report = try installer.install(.init())
            let current = try files.map(Snapshot.init)
            if index == 0 { snapshots = current }
            else {
                XCTAssertEqual(report.projects.flatMap(\.changes), [])
                XCTAssertEqual(current, snapshots)
            }
            func manifest(_ name: String) throws -> String {
                try String(contentsOf: directory.appendingPathComponent(
                    "SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-\(name)_App/Package.swift"), encoding: .utf8)
            }
            let app = try manifest("App")
            let other = try manifest("Other")
            XCTAssertTrue(app.contains("\(package).git"))
            XCTAssertFalse(app.contains("Vendor/Local"))
            XCTAssertFalse(other.contains("example.com"))
            XCTAssertTrue(other.contains("../../../Vendor/Local"))
        }
        _ = try installer.deintegrate()
        for file in files { XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), Fixtures.project) }
    }

    func testAddingAndRemovingASecondTargetKeepsTheFirstPackageAndItsReferences() throws {
        let podfile = "target 'App' do\n  spm 'Kit', path: 'Modules/Kit'\nend\n"
        let directory = try Fixtures.directory(podfile: podfile)
        defer { try? FileManager.default.removeItem(at: directory) }
        let installer = Installer(directory: directory)
        let path = directory.appendingPathComponent("App.xcodeproj")
        let file = path.appendingPathComponent("project.pbxproj")
        let root = directory.appendingPathComponent("SwiftPods/SwiftPodsDependencies")
        let manifest = root.appendingPathComponent("SwiftPodsDependencies-App/Package.swift")
        _ = try installer.install(.init())
        let first = try XcodeProject(path: path)
        let bytes = try Data(contentsOf: file)
        let package = try Data(contentsOf: manifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path))
        let app = try XCTUnwrap(first.nativeTargets.first { $0.name == "App" })
        let group = XcodeProject.identifier(ProjectIntegration.groupKey)
        let originalIDs = try ProjectIntegration.ownedIdentifiers(first).subtracting([group])
        let source = directory.appendingPathComponent("Podfile")
        try (podfile + "target 'Plugin' do\nend\n").write(to: source, atomically: true, encoding: .utf8)
        _ = try installer.install(.init())
        let both = try XcodeProject(path: path)
        XCTAssertEqual(first[app.id], both[app.id])
        for id in originalIDs { XCTAssertEqual(first[id], both[id], id) }
        XCTAssertEqual(try Data(contentsOf: manifest), package)
        try podfile.write(to: source, atomically: true, encoding: .utf8)
        _ = try installer.install(.init())
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: manifest), package)
        XCTAssertEqual(try installer.install(.init()).projects.flatMap(\.changes), [])
    }

    func testDeploymentFollowsNestedIncludesInAssignmentOrderAcrossInstalls() throws {
        let directory = try Fixtures.directory(
            podfile: "platform :ios, '15.0'\ntarget 'App' do\nend\n",
            files: [
                "Config/App.xcconfig": "IPHONEOS_DEPLOYMENT_TARGET = 15.0\n#include \"Nested Folder/Common.xcconfig\"\n#include? \"Missing.xcconfig\"\n",
                "Config/Nested Folder/Common.xcconfig": "#include \"../App.xcconfig\"\r\n#include? \"../Version.xcconfig\" // shared\r\n",
                "Config/Version.xcconfig": "IPHONEOS_DEPLOYMENT_TARGET = 17.0 // from include\n",
            ])
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try XcodeProject(path: directory.appendingPathComponent("App.xcodeproj"))
        let app = try XCTUnwrap(project.nativeTargets.first { $0.name == "App" })
        let base = project.put("user:settings", ["isa": "PBXFileReference", "path": "Config/App.xcconfig", "sourceTree": "SOURCE_ROOT"])
        for id in project.configurations(of: app.id).values { project[id]!["baseConfigurationReference"] = .string(base) }
        try project.save()
        let installer = Installer(directory: directory)
        let manifest = directory.appendingPathComponent("SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-App/Package.swift")
        func check(_ version: String) throws {
            _ = try installer.install(.init())
            let text = try String(contentsOf: manifest, encoding: .utf8)
            XCTAssertTrue(text.contains(".iOS(\"\(version)\")"), text)
        }
        try check("17.0")
        let snapshot = try Snapshot(project.file)
        let config = directory.appendingPathComponent("Config/App.xcconfig")
        let original = try Data(contentsOf: config)
        try FileManager.default.removeItem(at: config)
        try check("17.0")
        try original.write(to: config)
        try "IPHONEOS_DEPLOYMENT_TARGET = 17.1\n".write(
            to: directory.appendingPathComponent("Config/Version.xcconfig"), atomically: true, encoding: .utf8)
        try check("17.1")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Config/Nested Folder/Common.xcconfig"))
        try check("17.1")
        try "#include? \"Missing.xcconfig\"\n".write(to: config, atomically: true, encoding: .utf8)
        try check("15.0")
        try "#include \"Nested Folder/Common.xcconfig\"\nIPHONEOS_DEPLOYMENT_TARGET = 18.0\n".write(
            to: directory.appendingPathComponent("Config/App.xcconfig"), atomically: true, encoding: .utf8)
        try check("18.0")
        XCTAssertEqual(try Snapshot(project.file), snapshot)
    }

    func testSingleProjectUsesXcodeDeploymentTargetInsteadOfLowerPodfileVersion() throws {
        let directory = try Fixtures.directory(
            podfile: "platform :ios, '15.0'\ntarget 'App' do\n  spm 'NewSDK', path: 'Modules/NewSDK'\nend\n")
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try XcodeProject(path: directory.appendingPathComponent("App.xcodeproj"))
        let app = try XCTUnwrap(project.nativeTargets.first { $0.name == "App" })
        for (name, id) in project.configurations(of: app.id) {
            var settings = project[id]?["buildSettings"]?.dictionary ?? [:]
            settings["IPHONEOS_DEPLOYMENT_TARGET"] = name == "Debug" ? "17.1" : "17.0"
            project[id]!["buildSettings"] = .dictionary(settings)
        }
        try project.save()
        _ = try Installer(directory: directory).install(.init())
        let manifest = directory.appendingPathComponent("SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-App/Package.swift")
        XCTAssertTrue(try String(contentsOf: manifest, encoding: .utf8).contains(#".iOS("17.0")"#))
    }

    /// The workspace loads every generated package together, including the framework's
    /// custom base and a lower-deployment static target in the application project.
    func testXcodeBuildsWorkspaceWithMixedFloorsCustomBaseAndCollidingNames() throws {
        guard ProcessInfo.processInfo.environment["SWIFTPODS_E2E"] == "1" else {
            throw XCTSkip("Set SWIFTPODS_E2E=1 to build with Xcode")
        }
        let podfile = """
            platform :ios, '15.0'
            target 'My App' do
              project 'App.xcodeproj'
              spm 'ModernKit', path: 'Modules/ModernKit'
            end
            target 'Plugin' do
              project 'App.xcodeproj'
            end
            target 'My-App' do
              project 'Tools/Tools.xcodeproj'
              spm 'OtherKit', path: 'Modules/OtherKit'
            end
            """
        let config = "#include \"Flags.xcconfig\"\nSWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) FROM_CONFIG\n"
        var files = [
            "Both.xcworkspace/contents.xcworkspacedata": """
                <Workspace version="1.0">
                  <FileRef location="group:App.xcodeproj"/>
                  <FileRef location="group:Tools/Tools.xcodeproj"/>
                </Workspace>
                """,
            "Tools/Tools.xcodeproj/project.pbxproj": Fixtures.project
                .replacingOccurrences(of: "com.apple.product-type.application", with: "com.apple.product-type.framework")
                .replacingOccurrences(of: "wrapper.application", with: "wrapper.framework")
                .replacingOccurrences(of: "App.app", with: "App.framework"),
            "Tools/Config/User Settings.xcconfig": config,
            "Tools/Config/Flags.xcconfig": "SWIFT_VERSION = 5.0\n#include \"Shared/Versions.xcconfig\"\n",
            "Tools/Config/Shared/Versions.xcconfig": "IPHONEOS_DEPLOYMENT_TARGET = 16.0\n",
            "Tools/main.swift": """
                import AppIntents
                import OtherKit
                #if !FROM_CONFIG
                #error("The user's base configuration was lost")
                #endif
                public func sample() -> Int { number() }
                """,
            "main.swift": "import AppIntents\nimport ModernKit\nprint(number())\n",
        ]
        for (kit, version) in [("ModernKit", 17), ("OtherKit", 16)] {
            files["Modules/\(kit)/Package.swift"] = """
                // swift-tools-version: 5.9
                import PackageDescription
                let package = Package(name: "\(kit)", platforms: [.iOS(.v\(version))],
                    products: [.library(name: "\(kit)", targets: ["\(kit)"])], targets: [.target(name: "\(kit)")])
                """
            files["Modules/\(kit)/Sources/\(kit)/Kit.swift"] = "public func number() -> Int { 42 }\n"
        }
        let directory = try Fixtures.directory(podfile: podfile, files: files)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projects = ["App.xcodeproj", "Tools/Tools.xcodeproj"].map { directory.appendingPathComponent($0) }
        let projectFiles = projects.map { $0.appendingPathComponent("project.pbxproj") }
        let schemes = ["My App", "My-App"]
        for (index, path) in projects.enumerated() {
            var project = try XcodeProject(path: path)
            let app = try XCTUnwrap(project.nativeTargets.first { $0.name == "App" })
            project[app.id]!["name"] = .string(schemes[index])
            for id in project.configurations(of: project.rootID).values {
                project[id]!["buildSettings"] = ["SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "15.0",
                    "ALWAYS_SEARCH_USER_PATHS": "NO", "SWIFT_TREAT_WARNINGS_AS_ERRORS": "YES",
                    "ENABLE_USER_SCRIPT_SANDBOXING": "YES", "SWIFT_ENABLE_EXPLICIT_MODULES": "NO"]
            }
            for id in project.configurations(of: app.id).values {
                var settings: PBXObject = ["PRODUCT_NAME": "$(TARGET_NAME)", "GENERATE_INFOPLIST_FILE": "YES",
                    "PRODUCT_BUNDLE_IDENTIFIER": "org.swiftpods.probe", "CODE_SIGNING_ALLOWED": "NO"]
                if index == 0 {
                    settings["IPHONEOS_DEPLOYMENT_TARGET"] = "17.0"
                    settings["SWIFT_VERSION"] = "5.0"
                } else {
                    let ref = project.put("fixture:user-settings", ["isa": "PBXFileReference", "lastKnownFileType": "text.xcconfig",
                        "path": "Config/User Settings.xcconfig", "sourceTree": "SOURCE_ROOT"])
                    project[id]!["baseConfigurationReference"] = .string(ref)
                }
                project[id]!["buildSettings"] = .dictionary(settings)
            }
            try project.save()
        }
        let original = try projectFiles.map { try Data(contentsOf: $0) }
        let installer = Installer(directory: directory)
        _ = try installer.install(.init())
        let integrated = try projectFiles.map(Snapshot.init)
        // The user references must be recoverable from a checkout without generated files.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("SwiftPods"))
        XCTAssertEqual(try installer.install(.init()).projects.flatMap(\.changes), [])
        XCTAssertEqual(try projectFiles.map(Snapshot.init), integrated)
        // A clean checkout can receive its xcconfig from CI after frozen package resolution.
        // Restore only the file and let Xcode build with the already generated manifests.
        let base = directory.appendingPathComponent("Tools/Config/User Settings.xcconfig")
        try FileManager.default.removeItem(at: base)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("SwiftPods"))
        var frozen = InstallOptions()
        frozen.deployment = true
        frozen.offline = true
        let missing = try installer.install(frozen)
        XCTAssertTrue(missing.notes.contains { $0.hasPrefix("warning:") && $0.contains("User Settings.xcconfig") })
        try config.write(to: base, atomically: true, encoding: .utf8)
        let runner = ProcessRunner()
        for scheme in schemes {
            let arguments = ["xcodebuild", "build", "-workspace", "Both.xcworkspace", "-scheme", scheme,
                "-configuration", "Debug", "-destination", "generic/platform=iOS Simulator", "ARCHS=arm64",
                "-derivedDataPath", directory.appendingPathComponent("DerivedData").path]
            let initial = try runner.run("/usr/bin/xcrun", arguments, in: directory)
            XCTAssertTrue(initial.contains("** BUILD SUCCEEDED **"))
            XCTAssertFalse(initial.contains("warning:"), initial)
            if scheme == schemes[0] {
                let repeated = try runner.run("/usr/bin/xcrun", arguments, in: directory)
                XCTAssertFalse(repeated.split(separator: "\n").contains {
                    $0.hasPrefix("SwiftCompile ") && $0.contains("main.swift")
                }, repeated)
            }
        }
        XCTAssertEqual(try projectFiles.map(Snapshot.init), integrated)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("Tools/Config/User Settings.xcconfig"), encoding: .utf8), config)
        _ = try installer.deintegrate()
        XCTAssertEqual(try projectFiles.map { try Data(contentsOf: $0) }, original)
    }

    func testXcodeResolvesAndBuildsTwoVersionsWithoutWritingTheProject() throws {
        guard ProcessInfo.processInfo.environment["SWIFTPODS_E2E"] == "1" else {
            throw XCTSkip("Set SWIFTPODS_E2E=1 to resolve and build with Xcode")
        }
        let source = """
            import OrderedCollections
            let values: OrderedSet<Int> = [1, 2]
            #if UPDATED_SDK
            print(values.appending(contentsOf: [3, 4]))
            #else
            print(values)
            #endif
            """
        let directory = try Fixtures.directory(files: ["main.swift": source])
        defer { try? FileManager.default.removeItem(at: directory) }
        let installer = Installer(directory: directory)
        let project = directory.appendingPathComponent("App.xcodeproj")
        let file = project.appendingPathComponent("project.pbxproj")
        let resolved = PackageResolved.location(project: project)
        let podfile = directory.appendingPathComponent("Podfile")
        let derived = directory.appendingPathComponent("DerivedData")
        let runner = ProcessRunner()
        var baseline: Snapshot?
        var resolve = InstallOptions()
        resolve.resolve = true
        for (version, revision) in [
            ("1.1.4", "671108c96644956dddcd89dd59c203dcdb36cec7"),
            ("1.2.0", "c1805596154bb3a265fd91b8ac0c4433b4348fb0"),
        ] {
            let requirement = version == "1.1.4" ? "exact: '1.1.4'" : "range: ['1.1.0', '1.2.1']"
            try """
                platform :ios, '15.0'
                target 'App' do
                  settings 'GENERATE_INFOPLIST_FILE' => 'YES', 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.swiftpods.stability',
                           'CODE_SIGNING_ALLOWED' => 'NO', 'SWIFT_VERSION' => '5.0', 'ALWAYS_SEARCH_USER_PATHS' => 'NO',
                           'ENABLE_USER_SCRIPT_SANDBOXING' => 'YES', 'SWIFT_TREAT_WARNINGS_AS_ERRORS' => 'YES'
                  spm 'https://github.com/apple/swift-collections.git', \(requirement), products: ['OrderedCollections']
                end
                """.write(to: podfile, atomically: true, encoding: .utf8)
            var options = resolve
            if version == "1.2.0" {
                // Both versions satisfy the new range. Ordinary resolution keeps the pin.
                _ = try installer.install(resolve)
                XCTAssertEqual(try PackageResolved(contentsOf: resolved).pins.first?.version?.description, "1.1.4")
                options.updatePackages = true
                options.updateSources = true
            }
            let report = try installer.install(options)
            if baseline == nil { baseline = try Snapshot(file) }
            else { XCTAssertEqual(report.projects.flatMap(\.changes), []) }
            XCTAssertEqual(try Snapshot(file), baseline)
            let pin = try XCTUnwrap(PackageResolved(contentsOf: resolved).pins.first)
            XCTAssertEqual(pin.revision, revision)
            XCTAssertEqual(pin.version?.description, version)
            // Use one DerivedData and the same consumer source. The second build needs a new 1.2 API.
            var args = ["xcodebuild", "build", "-project", "App.xcodeproj", "-scheme", "App",
                        "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path, "ARCHS=arm64",
                        "-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates"]
            if version == "1.2.0" { args.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=UPDATED_SDK") }
            let log = try runner.run("/usr/bin/xcrun", args, in: directory)
            XCTAssertTrue(log.contains("** BUILD SUCCEEDED **"))
            XCTAssertEqual(try Snapshot(file), baseline)
        }
        // A checkout contains the project's pins and Podfile but none of SwiftPods/ or DerivedData.
        let checkout = try Fixtures.directory(podfile: try String(contentsOf: podfile, encoding: .utf8),
            project: try String(contentsOf: file, encoding: .utf8), files: [
                "main.swift": source, "App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved":
                    try String(contentsOf: resolved, encoding: .utf8),
            ])
        defer { try? FileManager.default.removeItem(at: checkout) }
        let clone = checkout.appendingPathComponent("App.xcodeproj")
        let cloneFile = clone.appendingPathComponent("project.pbxproj")
        let original = try Snapshot(cloneFile)
        var frozen = InstallOptions()
        frozen.offline = true
        frozen.deployment = true
        XCTAssertEqual(try Installer(directory: checkout).install(frozen).projects.flatMap(\.changes), [])
        XCTAssertEqual(try Snapshot(cloneFile), original)
        XCTAssertEqual(original.digest, baseline?.digest)
        XCTAssertEqual(try Data(contentsOf: PackageResolved.location(project: clone)), try Data(contentsOf: resolved))
        try "target 'App' do\nend\n".write(to: podfile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try installer.install(resolve).projects.flatMap(\.changes), [])
        XCTAssertEqual(try Snapshot(file), baseline)
        if FileManager.default.fileExists(atPath: resolved.path) {
            XCTAssertTrue(try PackageResolved(contentsOf: resolved).pins.isEmpty)
        }
    }
}
