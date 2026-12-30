# SwiftPods

Declare Swift packages, prebuilt SDKs, build settings and scripts for each Xcode
target in one `Podfile`. SwiftPods generates a local package per target.
Once the targets are connected, changing dependencies leaves `project.pbxproj`
untouched. Xcode and Swift Package Manager resolve and build the packages.

SwiftPods reads the familiar Podfile syntax as data. The CLI runs without
Ruby or CocoaPods.

[Website](https://swiftpods.org) · [Podfile reference](docs/Podfile.md) ·
[Design](docs/Design.md) · [Installation and releases](docs/Release.md)

## Installation

```sh
brew tap swiftpods-org/swiftpods https://github.com/swiftpods-org/swiftpods.git
brew install swiftpods-org/swiftpods/swiftpods
```

For CI, [pin a release](https://swiftpods.org/downloads/#ci).
You can also [build from source](docs/Development.md).

## Getting started

Create a `Podfile` next to your Xcode project. Replace `MyApp` with the name
of an existing target.

```ruby
platform :ios, '15.0'

target 'MyApp' do
  spm 'https://github.com/Alamofire/Alamofire.git', '~> 5.9'
end
```

Install the package, then open the project in Xcode and build.

```sh
swiftpods install --resolve
```

**First install or upgrade from an earlier integration** — review and commit
the one-time Xcode project diff with the `Podfile` and `Package.resolved`.
SwiftPods replaces its old direct links with two products per target, one for
linking and one for compile-only dependencies. It combines your existing
xcconfig with generated settings and adds Prepare and Finish build phases.
Keep the generated `SwiftPods/` directory in `.gitignore`.

**Later edits** — run `swiftpods install --resolve` to keep compatible pins.
Use `swiftpods update` to refresh unpinned catalogs and ask Xcode for newer
versions within declared ranges and branches. Exact versions and revisions
stay fixed. Review the lockfile changes before committing. Adding targets or
changing project configurations can still change the Xcode project.

See the [generated package example](docs/Design.md#generated-package-example)
and the guides to [binary SDKs](docs/Podfile.md#binary-sdks) and
[sharing an SDK with static plugins](docs/Podfile.md#compile-an-sdk-into-the-application-use-it-from-static-plugins).

## Sharing declarations

Groups replace Ruby helper methods, and `include` replaces `require_relative`,
so several projects can share one list of SDKs:

```ruby
# ../Shared/ads.podfile
group :ads do
  spm 'https://github.com/AppLovin/AppLovin-MAX-Swift-Package.git', '~> 13.6',
      products: ['AppLovinSDK']
end
```

```ruby
# Podfile
include '../Shared/ads.podfile'

target 'Game' do
  use :ads
  settings 'OTHER_LDFLAGS' => '$(inherited) -ObjC'
end
```

Well-known packages can be named without their repository; SwiftPods looks
them up in the [public catalog](https://github.com/swiftpods-org/swiftpods-catalog):

```ruby
spm 'Datadog', '~> 3.15'
spm 'Firebase', '~> 13.0', products: %w[FirebaseCore FirebaseAnalytics]
```

See the [Podfile reference](docs/Podfile.md) for target inheritance,
`abstract_target`, version requirements, binaries, settings and script phases.

## Commands

```sh
swiftpods check                 # read the Podfile and show what each target gets
swiftpods search Datadog        # find a package in the catalog
swiftpods install               # generate dependencies and integrate targets
swiftpods update                # refresh catalogs, declared ranges and branches
swiftpods install --deployment  # CI: verify the frozen dependency graph
swiftpods install --project ../Build/App.xcodeproj  # the project of targets that name none
swiftpods deintegrate           # remove everything SwiftPods added
swiftpods deintegrate --cocoapods  # also remove a CocoaPods or SwiftPods 0.1 integration
```

## Reproducible builds

- Commit Xcode's `Package.resolved` for remote dependencies. Commit
  `SwiftPods.lock` too when using catalogs or
  [package overrides](docs/Podfile.md#pin-a-transitive-package-to-a-commit).
  It records catalog commits and entry checksums, and the contents of each
  override by digest.
- Generate any required xcconfig files before installation so SwiftPods can
  read each target's deployment version, including nested includes.
- Run `swiftpods install --deployment` in CI to validate the frozen graph.
  For overrides, restore the locked trees under `SwiftPods/Overrides/` first.
  An ordinary `swiftpods install` can recreate them. Check for lockfile changes
  before running deployment validation.
- To refresh only catalog metadata, preview with `swiftpods check --update-sources`
  and apply with `swiftpods install --update-sources`.

`install` replaces changed package, settings and scripts folders as a whole,
so files written into one, such as build products, are removed.
`deintegrate` removes only SwiftPods' generated packages, settings, scripts and
ownership marker. Unknown files or directories inside `SwiftPods/` are preserved.

`--json` gives machine-readable output. In Fastlane lanes, use the
[SwiftPods plugin](docs/Fastlane.md); in Unity, the [SwiftPods package](docs/Unity.md).

## Coming from CocoaPods or SwiftPods 0.1

Replace each `pod` with the SDK's Swift package (`spm`) or its prebuilt archive
(`binary`), move `post_install` build settings into `settings`, and replace Ruby
helpers with `group`, `use` and `include`. Remove the old integration first with
`swiftpods deintegrate --cocoapods`, which needs neither CocoaPods nor Ruby.
Package references a previous tool added are taken over with
`swiftpods install --adopt`. Every CocoaPods construct SwiftPods does not
support fails with an error that names its replacement.

## License

SwiftPods is distributed under the [MIT License](LICENSE).
