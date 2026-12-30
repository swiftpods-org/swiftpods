# Podfile reference

A `Podfile` next to your Xcode project declares the Swift packages, binary SDKs,
build settings and script phases of each target. It uses Podfile syntax, but
SwiftPods reads it as data: nothing in it is executed and Ruby is not needed.

```ruby
platform :ios, '15.4'
project 'Game.xcodeproj'

include '../Shared/ads.podfile'        # groups shared by several projects

group :analytics do
  spm 'https://github.com/firebase/firebase-ios-sdk.git', '~> 13.0',
      products: %w[FirebaseCore FirebaseAnalytics FirebaseCrashlytics]
  script_phase name: 'Crashlytics',
               script: '"${BUILD_DIR%/Build/*}/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run"',
               execution_position: :after_compile
end

target 'Game' do
  use :analytics, :ads
  spm 'Networking', path: 'Modules/Networking'
  settings 'OTHER_LDFLAGS' => '$(inherited) -ObjC'

  target 'GameTests' do
    inherit! :none                        # the app's packages stay linked into the app only
    spm 'https://github.com/pointfreeco/swift-snapshot-testing.git', '~> 1.18',
        products: ['SnapshotTesting']
  end
end
```

## Syntax

Statements are a name followed by arguments, optionally with a `do … end`
block. Values are strings (`'…'`, `"…"` without interpolation), symbols
(`:ios`), numbers, `true`, `false`, arrays (`[…]`, `%w[…]`, `%i[…]`) and hashes
(`key: value`, `:key => value`, `'KEY' => value`). Parentheses around
arguments are optional, `#` starts a comment, and a statement continues on the
next line after `,`, an opening bracket, `=>` or `\`.

Variables, `def`, `if`, `require` and string interpolation are rejected. Use
`include` and `group` to share declarations.

## Top level

| Statement | Meaning |
| --- | --- |
| `platform :ios, '15.0'` | Default platform and deployment target. Platforms: `ios`, `macos` (`osx`), `tvos`, `watchos`, `visionos`. |
| `project 'Path.xcodeproj'` | Default project, as a relative path inside the Podfile directory. Without it, the only `.xcodeproj` next to the Podfile. |
| `source 'https://…/catalog.git'` | A catalog that resolves package names (see below). Without any, the public catalog. |
| `include 'path.podfile'` | Reads `platform`, `group` and `include` statements from another file, relative to the including file. |
| `group :name do … end` | Named declarations a target can `use`; it may take parameters (see below). |
| `target 'Name' do … end` | An existing Xcode target. |
| `abstract_target 'Name' do … end` | A scope whose declarations its nested targets inherit; no Xcode target. |

## Inside targets and groups

| Statement | Meaning |
| --- | --- |
| `spm …` | A Swift package and the products the target links. |
| `binary …` | A prebuilt SDK linked by the target. |
| `use :a, :b` | Applies groups. Groups can use other groups. |
| `use :a, flag: false` | Applies a group with parameter values. |
| `with :flag do … end` | Groups only. Declarations that apply while the parameter is true. |
| `settings 'KEY' => 'value'` | Build settings for the target; add `configurations: ['Debug']`, or write `'KEY[config=Debug]'`, to restrict them. A restricted value overrides the target's value for all configurations. |
| `script_phase name: …, script: …` | A Run Script phase on the target. |
| `inherit! :complete \| :search_paths \| :none` | Targets only. What a nested target takes from its parent (default `:complete`). |
| `platform`, `project` | Targets only. Override the defaults. |

A nested target inherits its parent's declarations: with `:complete` it links
them, with `:none` it ignores them. `:search_paths` (compile against the
parent's packages without linking them) is reserved and currently rejected.

Build-setting values become generated `.xcconfig` lines. Scalar values retain
explicit xcconfig quoting and escaping. Array elements are joined with spaces
and elements containing spaces are quoted; use a scalar value instead when an
element itself needs a quote or backslash. Control characters are rejected in
values and configuration names, as are selector characters in configuration
names.

### Group parameters

A group can declare true/false parameters with defaults; `with` blocks inside
it apply only while their parameter is true, and `use` can override each value:

```ruby
group :applovin_max, amazon: true do
  spm 'AppLovinSDK', '13.6.4'
  with :amazon do
    binary 'AppLovinMediationAmazonAdMarketplaceAdapter', '5.6.4.0'
  end
end

target 'Game' do
  use :applovin_max                   # amazon: true
end

target 'Lite' do
  use :applovin_max, amazon: false
end
```

### Swift packages

The Podfile controls requirements and selected products. Each native target
has its own generated package and deployment floor. SwiftPods reads literal
deployment versions from Xcode target and project settings, including the
base xcconfig and its nested `#include` and `#include?` files, and falls back
to the Podfile platform. Relative paths start at the including file. A later
assignment overrides one from an earlier include. With different values
across configurations the wrapper uses the lowest value for that target.
SwiftPods does not evaluate arbitrary build-setting expressions at install time.

The first `swiftpods install` migrates SwiftPods' direct product links.
Review and commit this one-time project diff. Later dependency edits regenerate
files under `SwiftPods/`. Changes to integrated targets, project paths or
configuration structure may require a new project diff. Each package lives in
its own subdirectory of `SwiftPods/SwiftPodsDependencies/` from the first install.

SwiftPods retains an existing include of its settings. Otherwise it generates a
configuration that includes the user's base xcconfig and the target settings.
Duplicates of a configuration or target inherit the original base. If you remove
that reference from the project, `install` and `deintegrate` warn and continue
without it. To restore it, select the base in Xcode and run `install` again.
If the reference remains but the file is missing on disk, `install` warns and
keeps the required `#include`, including with `--deployment`. Xcode fails the
build for that configuration until you restore the file. `deintegrate` restores
the reference even if the file is still missing. Keep `$(inherited)` when
overriding compiler flags or search paths in a target.

Generate xcconfigs before `install` on CI. If a required file is temporarily
missing, SwiftPods reuses the target's previous deployment version when
available and checks the minimum versions of its local SDKs. You can rebuild
after restoring the file if the generated version still fits the target and
its SDKs. On a fresh checkout with remote packages, only the missing file may
specify the necessary version. In that case restore it and rerun `install`.

`install --resolve` asks Xcode to resolve the graph while keeping compatible
pins. `swiftpods update` also refreshes unpinned catalogs and lets Xcode choose
new versions for declared ranges and branches. Exact versions and revisions
remain fixed. Xcode still enforces the full dependency graph. This operation
may need network access and a fresh checkout of the graph. Use
`install --deployment` to validate a frozen installation.

```ruby
spm 'Firebase', git: 'https://github.com/firebase/firebase-ios-sdk.git',
                exact: '13.0.1', products: %w[FirebaseCore]
spm 'https://github.com/Alamofire/Alamofire.git', '~> 5.9'     # product Alamofire
spm 'Networking', path: 'Modules/Networking'                    # local package
```

The first argument is a name or a Git URL; a URL's last path component (without
`.git`) becomes the name. `products` defaults to that name.

A name without `git`, `path` or URL is looked up in the catalogs, which supply
the repository and default products:

```ruby
spm 'Datadog', '~> 3.15'                                   # DatadogCore
spm 'Firebase', '~> 13.0', products: %w[FirebaseCore]      # no default products
```

Some catalog packages encode a longer vendor version in their major version,
as AppLovin MAX adapters do (adapter 13.9.0.0 is package version 13090000.0.0).
For those, write the vendor's version: `spm 'AppLovinMediationGoogleAdapter', '13.9.0.0'`
or `'~> 13.9.0.0'`; SwiftPods translates it.

The public catalog is [swiftpods-org/swiftpods-catalog](https://github.com/swiftpods-org/swiftpods-catalog).
`source` lines replace it with your own catalogs, searched in order; list it too
to keep using it. `install` reuses catalog commits already recorded in
`SwiftPods.lock`; `install --update-sources` explicitly fetches the latest and
updates that lock. `source 'url', revision: '0123456789abcdef0123456789abcdef01234567'`
pins a commit independently of the lock. `swiftpods search
NAME` finds entries.

Remote package and catalog repositories use HTTPS or SSH URLs. Local catalogs
may use an absolute path or `file://` URL. A `revision` pin is the complete
40-character SHA-1 or 64-character SHA-256 object ID; abbreviated hashes are not
integrity pins and are rejected.

SwiftPods runs Git with your own configuration, credentials and SSH settings,
so a private or internal catalog works wherever `git clone` does. Git never
prompts for a password; set credentials up as you would for a clone in CI.

A remote package needs exactly one requirement:

| Requirement | Xcode requirement |
| --- | --- |
| `'1.2.3'`, `'= 1.2.3'`, `exact: '1.2.3'` | Exact version |
| `'~> 1.2'`, `'~> 1'`, `from: '1.2.0'`, `up_to_next_major: '1.2.0'` | Up to next major from 1.2.0 |
| `'~> 1.2.3'`, `up_to_next_minor: '1.2.3'` | Up to next minor from 1.2.3 |
| `'>= 1.2', '< 2.0'`, `range: ['1.2', '2.0']` | Range 1.2.0 ..< 2.0.0 |
| `branch: 'main'`, `revision: '<full commit object ID>'` | Branch or commit |

Versions must have at most three numeric components. A lower bound without an
upper bound is rejected.

#### Pin a transitive package to a commit

Use an override when a package such as Neon requires SwiftTreeSitter from
a branch and you need to build against an exact commit. SwiftPods installs the
commit as a local package with the same identity in
`SwiftPods/Overrides/swifttreesitter`.

```ruby
target 'Napu' do
  spm 'https://github.com/slsrepo/Neon.git',
      revision: '38cf4a6a05a6aa1e038b65a16f773c77d4145efc'
  spm 'https://github.com/ChimeHQ/SwiftTreeSitter',
      revision: 'cbe31cb3601aa29c1f64b6e4328733511126d6d5',
      override: true, submodules: true
end
```

Xcode uses the local SwiftTreeSitter for Neon and omits it from
`Package.resolved`. Add `products: ['SwiftTreeSitter']` when you want the target to
link the product. An override requires a Git URL and a full commit
ID. Each package identity can have one source and revision.

`submodules: true` includes direct submodules from their exact Git commits.
Each needs an absolute HTTPS or SSH URL in the committed `.gitmodules`.
Nested submodules are rejected. SwiftPods reads Git blobs directly, so an LFS
pointer remains a pointer. It includes tracked files under `.swiftpm` and `.build`
in the tree digest.

Keep `SwiftPods.lock` and `Package.resolved` to reproduce this integration.
Run `swiftpods install` to materialize the overrides, or use `--offline` with
a warm cache. `install --deployment` checks the existing override payload
against `SwiftPods.lock` and Xcode validates the rest of the frozen graph.

#### Compile an SDK into the application, use it from static plugins

`link: false` builds the package and makes its modules and public headers
available for compilation, without linking or archiving the SDK's object files
in the consuming target.
Use this for a static plugin when the application owns the SDK's final linkage:

```ruby
target 'App' do
  spm 'SharedSDK', path: 'Modules/SharedSDK'
end

target 'AnalyticsPlugin' do
  spm 'SharedSDK', path: 'Modules/SharedSDK', link: false
end
```

The application must declare every SDK product it needs to link. Other static
plugins sharing it also use `link: false`. The plugin can import Swift modules,
Clang modules, generated Swift Objective-C interfaces, and public headers from
the product's transitive dependencies. Objective-C++
code using `@import` also needs Clang C++ modules enabled, for example
`OTHER_CPLUSPLUSFLAGS = $(inherited) -fmodules -fcxx-modules`.

Every target has a stable `SwiftPodsCompileOnly-<Target>` product referenced by
a `PBXTargetDependency` with `productRef`. Merely
omitting a Frameworks entry is insufficient: a product left in
`packageProductDependencies` is still archived by Xcode into a native static
library. For static libraries and targets using `link: false`, Prepare
publishes the module maps and header paths for Swift, C++, Objective-C and
Objective-C++, including transitive modules whose names differ from the
package product. The helper uses the selected Xcode toolchain, runs with
script sandboxing enabled and diagnoses incompatible build metadata.
Ordinary linked applications and frameworks use Xcode's compiler arguments
plus the generated Swift header search path.

The default, `link: true`, links through `SwiftPods-<Target>`. When the same
product is declared more than once in a target (including through groups or
inheritance), a linked declaration wins. A child declaration with `link: false`
cannot undo an inherited linked declaration; use `inherit! :none` and declare
the intended dependencies explicitly, or share compile-only declarations and
add the linked declaration in the application.

### Binary SDKs

Binaries in the catalog need only a version, as `binary 'HyprMX', '6.4.2'`; the
catalog supplies the archive, its checksum and how to link it.

```ruby
binary 'HyprMXAdapter',
       url: 'https://example.com/HyprMX-6.4.2.zip',
       sha256: '3f1c…',
       system_frameworks: %w[WebKit AVFoundation],
       libraries: %w[z c++],
       linker_flags: ['-ObjC']
binary 'Analytics', path: 'Vendor/Analytics.xcframework'
```

Remote binary archives use HTTPS; signed query parameters are supported, while
credentials and URL fragments are rejected. An absolute local `file:///…` URL
is available for development and tests. A binary `path` stays inside the
Podfile directory. Archive `xcframeworks` and `resources` paths may contain
spaces but must be relative, without traversal or variable expansion.

SwiftPods downloads the archive (`.zip`, `.tar.gz`, `.tgz`, `.tar.xz`), checks
its SHA-256, and exposes every `.xcframework` inside it as one product named
after the declaration. Use `xcframeworks: ['Path/In/Archive.xcframework']` (or just
`'Archive.xcframework'`, found at any depth) to choose some of them and `dependencies: ['OtherBinary']` when one binary
requires another. `resources: ['SDK/Resources.bundle']` copies resource bundles
into the app bundle of every target that links the binary, where SDKs that
shipped through CocoaPods expect them. Archives are cached by checksum.

Xcode embeds every framework of a binary package, which CocoaPods never did for
static ones. In its copy of an iOS framework, SwiftPods therefore moves a
versioned bundle's contents to the top level, unwraps a static library packed in
a single-architecture universal binary, and adds a minimal `Info.plist` when one
is missing. `swiftpods install` prints a note for each repair. A signed
XCFramework is never modified, because Xcode verifies its signature; the note
then names the repair it would have needed.

### Script phases

`name` and `script` are required. Optional: `shell_path`, `input_files`,
`output_files`, `input_file_lists`, `output_file_lists`,
`execution_position` (`:before_compile`, `:after_compile`, `:any`),
`based_on_dependency_analysis`, `show_env_vars_in_log`.

`show_env_vars_in_log` defaults to `false`. When explicitly enabled it prints
only a small, non-secret build-diagnostics allowlist (`ACTION`, `CONFIGURATION`,
`PLATFORM_NAME`, `SDK_NAME`, `ARCHS`), never the complete process environment.

Scripts do not become phases of their own, so editing them leaves the project
alone. `[SwiftPods] Prepare`, before compiling, runs `:before_compile` scripts;
`[SwiftPods] Finish`, after the target's other phases, runs `:after_compile` and
`:any` scripts. Both run on every build, in declaration order. Input and output
files declare what the scripts read and write, for Xcode's script sandbox and
build order; input and output file lists are read when installing.
A list may be outside the Podfile directory; changing any list makes the build
stop until the next install, like a Podfile change.

## Frameworks embedded in an app

Xcode embeds the dynamic frameworks of a package only into the target that
links them. A framework target that an app embeds, as Unity's `Unity-iPhone`
embeds `UnityFramework`, therefore links them while the app lacks them, and the
app fails at launch. Every target that embeds a framework target of the Podfile
gets a `[SwiftPods] Finish` phase, whether the Podfile declares it or not. After
Xcode's own embedding, the phase copies into the app the dynamic frameworks that
the embedded frameworks link and Xcode left out, without headers and modules,
and signs them. Static SDKs stay in the framework. See [Unity](Unity.md).

## Not supported

`pod`, `use_frameworks!`, `use_modular_headers!`,
`inhibit_all_warnings!`, `workspace`, `install!`, `plugin` and install hooks
(`pre_install`, `post_install`, `pre_integrate`, `post_integrate`) fail with an
error that names a replacement. Per-configuration linking is not supported
because Xcode cannot link a package product in some configurations only.
