# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Låda (`Lada`) is a native macOS SwiftUI app for managing Apple's official
[`container`](https://github.com/apple/container) runtime (v1.5.0+, tested on 1.7.1): containers, images, Docker Hub
library, Compose stacks (a stack builder), Dockerfile studio with linter and builds, networks, volumes, machines,
registries, an in-container file browser, a PTY terminal and a menu-bar popover.

## Commands

```sh
swift build
swift run Lada
swift test                 # LadaTests: Lada/Tests/{UnitTests,IntegrationTests,UIAutomationTests}
```

Also buildable from `Lada.xcodeproj`. Requires macOS 15+ and Swift 6 / Xcode 16+ (live containers
need macOS 26+ on Apple silicon and the `container` CLI in `/usr/local/bin` or
`/opt/homebrew/bin`). Without the CLI, the app's Mock Sandbox mode uses
`MockContainerRuntimeService`.

`Scripts/package-app.sh` builds a release `Lada.app`, a `.dmg` and a distribution zip in `build/`
(gitignored), and notarizes and staples them with `xcrun notarytool` (keychain profile from
`LADA_NOTARY_PROFILE`, default `LadaNotary`). With `LADA_USB_PROFILE=<profile>` it also runs `Scripts/sign-usb.sh`, which
checks a Developer ID provisioning profile against the app and signs with the Claim USB Accessory
entitlement (USB passthrough); the profile file itself never goes in the repo. Artifact names take the version from
`Lada/Resources/Info.plist`, so bump `CFBundleShortVersionString` (and `MARKETING_VERSION` in the
Xcode project) for a release. `Scripts/generate-app-icon.swift` regenerates `AppIcon.icns`.

## Architecture (`Lada/`)

- `App/`: `LadaApp` (@main, MenuBarExtra, shortcuts), `AppDelegate`, `AppState` (@MainActor
  coordinator, adaptive polling), `MainWindowView` (NavigationSplitView shell).
- `Runtime/`: `ContainerRuntimeService` protocol with live `ContainerCLIClient` and
  `MockContainerRuntimeService`; `CommandRunner` (actor, non-shell `Process`, streaming,
  cancellation); `OutputParsers/ContainerOutputParser`; discovery, health and capability services;
  `DockerHubService`.
- `Core/`: `Models/` (typed models and deterministic CLI argument builders), `Errors/LadaError`,
  `Utilities/` (Compose and Dockerfile parsers, port prober, `SecretRedactor`,
  `StructuredLogger`, `KeychainService`, validators), `Configuration/AppPreferences`.
- `Features/<Area>/`: one SwiftUI view module per sidebar section.
- `Shared/`: `NordicTheme` design system, custom vector icons, reusable components,
  accessibility identifiers.

## Rules

- **Never invoke a shell.** All CLI calls go through `CommandRunner` with an argument array built
  by the typed argument builders; validate names, CIDRs, MACs and ports with `ValidationUtils`.
- **Exception: Virtual Machines** (`Runtime/VirtualMachines/`, `Features/VirtualMachines/`) use
  Apple's Virtualization framework in-process instead of the `container` CLI: `VirtualMachineService`
  with `LiveVirtualMachineService` (`VZVirtualMachine` on the main actor; NAT, a Låda private vmnet network or none) and
  `MockVirtualMachineService` (used whenever the mock runtime is injected). VMs run while Låda runs;
  `AppDelegate` asks Save & Quit / Stop & Quit. Bundles live in
  `~/Library/Application Support/Lada/VirtualMachines/<UUID>.ladavm/`. The app needs the
  `com.apple.security.virtualization` entitlement: run `Scripts/sign-debug.sh` after `swift build`
  (it ad-hoc signs `.build/debug/Lada`) before starting VMs from a debug build. Test the pure parts
  (`VMConfig`, bundle scan, `VMConfigurationBuilder`, the mock); never boot VMs or download restore
  images in tests. Quick Install (`Runtime/VirtualMachines/QuickInstall/`): values that reach a
  generated autoinstall/kickstart file are validated against strict patterns and refused, never
  escaped; the password exists only until `QuickInstallPlanner` hashes it (`SHA512Crypt`), and the
  seed volume (`VMBundle.quickInstallSeedURL`, 0600) is deleted on finish, delete and duplicate.
  The install counts as finished only when the installer's last step wrote its marker to the
  status disk (`QuickInstallStatusDisk`, `VMBundle.quickInstallStatusURL`). A finish writes the
  settings first; a seed or status disk it then can't delete is a leftover, retried at every scan
  of a VM that isn't busy and at every start (`removeQuickInstallLeftovers`, judged from the
  settings on disk, never the scan's copy: `createBundle` writes seed=true before the seed
  exists), with a warning that is worked out afresh each scan. A damaged bundle's seed is only
  reported, in its damage reason (`damagedBundleSeedWarning`), never deleted; Delete deletes the
  seed in place, then trashes the folder (`trashBundle`; a seed it can't delete is tried again in
  the Trash, and one still there is a `VMDeletedWithLeftover` warning, not a failed delete).
  VM stats and SSH (`Runtime/VirtualMachines/Stats/`, `Guest/`, `App/VMTelemetry`): Mac-side
  numbers come from libproc on each VM's `com.apple.Virtualization.VirtualMachine` process
  (`VMProcessMap` pairs processes with VMs; ambiguous ones stay unmatched); guest access goes
  through `/usr/bin/ssh`/`scp` argument arrays from `VMSSHCommand` (Låda's key only, BatchMode,
  per-VM `HostKeyAlias` in Låda's own known_hosts); the remote command line is only
  `/bin/sh -s` and the real command goes in on stdin, POSIX-quoted with `ShellWords.join`, so the
  user's login shell (fish, csh) never parses it. Guest output is capped (`maxOutputBytes`, the
  process is killed past it) and every guest number is parsed with overflow checks (never `+`/`*`
  on guest values). One shared connection per VM (`ControlMaster`, sockets in
  `Application Support/Lada/SSH/c`, 0700) closes when the VM stops; sampling runs only while a VM
  view is on screen (a view's `.task { await telemetry.watch() }`), and VMs pair with processes by
  the service's `startedAt` (kept by `merge`). `CommandRunner` (`execute` and `stream`) reads its pipes only
  with read(2) on non-blocking descriptors (`StreamAccumulator.readChunk`/`finish`; never
  `availableData` or `readDataToEndOfFile`): after exit it takes what is left without waiting (an
  ssh master may still hold the pipe) and closes it once, under the stream's read lock. Past the
  output cap a stream stops reading at once and the command gets SIGTERM, then SIGKILL after 1 s.
  Tests use `MockVMProcessReader` and `MockVMGuestShell`; never connect to a real guest in tests.
  USB device passthrough (`Runtime/VirtualMachines/USBAccessories/`, macOS 27): `USBAccessorySource`
  (`LiveUSBAccessorySource` on AccessoryAccess, only after `USBAccessoryEntitlement` finds the
  restricted entitlement, which is never in `Lada.entitlements`; `MockUSBAccessorySource` in tests)
  lists devices the user allowed in the Accessory Access menu; `VMUSBDeviceRules` (one VM per
  device, running VMs only) and `VMUSBDeviceMenu` feed the USB menu; never touch a real device in tests.
- **Exception: Terminal scripts.** For commands that need an administrator
  (`container system dns create|delete`), `PrivilegedCommandScript` writes a `sudo` `.command`
  script (mode 0700, in a private 0700 temp folder) and `AppState.privilegedScriptLauncher` hands
  it to Terminal.app with `NSWorkspace.open`; Terminal runs it and the user types their password
  there. Låda never executes the script, runs `sudo` or sees the password; it polls
  `container system dns list` for the result and then deletes the folder. "Open in Terminal"
  (`ExternalTerminalScript`) uses the same hand-off without `sudo`. Script words are quoted with
  `ShellWords.join`/`ExternalTerminalScript.quote`, and user values (DNS names) are validated
  before a script is built.
- Every new runtime operation needs both a live (`ContainerCLIClient`) and mock implementation,
  plus parser tests against real `container` output.
- Pass anything that may contain credentials through `SecretRedactor` before logging or showing
  it as a CLI preview; store registry credentials only in the Keychain.
- Keep upstream compatibility notes (README "Upstream Runtime Compatibility") in sync when
  targeting a new `container` version.
- New UI controls get an identifier in `AccessibilityIdentifiers` for the UI automation tests.
- Never pass `-i` to a detached `container run -d`: Låda has no terminal, and 1.6.1 fails with
  "Operation not supported by device". Detached shell images get `-t` only.
- Show measured or reported values only: no invented defaults, estimates or seed data.
- Only window roots (main window, sheets, the menu-bar popover) call `nordicPageBackground()`; the
  backdrop is translucent, so a section that adds its own copy turns the window opaque again.
- Bump the version before every commit: `Scripts/bump-version.sh minor` (features) or `patch`
  (fixes), after writing the CHANGELOG entries under Unreleased. `AppVersionTests` checks that
  Info.plist, the Xcode project and `AppVersion.swift` agree. Don't tag or publish releases.
- Machines expose `stats`, `exec` and `copy` only through their `containerId` (from `machine
  inspect`), not the machine name; reuse the container Files/Terminal views via
  `FileBrowserTarget` / `TerminalTarget`.
- New create sheets use `NordicSheet` with `NordicFormField`s, a plain-words `problem` and
  `NordicCommandPreview` (VM sheets run no command, so they end with a summary instead).
- `Lada.xcodeproj` syncs the whole `Lada/` folder into the app target: add every new file under
  `Lada/Tests/` to the target's `membershipExceptions` in `project.pbxproj`, or the Xcode build fails.

## Opt-in live checks

These need the real runtime and are skipped by default:

```sh
LADA_LIVE_CONTAINER=<running-id> swift test --filter LiveFileOperationsTests   # Files tab via container copy
LADA_LIVE_PRESETS=all swift test --filter LiveImageLibraryPresetTests        # every Image Library preset starts
LADA_SNAPSHOT_DIR=/tmp/lada-shots swift test --filter ViewSnapshotTests      # PNGs of every section, light + dark
LADA_SNAPSHOT_DIR=/tmp/lada-shots swift test --filter testReadmeScreenshots  # README images (copy the -dark PNGs to docs/screenshots/)
```

## App standards

This repo follows the app standards in `~/Desktop/code/tools/standards/STANDARDS.md` (rule IDs,
severities; decisions and waivers in `.claude-standards`). `claude-check --repo .` checks it.
Lint with `swiftlint lint` (`brew install swiftlint`): errors must be fixed, warnings are listed.
