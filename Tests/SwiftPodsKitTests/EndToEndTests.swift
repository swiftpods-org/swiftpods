import CryptoKit
import Foundation
import SwiftPodsKit
import SwiftPodsTestSupport
import XCTest

/// Builds an iOS app with Xcode after `swiftpods install`. Needs Xcode, an iOS SDK and network access
/// to GitHub, so it runs only with SWIFTPODS_E2E=1.
final class EndToEndTests: XCTestCase {
    func testObjectiveCPlusPlusStaticLibraryImportsALocalSwiftPackageProduct() throws {
        guard ProcessInfo.processInfo.environment["SWIFTPODS_E2E"] == "1" else {
            throw XCTSkip("Set SWIFTPODS_E2E=1 to build with Xcode")
        }
        let shell = ProcessRunner()
        let project = Fixtures.project
            .replacingOccurrences(of: "main.swift", with: "main.mm")
            .replacingOccurrences(of: "sourcecode.swift", with: "sourcecode.cpp.objcpp")
            .replacingOccurrences(
                of: "explicitFileType = wrapper.application; includeInIndex = 0; path = App.app;",
                with: "explicitFileType = archive.ar; includeInIndex = 0; path = libApp.a;")
            .replacingOccurrences(
                of: #"productType = "com.apple.product-type.application";"#,
                with: #"productType = "com.apple.product-type.library.static";"#)
        let directory = try Fixtures.directory(
            podfile: """
                platform :ios, '15.0'
                target 'App' do
                  settings 'GENERATE_INFOPLIST_FILE' => 'YES', 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.swiftpods.objc-e2e',
                           'CODE_SIGNING_ALLOWED' => 'NO', 'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
                           'CLANG_ENABLE_MODULES' => 'YES', 'ENABLE_USER_SCRIPT_SANDBOXING' => 'YES',
                           'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -fmodules -fcxx-modules'
                  spm 'Interop', path: 'Modules/Interop'
                end
                """,
            project: project,
            files: [
                "main.mm": "@import Foundation;\n@import Interop;\nint main() { return [SPGreeter value] == 7 ? 0 : 1; }\n",
                "Modules/Interop/Package.swift": """
                    // swift-tools-version: 5.9
                    import PackageDescription
                    let package = Package(
                        name: "Interop",
                        platforms: [.iOS(.v15)],
                        products: [.library(name: "Interop", targets: ["Interop"])],
                        targets: [.target(name: "Interop")]
                    )
                    """,
                "Modules/Interop/Sources/Interop/Greeter.swift": """
                    import Foundation
                    @objc(SPGreeter) public final class Greeter: NSObject {
                        @objc public static func value() -> Int32 { 7 }
                    }
                    """,
            ])
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = try Installer(directory: directory, cache: directory.appendingPathComponent(".cache")).install(InstallOptions())
        let derived = directory.appendingPathComponent("DerivedData")
        _ = try shell.run("/usr/bin/xcrun", [
            "xcodebuild", "build", "-project", "App.xcodeproj", "-scheme", "App",
            "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path, "ARCHS=arm64", "-quiet",
        ], in: directory)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: derived.appendingPathComponent("Build/Products/Debug-iphonesimulator/libApp.a").path))
    }

    func testXcodeBuildsTheIntegratedApp() throws {
        guard ProcessInfo.processInfo.environment["SWIFTPODS_E2E"] == "1" else {
            throw XCTSkip("Set SWIFTPODS_E2E=1 to build with Xcode")
        }
        let shell = ProcessRunner()
        let directory = try Fixtures.directory(
            podfile: """
                platform :ios, '15.0'

                group :common do
                  settings 'GENERATE_INFOPLIST_FILE' => 'YES', 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.swiftpods.e2e',
                           'CODE_SIGNING_ALLOWED' => 'NO', 'SWIFT_VERSION' => '5.0', 'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
                           'ENABLE_USER_SCRIPT_SANDBOXING' => 'YES'
                end

                target 'App' do
                  use :common
                  spm 'https://github.com/apple/swift-collections.git', revision: '671108c96644956dddcd89dd59c203dcdb36cec7', products: ['DequeModule']
                  script_phase name: 'Stamp', script: 'echo stamped > "$DERIVED_FILE_DIR/stamp.txt"',
                               output_files: ['$(DERIVED_FILE_DIR)/stamp.txt'], execution_position: :before_compile
                end
                """,
            files: [
                "main.swift": """
                    import AppIntents
                    import DequeModule
                    #if HAS_ANSWER
                    import Answer
                    let values: Deque = [Int(answer())]
                    #else
                    let values: Deque<Int> = []
                    #endif
                    print(values)
                    """,
                "AnswerSource/answer.c": "int answer(void) { return 42; }\n",
                "AnswerSource/include/Answer.h": "int answer(void);\n",
                "AnswerSource/include/module.modulemap": "module Answer {\n  header \"Answer.h\"\n  export *\n}\n",
            ])
        defer { try? FileManager.default.removeItem(at: directory) }

        // A real static-library xcframework for the simulator.
        let source = directory.appendingPathComponent("AnswerSource")
        _ = try shell.run("/usr/bin/xcrun", [
            "--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=15.0", "-c", "answer.c", "-o", "answer.o",
        ], in: source)
        _ = try shell.run("/usr/bin/xcrun", ["libtool", "-static", "-o", "libAnswer.a", "answer.o"], in: source)
        _ = try shell.run("/usr/bin/xcrun", [
            "xcodebuild", "-create-xcframework", "-library", "libAnswer.a", "-headers", "include",
            "-output", directory.appendingPathComponent("Vendor/Answer.xcframework").path,
        ], in: source)

        let nestedResource = directory.appendingPathComponent("Vendor/Answer.xcframework/ios-arm64-simulator/AnswerRes.bundle")
        try FileManager.default.createDirectory(at: nestedResource, withIntermediateDirectories: true)
        try Data("nested-sdk-resource".utf8).write(to: nestedResource.appendingPathComponent("payload.txt"))
        let privacy = Data("<plist version=\"1.0\"><dict/></plist>".utf8)
        try privacy.write(to: nestedResource.appendingPathComponent("PrivacyInfo.xcprivacy"))
        var options = InstallOptions()
        options.resolve = true
        let installer = Installer(directory: directory, cache: directory.appendingPathComponent(".cache"))
        let podfile = directory.appendingPathComponent("Podfile")
        let original = try String(contentsOf: podfile, encoding: .utf8)
        let withSDK = original.replacingOccurrences(of: "use :common", with: """
            use :common
              binary 'Answer', path: 'Vendor', linker_flags: ['-ObjC'], system_frameworks: ['Foundation'],
                     resources: ['Answer.xcframework/ios-arm64-simulator/AnswerRes.bundle']
            """)
        _ = try installer.install(options)
        let project = directory.appendingPathComponent("App.xcodeproj/project.pbxproj")
        let digest = SHA256.hash(data: try Data(contentsOf: project))
        let derived = directory.appendingPathComponent("DerivedData")
        let app = derived.appendingPathComponent("Build/Products/Debug-iphonesimulator/App.app")
        let bundle = app.appendingPathComponent("AnswerRes.bundle")
        for sdk in [false, true, false] {
            try (sdk ? withSDK : original).write(to: podfile, atomically: true, encoding: .utf8)
            XCTAssertEqual(try installer.install(options).projects.flatMap(\.changes), [])
            var args = ["xcodebuild", "build", "-project", "App.xcodeproj", "-scheme", "App",
                        "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path, "ARCHS=arm64"]
            if sdk { args.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=HAS_ANSWER") }
            let log = try shell.run("/usr/bin/xcrun", args, in: directory)
            XCTAssertTrue(log.contains("** BUILD SUCCEEDED **"))
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: project)), digest)
            let stamps = FileManager.default.enumerator(atPath: derived.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix("/stamp.txt") }
            XCTAssertEqual(stamps?.count, 1, "The script phase ran")
            XCTAssertEqual(FileManager.default.fileExists(atPath: bundle.path), sdk)
            if sdk {
                XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("payload.txt")), Data("nested-sdk-resource".utf8))
                XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("PrivacyInfo.xcprivacy")), privacy)
            }
            let symbols = try shell.run("/usr/bin/xcrun", ["nm", "-gU", app.appendingPathComponent("App").path], in: nil)
            XCTAssertEqual(symbols.split(separator: "\n").filter { $0.hasSuffix(" _answer") }.count, sdk ? 1 : 0)
        }
    }

    /// The app embeds Plugin, which links a dynamic binary; Xcode leaves the binary out of the app, SwiftPods adds it.
    func testDynamicFrameworksOfAnEmbeddedFrameworkReachTheApp() throws {
        guard ProcessInfo.processInfo.environment["SWIFTPODS_E2E"] == "1" else {
            throw XCTSkip("Set SWIFTPODS_E2E=1 to build with Xcode")
        }
        let shell = ProcessRunner()
        let directory = try Fixtures.directory(
            podfile: """
                platform :ios, '15.0'

                group :common do
                  settings 'GENERATE_INFOPLIST_FILE' => 'YES', 'PRODUCT_NAME' => '$(TARGET_NAME)', 'SWIFT_VERSION' => '5.0',
                           'IPHONEOS_DEPLOYMENT_TARGET' => '15.0', 'ENABLE_USER_SCRIPT_SANDBOXING' => 'YES'
                end

                target 'App' do
                  use :common
                  settings 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.swiftpods.e2e'
                end

                target 'Plugin' do
                  use :common
                  settings 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.swiftpods.e2e.plugin'
                  binary 'Greeting', path: 'Vendor/Greeting.xcframework'
                end
                """,
            project: Fixtures.embeddingProject,
            files: [
                "main.swift": "import AppIntents\nprint(\"app\")\n",
                "plugin.swift": "import AppIntents\nimport Greeting\n\npublic func pluginValue() -> Int32 { greeting() }\n",
                "GreetingSource/greeting.c": "int greeting(void) { return 7; }\n",
                "GreetingSource/Greeting.framework/Headers/Greeting.h": "int greeting(void);\n",
                "GreetingSource/Greeting.framework/Modules/module.modulemap":
                    "framework module Greeting {\n  umbrella header \"Greeting.h\"\n  export *\n}\n",
            ])
        defer { try? FileManager.default.removeItem(at: directory) }

        // A real dynamic framework for the simulator.
        let source = directory.appendingPathComponent("GreetingSource")
        _ = try shell.run("/usr/bin/xcrun", [
            "--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=15.0", "-dynamiclib",
            "-install_name", "@rpath/Greeting.framework/Greeting", "greeting.c", "-o", "Greeting.framework/Greeting",
        ], in: source)
        _ = try shell.run("/usr/bin/xcrun", [
            "xcodebuild", "-create-xcframework", "-framework", "Greeting.framework",
            "-output", directory.appendingPathComponent("Vendor/Greeting.xcframework").path,
        ], in: source)

        _ = try Installer(directory: directory, cache: directory.appendingPathComponent(".cache")).install(InstallOptions())
        // Keep the outputs outside the system temporary directory. Otherwise
        // the script sandbox may allow undeclared writes to the app bundle.
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let derived = packageRoot.appendingPathComponent(".build/embedding-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: derived) }
        let arguments = [
            "xcodebuild", "build", "-project", "App.xcodeproj", "-scheme", "App",
            "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path, "ARCHS=arm64",
            "COPY_PHASE_STRIP=NO", "ALWAYS_SEARCH_USER_PATHS=NO",
        ]
        for _ in 0..<2 {
            let log = try shell.run("/usr/bin/xcrun", arguments, in: directory)
            XCTAssertTrue(log.contains("** BUILD SUCCEEDED **"))
            XCTAssertFalse(log.contains("error:") || log.contains("warning:"), log)
        }
        let frameworks = derived.appendingPathComponent("Build/Products/Debug-iphonesimulator/App.app/Frameworks")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: frameworks.path).sorted(), ["Greeting.framework", "Plugin.framework"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Greeting.framework/Headers").path))
        let loadCommands = try shell.run(
            "/usr/bin/otool", ["-l", derived.appendingPathComponent("Build/Products/Debug-iphonesimulator/App.app/App").path], in: nil)
        XCTAssertTrue(loadCommands.contains("@executable_path/Frameworks"), loadCommands)
        // codesign describes a signature on standard error.
        let signature = try shell.run(
            "/bin/sh", ["-c", #"exec /usr/bin/codesign -dv "$1" 2>&1"#, "codesign", frameworks.appendingPathComponent("Greeting.framework").path],
            in: nil)
        XCTAssertTrue(signature.contains("Signature=adhoc"), signature)
    }
}
