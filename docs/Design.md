# SwiftPods design

This document replaces the 0.1 specification and every earlier architecture
decision. Where an older document disagrees, this one wins.

## Nested binary resources

A binary may explicitly select a `.bundle` inside one of its selected
`.xcframework` directories. The framework and the standalone resource have
different generated destinations: the latter is copied under `Resources/` for
embedding in the app. Permit this only within the same binary selection, not
between declarations. Framework/framework and resource/resource overlap,
duplicate sources and colliding output names remain errors. Selected resources
are disjoint, so no source can be copied more than twice through this exception.

## ADR-010: product thesis

SwiftPods is a declarative dependency manifest for Xcode projects, built on
Swift Package Manager. A `Podfile` describes which targets use which Swift
packages, prebuilt binary SDKs, build settings and script phases. SwiftPods
generates the dependency graph and connects it to stable Xcode target products.

- **No CocoaPods compatibility.** Pods, podspecs, spec repositories, the
  CocoaPods resolver, `Pods.xcodeproj`, `Podfile.lock` and install hooks are
  removed. CocoaPods trunk becomes read-only in December 2026; new SDK versions
  arrive as Swift packages or binary archives.
- **No Ruby.** The `Podfile` keeps the familiar Podfile syntax, but SwiftPods
  parses it as data and never executes it. Variables, methods, conditionals and
  `require` are rejected; `include` and `group` replace them.
- **Xcode and SwiftPM decide.** Package versions are resolved by Xcode and
  recorded in its `Package.resolved`. SwiftPods reads concrete deployment settings when generating package platforms.
- **Explicit over silent.** A declaration SwiftPods cannot honour is an error
  with its file, line and a fix, never a no-op.

ADR-001 to ADR-009 of the 0.1 specification are withdrawn.

## ADR-011: package catalog

A Podfile can name a package instead of spelling out its repository:
`spm 'Datadog', '~> 3.15'`. Names are looked up in catalogs: Git repositories
with one `<Name>.podfile` per package under `Packages/`, holding only the
repository and default products. Subfolders may group entries; names are unique
across a catalog. Versions stay in the Podfile, because Swift Package Manager
reads them from the package's tags; a package is registered once, not per release.

- `source 'url'` declares catalogs, in lookup order. Without any, SwiftPods uses
  the public catalog `swiftpods-org/swiftpods-catalog`; declared sources replace it unless
  it is listed too, as in CocoaPods.
- Catalogs are cached as bare Git repositories, one per origin, and entries are
  read directly from committed blobs. No checkout means hooks, smudge filters,
  untracked files and working-tree symlinks cannot change an entry. Git runs with
  the user's own configuration, credentials and SSH settings. An explicit
  `source …, revision:` uses a complete 40- or 64-character commit object ID;
  an existing `SwiftPods.lock` pins an unpinned catalog during ordinary installs;
  `install --update-sources` explicitly refreshes it and writes the reviewed result.
- A catalog-backed lookup writes `SwiftPods.lock`: the exact commit of every
  catalog consulted (preserving source precedence) and SHA-256 of every raw
  entry used. Ordinary install and `check` read it before catalog resolution and
  keep existing revisions; `--update-sources` explicitly resolves newer metadata
  without using the current lock. Check leaves it unchanged, and install updates it.
  Keeping the file in version control
  is optional; do it when clean checkouts must reproduce the same metadata.
  Deployment requires the matching file to be present (not necessarily committed),
  requires complete evidence, rejects entry drift and never writes the lock. A Podfile
  with only ordinary explicit packages and binaries does not create or require
  this lock. `Package.resolved` remains its only dependency lock.
- An entry may also list releases of a prebuilt SDK, each an archive URL with
  its SHA-256, plus how to link it. A Podfile then writes
  `binary 'HyprMX', '6.4.2'`. One name can have both a package and binary
  releases, when only older versions are archives. The binary cache keeps one
  entry per SHA-256 in a versioned subdirectory; layouts of older releases stay in
  theirs, so the first install with a new layout must run online.
- The public catalog accepts entries by reviewed pull request, checked by
  `swiftpods catalog lint`. Whoever controls a catalog controls where names
  point, so redirects are reviewed like new entries.

## ADR-012: threat model

SwiftPods trusts the machine it runs on and the user who runs it. What comes from
elsewhere is not trusted:

- A binary archive must match the Podfile's SHA-256 before it is used, and is
  unpacked only inside its cache entry: absolute paths, `..`, links pointing
  outside, writing through a link, special files and encrypted entries are
  rejected. A remote repository tree for an override is checked the same way.
- Catalog revisions and override commits are full commit IDs, recorded with
  content digests in `SwiftPods.lock`.
- The Podfile is parsed as data and never executed.

SwiftPods does not defend against another process of the same user changing
files while it runs: such a process can already edit the Podfile or the generated
build scripts. Earlier releases did (descriptor-anchored paths, ctime, ACL and
extended-attribute snapshots, a crash-recovery journal, a sandboxed archive
worker, work budgets, DNS pinning). That code was most of the tool, caused most of
its bugs, and rejected legitimate setups such as internal Git servers and
`~/.ssh/config`; it was removed.

## ADR-013: pinned local package overrides

`spm '<Git URL>', revision: '<full commit ID>', override: true` installs a local
SwiftPM package in `SwiftPods/Overrides/<identity>`. The directory name gives
Xcode the identity of the remote package it replaces throughout that project's
graph. Declare `products:` to link from a target. An override without
products contributes only a local dependency in the generated manifest. Xcode resolves the remaining
graph and omits the local identity from `Package.resolved`.

- The override requires an exact 40- or 64-character commit ID and a supported
  HTTPS or SSH URL. SwiftPods reads the complete tree through its bare Git
  cache. It preserves regular file bytes and the executable bit and
  accepts relative links that resolve inside the managed tree.
- `submodules: true` on an override permits one level of gitlinks. Each must
  have a corresponding path and absolute HTTPS or SSH URL in the committed
  `.gitmodules`. The gitlink selects the exact child commit. Nested gitlinks are
  rejected.
- SwiftPods stages the complete override directory with the other generated
  files. `SwiftPods.lock` records the origin, commit, submodule option and
  SHA-256 of the materialized tree, including any tracked paths in `.swiftpm`
  and `.build`. The lock lists those paths, so other entries Xcode creates in
  those directories do not change the digest.
- Ordinary install creates or restores the tree. `--offline` can restore it
  from the warmed bare cache, which retains each used revision across fetches.
  Deployment requires the matching lock and
  materialized tree, verifies the digest and leaves the override payload
  untouched. It still asks Xcode to validate the remaining frozen graph.

## ADR-014: stable target products

Keep two product edges per integrated native target, even when either is empty.
Link one library and schedule the other through a build-only product reference.
Generate a separate package for each native target. SwiftPM has a single
deployment floor per platform in a manifest, so even targets in the same
project cannot safely share one. Disambiguate packages and modules across
the whole Podfile, including projects opened together in a workspace.
Keep the binary package folder reference stable across the first and last SDK
to retain the Xcode 26.2 dependency-group workaround. Prefer the compiler
settings Xcode imparts to a linked consumer. Use Prepare's module bridge
where Xcode omits them, notably static archives and build-only edges. This addresses
the Clang visibility regression of the original aggregate package (2759654,
reverted for Swift products in dfd07e6).

## Supported scenarios

1. Declare remote and local Swift packages and the products each target links.
2. Declare prebuilt `.xcframework` SDKs by URL and SHA-256 (or local path);
   SwiftPods turns them into a generated local Swift package. Their resource
   bundles are copied into the app bundle, where those SDKs look for them.
3. Share declarations between projects (`include`) and targets (`group`, target
   nesting, `abstract_target`).
4. Declare build settings and script phases per target.
5. Reproduce the integration in CI: `install --deployment` requires a matching
   `Package.resolved` for remote dependencies, including those of local
   packages. Catalog entries and package overrides also require a matching `SwiftPods.lock`. The command verifies
   contents, not whether either file is committed; version-control them only
   when a clean checkout must be reproducible. Xcode then
   validates the complete transitive graph with automatic resolution and
   package updates disabled; changing `Package.resolved` is an error.
6. Migrate: `deintegrate --cocoapods` removes a CocoaPods or SwiftPods 0.1
   integration without CocoaPods or Ruby, and `install --adopt` takes over package
   references another tool added.

Not goals: dependency resolution of its own, a package registry, generating
targets for user code, per-configuration linking (Xcode cannot express it).

## Architecture

```
Podfile ─► Manifest (parse, include, evaluate) ─► Plan ─► Apply
                                                   ▲        │
                    Xcode project (read) ──────────┘        ├─ SwiftPods/ (staged, swapped atomically)
                    binary archives (fetch, verify, cache)  └─ project.pbxproj (atomic write only for an integration change)
```

| Module | Responsibility |
| --- | --- |
| `SwiftPodsManifest` | Podfile syntax, `include`, groups, inheritance, requirements. Pure; no IO except reading included files through an injected reader. |
| `SwiftPodsXcode` | Reading and writing `project.pbxproj`, typed values, deterministic object identifiers. |
| `SwiftPodsKit` | Integration plan, binary packages, `Package.resolved` and `SwiftPods.lock` checks, Xcode invocations. |
| `swiftpods` | Command line. |

**Ownership without a receipt.** SwiftPods derives identifiers from package
locations, paths, target object identifiers and phase names. Install recognizes
older name-derived identifiers too. An existing container, its build file and
the two runners can keep their IDs when still attached to the same target.
New references use the target ID. Reinstalling from a fresh checkout needs no
receipt or generated folder.

**Migration.** The first install removes SwiftPods' former direct SDK links,
build dependencies and package references. It preserves unrelated user objects
and retains products and packages needed by user-owned references, for example
a Copy Files phase. It reports retained packages. Independently added references
to the same package still require explicit `--adopt`. A retained user requirement
must be compatible with the Podfile for Xcode to resolve both.

**Package layout.** Each integrated target has its own manifest at
`SwiftPods/SwiftPodsDependencies/SwiftPodsDependencies-<suffix>/Package.swift`,
even when it is the only target. Adding another target with a distinct name
keeps the existing package path and Xcode references stable. The package name
matches the folder name. The suffix comes from the linked module. Products of targets
with the same name are qualified by project. The generator allocates module
names across the entire Podfile and disambiguates names that sanitize to the
same identifier, including across Xcode projects in a workspace.

Each wrapper declares only its target's local and remote dependencies, overrides
and products. Relative paths start at its own manifest. Each platform has a
single minimum per SwiftPM package. Compute the wrapper minimum across that
target's configurations using concrete target and project settings, with the
Podfile platform as fallback. Read literal `#include` and `#include?` paths
relative to the including xcconfig, following nested files in place. The last
assignment wins. Skip cycles and previously generated SwiftPods settings.
The shared binary package keeps the lowest deployment target for each platform.
Conditional assignments, variable expansion and command-line overrides cannot
be evaluated during offline installation.

**Base configurations.** Keep an existing direct include of the generated
target settings. Otherwise compose the user's xcconfig and the target settings
with two relative includes under `Settings/<project>/BaseConfigurations/`.
The generated path records the configuration ID and the original file ID, or
the synchronized folder ID and relative path. A duplicated configuration or
target can still reference the old path. Recover its original base from that
path and generate a separate file for the new configuration. This also works
after a fresh checkout. The user file stays intact.

If Xcode no longer has the original reference, warn and continue without that
base on install or deintegration. If only the file is absent, warn and keep
the mandatory `#include`. Xcode then reports the missing file when building
that configuration. Deintegration
restores any remaining original reference. An unreadable file, an ambiguous
location or a broken existing SwiftPods include produces a diagnostic before
writing the project.

If a missing required file could supply the deployment target, first recover
the version from the generated manifest for the same target and platform.
Otherwise use the remaining settings or the Podfile. Raise that provisional
value to the minimum required by the target's direct local package products,
including pinned overrides and compile-only products. Run `swift package
dump-package` once per relevant local package with temporary scratch storage.
This does not fetch remote dependencies. Warn if the local manifest cannot be
read or a fresh install has no previous value for remote packages. A missing
optional include or an explicit higher-priority setting skips recovery.
The next install with the file present uses the actual setting again.

**Resolution.** Catalogs and override exports keep their `SwiftPods.lock`
contract. Xcode resolves the graph in each project's own workspace. An
external `.xcworkspace` has separate pins. SwiftPods verifies declared remote
pins even when the resolver succeeds without producing a file. Ordinary
`install --resolve` keeps compatible pins. The `update` command refreshes
unpinned catalogs and unlocks direct ranges and branches in the input to
Xcode's resolver. Exact versions, revisions and unrelated pins remain in the
input. Xcode may change transitive pins when required. An isolated checkout
directory prevents stale `SourcePackages/workspace-state.json` from reusing
the old selection. A failed resolution restores the original file.

**Stable links.** `SwiftPods-<Target>` links the target's selected SDK products
and binaries. `SwiftPodsCompileOnly-<Target>` is a `PBXTargetDependency` with
a package `productRef`. It schedules only the `link: false` products. Putting
that second library in `packageProductDependencies` would archive SDK objects
in native static libraries even without a Frameworks entry. A nonempty container
has a Swift source with a module-scoped marker type. An empty container uses
a system library with an empty module map. This produces no object file.
Xcode expects a missing `.o` for an ordinary target containing only headers.

**Module visibility.** The 0.3.0 aggregate exposed some Swift imports while
Objective-C and Objective-C++ lost transitive module maps and Swift-generated
headers. Even the direct links in 0.3.2 needed a workaround for static libraries.
For ordinary linked applications, extensions and frameworks, Xcode supplies
the transitive compiler arguments. The generated xcconfig adds the current
`$(OBJROOT)/GeneratedModuleMaps$(EFFECTIVE_PLATFORM_NAME)` to the header search
path for direct Swift header imports. These targets avoid XCBuildData entirely.

Only native static libraries with Swift package products and consumers of
`link: false` use the bridge. Prepare publishes a target-scoped external
module map and Clang response file. Xcode's current `DependencyStaticMetadataFileList`
and `DependencyMetadataFileList` select the actual transitive module closure,
including products whose names differ from their modules. Generated maps supply
Swift Objective-C interfaces and default Clang maps; package target PIF records
locate explicit source module maps and their public include paths. Prepare reads
the current build description selected by Xcode's `prior-build-descriptions.txt`,
including its compiler arguments and response-file attachments. Only source maps
and include roots used by that description are accepted from PIF, and generated
maps must belong to its outputs. This excludes cached records from other checkout
roots even when their module names and module-map contents match. Header/umbrella
declarations in generated maps supply the remaining public include directories.
Old maps outside the current closure are excluded. Prepare compares the output
bytes before writing to preserve incremental builds. Metadata is mapped per
file without an aggregate byte limit. Xcode's internal build description and
PIF formats remain a compatibility dependency for these targets.
Conflicting source-map candidates fail
explicitly rather than choosing a cached version. The host helper is generated
Swift source compiled by the selected Xcode in the target's temporary directory;
only its declared map and response outputs go into DerivedSources. Script
sandboxing remains enabled. Recursive script inputs allow read access to
the declared module-map and XCBuildData directories.

Framework and Swift module searches use the shared package products
at `$(BUILD_DIR)/$(CONFIGURATION)$(EFFECTIVE_PLATFORM_NAME)` and its
`PackageFrameworks` directory. Static plugins may override
`CONFIGURATION_BUILD_DIR`, so their `BUILT_PRODUCTS_DIR` is insufficient during
archive. Generated search paths retain inherited values and quote each path.
Archive's live XCBuildData remains the source of truth even when PIF records
reside in the shared intermediates directory above `ArchiveIntermediates`.
Both caches are filtered against that live description, including when a stale
archive-local cache exists. Prepare declares the shared PIF cache separately for
script sandboxing; its path follows `OBJROOT`, including custom intermediates
locations, rather than assuming the default DerivedData directory.

**Xcode package discovery.** Both generated directories have stable
`PBXFileReference` entries. Xcode 26.2 could crash on a shrinking graph with
`XCLocalSwiftPackageReference` (0154421), or when a transitive binary package
had no explicit folder reference (beaf63a). `SwiftPodsBinaries` remains a valid
empty package after the last binary goes away. Its artifacts and the dependency
on it disappear from the generated graph.

**Build phases.** `[SwiftPods] Prepare` checks `Podfile.sha256` before compiling.
The two runners execute declared scripts and `[SwiftPods] Finish` copies selected
binary resources. Xcode embeds dynamic package products in the application.
An app embedding an integrated framework target also gets Finish, even if the
Podfile omits the app. It walks the linked frameworks and copies any missing
dynamic dependencies from the build products. Finish declares its embedding
record, the executable, the embedded products and the dynamic XCFrameworks
supplied by the embedded targets. The latter exclude frameworks already
supplied by the host. A recursive input containing an output causes a build
cycle, so in this case Finish enumerates the bundles individually. It stages
and signs bundles in the target temporary directory, then moves each complete
bundle into its declared output. This keeps rsync and codesign temporary files
inside the script sandbox. Dependencies visible only at runtime or in an
opaque remote package may require a separate native embedding rule in Xcode.
Application settings include the platform's bundle-relative Frameworks runtime
search path, so removing a CocoaPods base configuration cannot leave embedded
dynamic frameworks reachable only through a build-machine path.

### Generated package example

For a target `Game` using DequeModule, a local Networking library and the
binary Ads, the following excerpt shows both stable products. The installer
also writes their sources and the empty system library's `module.modulemap`.

```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SwiftPodsDependencies-Game",
    platforms: [.iOS("15.4")],
    products: [
        .library(name: "SwiftPods-Game", targets: ["SwiftPods_Game"]),
        .library(name: "SwiftPodsCompileOnly-Game", targets: ["SwiftPodsCompileOnly_Game"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-collections.git", exact: "1.2.0"),
        .package(path: "../../../Modules/Networking"),
        .package(path: "../../SwiftPodsBinaries"),
    ],
    targets: [
        .target(
            name: "SwiftPods_Game",
            dependencies: [
                .product(name: "DequeModule", package: "swift-collections"),
                .product(name: "Networking", package: "networking"),
                .product(name: "Ads", package: "SwiftPodsBinaries"),
            ],
            path: "Sources/SwiftPods_Game"
        ),
        .systemLibrary(name: "SwiftPodsCompileOnly_Game", path: "Sources/SwiftPodsCompileOnly_Game"),
    ]
)
```

### Installation and rollback

**Binary packaging.** SDK archives are used as published, except that
SwiftPods normalizes, in its own copy, the iOS framework slices Xcode would embed
incorrectly (versioned bundles, single-architecture universal static libraries,
missing `Info.plist`), and reports each repair. A signed XCFramework is left
unmodified, since Xcode verifies its signature; the note names the repair it
needed. Finder AppleDouble entries (`__MACOSX` and `._*`) are not unpacked.

**Transactions.** Generated folders are rendered into a staging directory inside
`SwiftPods/` and swapped into place by rename. Project files are written
atomically after them, followed by `SwiftPods.lock`. A failed command attempts to
restore what it replaced. If any restore fails, the error identifies the failed
paths and any staging directory with generated backups. A later install can
regenerate the output and leaves staging directories that still contain backups
available for recovery.

SIGINT, SIGTERM and SIGHUP fail the command the same way. SwiftPods passes the
signal to the process group of the tool it is running and stops any processes
remaining in that group before rolling back. A relay in the foreground group
reports SIGINT and SIGHUP received by that group, including a Ctrl-C. SwiftPods
ends by the received signal if it interrupted the operation before the final
transaction check. Past that check, the command reports the committed result.
A calling script receives SwiftPods' termination status.
Another signal, such as SIGKILL, or a crash can still leave a change half applied.

## Process rules

- A new decision is a short ADR here, reviewed before code, checked against the
  ones above.
- Changes are small and single-purpose.
- Acceptance is the real-project corpus (Murka games, Mengine) plus unit tests,
  not suite counts.
- Published versions are immutable; every build that ships gets a new version.
