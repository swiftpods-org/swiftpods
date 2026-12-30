# Development

You need macOS 13 or later and Xcode with its command-line tools selected.

```sh
git clone https://github.com/swiftpods-org/swiftpods.git
cd swiftpods
swift build -c release
.build/release/swiftpods --help
```

## Layout

| Module | Contents |
| --- | --- |
| `SwiftPodsManifest` | Podfile lexer, parser and evaluator; the typed `Manifest`. |
| `SwiftPodsXcode` | `project.pbxproj` reading and minimal-diff writing. |
| `SwiftPodsKit` | Installation: project integration, binary packages, `Package.resolved`, catalog provenance in `SwiftPods.lock`. |
| `swiftpods` | Command line. |

See [Design](Design.md) for the decisions behind them.

## Tests

```sh
swift test -Xswiftc -warnings-as-errors
swift test -c release -Xswiftc -warnings-as-errors
python3 -m unittest discover -s Tests/Tooling -t . -p '*_tests.py'
python3 -m scripts.package
bundle exec ruby Tests/FastlanePlugin/run.rb
```

Without `--destination`, the packaging command builds a temporary distribution.
Its smoke tests run the packaged CLI against a local Podfile and install a
checksummed tar archive through `swiftpods install`. They verify the extracted
XCFramework metadata in the generated binary package.

Run tests locally before pushing changes. CI/CD builds the distributions and
gem, signs and notarizes the executables, and verifies artifact integrity.
It does not run test suites or runtime smoke tests. After publication, test
the downloaded release through a verified installation.

Use the consumer's Xcode toolchain for both test configurations.
Consumer checks must cover a fresh `install --resolve` and an unchanged repeat
install.

Xcode builds and the project corpus check are opt-in:

- `SWIFTPODS_E2E=1 swift test -Xswiftc -warnings-as-errors --filter EndToEndTests` installs into a sample iOS
  app and builds it with Xcode. It adds and removes a real binary SDK, checks its
  symbol, resource bundle and privacy manifest, and reuses DerivedData. The
  dynamic embedding test builds twice with script sandboxing and keeps
  DerivedData outside the system temporary directory to catch undeclared
  script outputs. It needs an iOS SDK and access to GitHub.
- `SWIFTPODS_E2E=1 swift test -Xswiftc -warnings-as-errors --filter StableProjectTests`
  checks the SHA-256, inode and modification date across dependency edits,
  multiple projects, resolution and a fresh checkout. It checks package reference
  stability when adding and removing a second target and follows nested xcconfig
  includes for deployment versions. Xcode builds two versions
  of swift-collections with one consumer source and uses an API added in 1.2.0.
  It also builds both schemes of a shared workspace with colliding sanitized
  module names, mixed deployment targets and a custom framework xcconfig.
  A fresh deployment install without that file must build after the file is
  restored, without running a second install.
  A second build checks that Swift sources stay up to date with explicit
  modules disabled.
- `swift test -Xswiftc -warnings-as-errors --filter ProjectIntegrationFixTests`
  covers duplicated configurations and targets, synchronized folders, removed
  base references, and recovery when the xcconfig is missing on disk.
- `SWIFTPODS_E2E=1 swift test -Xswiftc -warnings-as-errors --filter StaticPackageIntegrationTests`
  compiles a linked app using Swift, Objective-C, Objective-C++ and C++ with
  transitive imports, a generated Swift header and source module maps. It also
  builds a local SDK shared by an app and two static plugins in Simulator Debug/Release
  and unsigned iOS Release, with `-ObjC` and script sandboxing. It checks archive
  members and final symbols, then updates/removes the SDK and deintegrates without
  cleaning DerivedData. The archive regression also builds local static and dynamic
  Swift frameworks, overrides plugin product directories, uses project and DerivedData
  paths with spaces, and repeats device/simulator archives before and after relocating
  public headers and removing integration. It needs Xcode and iOS SDKs, but no network dependencies.
- `SWIFTPODS_PBX_CORPUS=/path/to/projects swift test --filter testCorpusRoundTrip`
  checks that real `project.pbxproj` files (any file names in that directory)
  round-trip byte for byte. Keep private projects outside the repository.

Compiler warnings are errors in CI. Keep changes small and single-purpose, and
record new design decisions in [Design](Design.md) before implementing them.

## Fastlane plugin

The plugin supports Ruby 3.0 and later. Its development dependencies are
separate from the gem's runtime contract: `Gemfile.lock` pins a graph whose gem
metadata accepts both Ruby 3.0 and Ruby 4.0, including Fastlane 2.237.0 and
Bundler 2.5.23. CI builds the gem at both ends of that range with frozen mode
enabled, so neither job may rewrite the lock. Run the plugin suite locally
before pushing.

The plugin declares `fiddle` as a runtime dependency for its ACL checks because
Ruby 4 no longer includes it as a default gem. Bundler installs it for consumers
as well as for the test suite.

When changing plugin dependencies, regenerate the lock with the minimum Ruby
version, retain a SHA-256 entry for every remote gem, and run both matrix jobs.
Do not raise `required_ruby_version` merely to accommodate the newest Fastlane
development dependency.
