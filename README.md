# Hakchi Console Hub

This is a work-in-progress Apple Silicon macOS app for managing classic mini-consoles & libraries, built with Swift and SwiftUI. This project continues [Swift Hakchi2](https://github.com/mattackerman808/swift-hakchi2), a native macOS rewrite inspired by [Hakchi2 CE](https://github.com/TeamShinkansen/Hakchi2-CE).

Hakchi Console Hub is a GitHub fork of Swift Hakchi2. Hakchi2 CE is a community fork of [ClusterM's original Hakchi2](https://github.com/ClusterM/hakchi2). These are separate GitHub fork networks, and we credit both the original project and the projects that continued its work.

> **Development preview — use at your own risk:** An originally unmodified US SNES Classic was prepared and games were added during supervised development. This preview includes newer setup and recovery tools, but the complete first-time app workflow has not yet been independently verified on a fresh console. Keep backups in a safe place and review the limitations below before making changes.

> **SNES game regions:** Many US SNES games work with the console's built-in emulator, although individual games can still have problems. Games from other regions are experimental and may not start or play correctly. Compatibility support is still being developed.

## What is new in 0.2.7

- [Set up a Genesis or Mega Drive Mini](docs/QUICK-START.md#sega-genesis-and-mega-drive-mini). Version 0.2.7 recognizes the storage layout found on an unmodified first-generation Genesis Mini. Choose **Console data**, **Startup software** or **Both**. Each copy gets its own folder and can be checked offline.
- **Sync to USB Drive** builds a separate menu from selected Sega games, including Cheat Code copies. You can try it in a Mac folder first. Playing that menu requires a Mini already prepared for Hakchi USB games. This preview does not install Sega startup software or copy games to the Mini’s internal storage.
- The US SNES Classic setup guide can prepare an optional Hakchi player for games that have trouble with the built-in player. You can choose it in Sync Library. Regular games and Cheat Code copies still use the game choices you review before syncing.
- The updated player checks saves faster in local tests. It can finish a first save from a complete recovery copy. If a later save reached the console but its confirmation was interrupted, the player can verify both copies and finish that step. Conflicting files stay untouched. Progress is stored separately from the built-in player, and console suspend points are unavailable for games using this player.
- On one US SNES Classic, the earlier player showed a C7 error on RESET in NBA Jam – Tournament Edition. With version 18 running temporarily, RESET returned to the menu in NBA Jam and Super Bases Loaded 2. A team edit in Super Bases Loaded 2 survived a full power-off and USB disconnect. After installing version 18 permanently, the same edit appeared in the game. RESET returned to the menu without C7, and the Mac verified the new save and its recovery copy. Saving a completed NBA Jam match still needs testing. See [saving progress](docs/QUICK-START.md#use-the-optional-snes-player).

## Earlier improvements in 0.2.5

- Check the integrity of an existing full SNES console-data backup on your Mac without changing a console. This does not enable full-data restoration or verify the backup's origin.
- Start reviewing a games-and-folders backup for the connected SNES or a replacement from the same restore button. Replacement-console transfers remain experimental and have not been verified between two physical consoles.
- Improve checks for NES sync journals when the backup directory has not been created yet.

## Earlier improvements in 0.2.4

- Clearer SNES sync steps, with a more visible progress indicator and simpler explanations of backups, restarting and cleanup.
- Cheat-code improvements, including a separate editable copy for supported included SNES games and refreshed NES cheat-code artwork.
- An experimental faster SNES file check ran from memory on one console, but folder navigation still felt slow. It is not installed automatically; further work is needed.
- You can copy a verified full SNES data snapshot to another location and review supported same-console saved-game transfers. These additions have been tested locally; console-data restoration and physical save-transfer testing are not yet complete.
- SNES sync can keep the previous menu copy for later cleanup when an after-sync backup is skipped.
- NES recovery and sync no longer rely on a developer’s Mac account or a single preselected console. The revised paths have local tests but have not been independently verified on additional consoles.

## Supported consoles and status

| Console | Current status |
| --- | --- |
| NES Classic (USA) | Library management and selected sync, backup and recovery paths are available for compatible prepared consoles. The portable paths have not been verified on a second physical NES; first-time setup is not validated. |
| SNES Classic (USA) | A stock console was prepared during supervised development; added games, folders, artwork and native sync worked on that console. The app includes guided setup, backup and recovery steps, but the complete first-time and replacement-console workflows have not been verified end to end on separate stock hardware. |
| Famicom Mini, Super Famicom Mini, European models | Library and console choices exist, but hardware operations are not generally verified. |
| Sega Genesis / Mega Drive Mini | Experimental first-generation support. Organize games or prepare a USB game menu for a Mini with Hakchi. Console data and startup software were backed up and verified separately on one unmodified Genesis Mini. USB gameplay still needs testing. |

For some SNES games flagged for region, cartridge or compatibility review, you can choose to try syncing them using the console's built-in emulator. They may not run correctly or save progress. This preview also offers the optional Snes9x player for eligible games. The [experimental console-launcher source and host tests](tools/snes-compatibility-launch/experimental-console/README.md) are available for contributors. No per-game compatibility is guaranteed. A game's region and a console's region are separate: the status table describes consoles, while the note above describes game files.

Consoles of the same model generally follow the same basic process, but the app still needs to recognize the connected device and its current software and backup. Regional models, software changes and previously modified consoles can require different handling. The testing above describes what has actually been exercised so far; it is not a separate procedure invented for each individual console.

## Features

- Import game files into a local library, edit metadata and artwork, and organize console menus into folders.
- Review supported NES and SNES sync operations, space requirements, duplicates and backups before applying changes to a recognized, prepared console.
- Search for game metadata and artwork using supported providers.
- Manage cheat codes and create a separate patched game copy where supported. Cheat availability and patching vary by platform and game.
- Review available console restore options. Their availability depends on the console, its setup and verified recovery files.
- Copy and verify a library backup to another folder or drive, including added game files and saved data captured in that backup. Review the experimental replacement-console options separately; copying a backup does not itself restore a console.
- Choose simpler instructions or show more detail, check for app updates, and export diagnostic logs for troubleshooting.

Firmware installation, memboot, and some recovery and module operations are disabled or limited in this preview. Third-party downloaded cheat-code catalogs are not bundled in this source snapshot; users can supply their own catalog where supported. The app does not include personal game files, console backups, or save data. Obtain your own games and keep your own backups.

## Current limitations

- **First-time setup:** SNES setup steps are available for review, but the full app-led process still needs end-to-end testing on another stock console. A startup backup is not necessarily original stock software if the console was previously modified. First-time NES setup has not been validated.
- **Backups and recovery:** A verified library backup or full SNES data snapshot can be copied to another location. A full data-snapshot restore and factory reset are not implemented. Restoring games and progress to a replacement SNES is experimental and has not been verified between two physical consoles; not all save layouts are supported. Startup-software recovery is separate from library and save restoration. Preserve each console's own recovery files.
- **NES operations:** The app identifies the connected console for new operations instead of requiring a particular device. The revised paths have been tested locally but not on a second physical NES. Older unfinished operations that do not identify their console require a separate review; if evidence is incomplete, they remain preserved for manual inspection. Previously completed full-library and trial records can be reviewed when their matching console transaction and both menu copies still exist. Trial records do not become ordinary library history after review. Records missing that evidence remain unbound and are not automatically used for cleanup or historical restoration. Keep those records and backups; do not assume they belong to the currently connected console. Resolve an unfinished update using one app instance; its journal checks do not coordinate separate app processes. Workspace folders containing symbolic links or on filesystems that cannot synchronize directories may be refused. First-time firmware setup has not been validated on an unmodified NES.
- **Firmware recovery:** Keep using the same Mac and macOS account until an operation is completely resolved; another account or Mac will not see its unfinished recovery records. Choose a startup backup captured from the same console: backups are not signed, so the app cannot independently prove their origin. The NES legacy startup recovery path currently accepts only one known custom image and a known stock image; a different custom image is refused. Review the exact device and files before proceeding.
- **Other console models:** The two Sega copies cover the console data and startup partition. Even together they are only part of the console. Restoring a Sega backup, preparing an unmodified Sega for games and direct internal sync still need work. Famicom, Super Famicom and European hardware operations need further verification.
- **Additional emulators:** The SNES preview supports a specific Hakchi player and core. Other modules and some advanced tools are still in development.

## Requirements

- Apple silicon Mac running macOS 14 or later, and a compatible USB connection to the console. The current downloadable preview is Apple silicon only.
- To build from source: Xcode with a recent Swift toolchain; Swift 6 / Xcode 16 or newer is recommended for the test suite. Internet access is needed to resolve Swift Package Manager dependencies on the first build.

## Download

1. Quit the old app. Download the **DMG** under **Assets** on the [0.2.7 preview release](https://github.com/gank41/Hakchi-Console-Hub/releases/tag/v0.2.7-preview). Choose the installer rather than a source archive.
2. Open the DMG, drag **Hakchi Console Hub** into **Applications**, then eject the disk image.
3. Open the copy in **Applications**. Check the console status above and follow the [quick-start guide](docs/QUICK-START.md).

Updating the Mac app leaves the console alone. Updating an existing SNES player to version 18 is a [separate step](docs/QUICK-START.md#use-the-optional-snes-player).

This preview is not signed with a Developer ID and has not been notarized by Apple. macOS may block it or display an unidentified-developer warning. See [Apple's guidance for opening apps safely](https://support.apple.com/102445) before deciding whether to open it. The preview does not contain game ROMs or personal cheat-code catalogs.

## Build from source

```sh
swift build
swift test
./scripts/build-app.sh release
```

Open `Package.swift` in Xcode if you prefer. The packaging script creates an ad-hoc-signed local app under `Builds/` and prints its path. It does not publish a release or connect to a console. Locally built apps are not automatically notarized.

Build in a local folder outside iCloud Drive. If Finder adds metadata that prevents signing, try a fresh output folder with `SWIFTHAKCHI_BUILD_ROOT="$(mktemp -d)" ./scripts/build-app.sh release`. The last line shows the app path.

For a fresh configuration, the default workspace is `~/Development/NES/`. Games and backups are kept in its subfolders; choose another location in Settings if desired. Existing configurations retain their chosen paths. A build may download the open-source Swift dependencies listed in `Package.resolved`.

## Usage

1. Select your console library. Add your own game files with **Add Game Files** and review their names and artwork.
2. For Sega, follow the [USB menu guide](docs/QUICK-START.md#sega-genesis-and-mega-drive-mini). For Nintendo, connect a prepared console to review a supported sync.
3. Review the proposed games, folder structure, compatibility messages and backup before proceeding. Keep the app open and restart the console when prompted. Wait for the app to say the sync is complete.
4. Keep recovery files in a safe location. Do not assume that a backup from a different console or region is suitable for yours.

See the [quick-start guide](docs/QUICK-START.md) and the [replacement-console notes](docs/SNES-REPLACEMENT-CONSOLE-MIGRATION.md) for more detail about backups and current limitations.

Some screens and tools remain experimental. Use the preview at your own risk, keep your backups, and check the current status for your console and the features you want to try.

## How it works

The app uses USB recovery and management protocols to inspect compatible consoles, prepare backups and perform supported operations. Some workflows use temporary recovery images; supported game syncs use staged copies and a review before switching menus. The app keeps a local library and console recovery data on the Mac.

## Project structure

```text
SwiftHakchi/       SwiftUI app, models, services and resources
SwiftHakchiCore/   Shared formats and preparation logic
USBBridge/         Native USB and communication bridge
vendor/            Vendored C dependencies
Tests/             Unit and integration tests
scripts/           Local build and packaging scripts
tools/             Console-side tooling and experiments
```

## License and attribution

This preview retains third-party notices, including the LZO and Libretro Database notices in `SwiftHakchi/Resources/ThirdPartyLicenses/` and license files under `vendor/`. The source snapshot also retains binary support payloads inherited from the original Swift Hakchi2 repository.

The upstream Swift Hakchi2 repository did not show a project-level license when this preview was prepared. No new project-wide license has been assumed. Review the upstream project's licensing, binary payloads, third-party artwork, and dependency obligations before publishing or distributing this snapshot. See [THIRD_PARTY.md](THIRD_PARTY.md).

This project is not affiliated with Nintendo or Sega.
