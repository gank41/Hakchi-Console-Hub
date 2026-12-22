# SNES direct player

## Current player and save recovery

Normal sync uses the original game package for both supported direct-player
versions. The newer startup (recipe 18) verifies the package, replaces the
launcher in memory and verifies the resulting files. Recipe 17 keeps its
original launcher. Updating the Mac app alone leaves the console unchanged.

On RESET, the launcher waits for the player to stop before saving. A verified
first save can be completed if its staging file is empty or contains an exact
prefix of the intended bytes. If a later save already replaced an older one
when confirmation was interrupted, the launcher can finish the receipt only
when both copies check out. The live file must match this session's recovery
copy exactly. The previous save must match a verified older checkpoint. The
launcher never chooses between conflicting progress files. In particular, an
interrupted replacement that still has an older live save and a staged copy
needs review. Keep the backup and the session records.

### Offline verification

From the repository root, export the local test fixture as described in
`scripts/check-snes-direct-startup-arm.py`. Use Zig 0.17.0, QEMU for ARM, the
pinned Debian ARM kernel and BusyBox, and a private runtime library directory.

```sh
python3 -B scripts/check-snes-active-reset-arm.py \
    --fixture "$HC_DIRECT_STARTUP_FIXTURE" --kernel "$ARM_KERNEL" \
    --busybox "$ARM_BUSYBOX" --qemu "$QEMU_ARM" --zig "$ZIG" \
    --sysroot "$ARM_LIBRARIES"
HC_DIRECT_CHECK_SWIFT=1 HC_DIRECT_REMOUNT_TEST=1 sh scripts/check-snes-direct-save-candidate.sh
```

The first command checks the release launcher against a fresh build. It
runs the actual ARM emulator and core on a synthetic 3 MiB cartridge in
disposable Linux guests. A separately linked test launcher uses simulated
power input and temporary profile storage. A mock display lets the graphics
driver set up its normal exit handler. A test menu sends SIGTERM during
emulation and checks its transition counters. The test carries only save
files into each new guest, checks the recovered game data and confirms that
unchanged progress creates no further checkpoints.
The repeated interruption case starts with a first save that stopped before
copying. The next launch repairs it and writes new progress, then stops before
confirming that replacement. Two more boots must preserve both generations
and the two earlier session records. No real game files are needed.

Repeat the first command with `--save-kib 8` to test a 1.5 MiB cartridge
that saves 8 KiB. The default uses a 3 MiB cartridge with a 2 KiB save.
Both runs check the exact saved size, result, previous copy and receipt.

The second command uses disposable macOS disk images for save and clock
remounts, including missing or partial receipts and conflicts. These tests
do not exercise the real menu's timing, HDMI, sound, controller input or
the console's flash storage. Keep private runtime libraries, generated boot
images and console captures outside the repository.

## Earlier trials and implementation notes

### Temporary direct-player owner

This is the source for the small ARM program used in the memory-only SNES
compatibility trials. It owns the player process and coordinates RESET and
power events with the console's menu. It contains no game files.

Run `ZIG=/path/to/zig sh scripts/check-snes-direct-owner.sh` from the project
root to rebuild and compare the binary against the one used in the console
trial. The reproducibility check requires Zig 0.17.0 and also runs a host
handoff test on macOS. It builds only in a temporary directory and does not
connect to or change a console.

This owner is still specific to a temporary single-game layout and fixed
paths. It does not implement durable saves, interrupted-save recovery, or
normal app sync. Reproducing the tested binary does not make it a production
launcher or authorize a console installation.

`direct-save-binding.c`, `direct-save-load.c`, `direct-save-monitor.c` and
`direct-save-handoff.c` are a separate host-tested candidate for matching the
selected game and ROM to a save, loading it, and saving after the player has
stopped. They use the existing protected publisher, retain the
previous save, and report uncertain outcomes. The host integration test loads
a synthetic save, simulates changed game data, publishes it at the menu
handoff, and reloads it while retaining the earlier copy; it does not run an
emulator or establish console behavior.

`direct-save-inventory.c` observes retained checkpoint metadata after a
process interruption, including when the staged ROM is no longer present. It
does not read or restore save contents, prove that a checkpoint is complete,
or authorize cleanup. The app has no connected recovery workflow for this
candidate yet.
The candidate is not wired to the app's real game-selection or console
recovery workflow and is not installed by normal sync. A clean player exit alone does
not prove that its final SRAM write succeeded.

Run `ZIG=/path/to/zig sh scripts/check-snes-direct-save-candidate.sh` to run
the host fault and handoff tests and compile the candidate's source files for
ARM. Add `HC_DIRECT_CHECK_SWIFT=1` to generate a synthetic session request
with the Mac app, export a synthetic game object and selected entry from its
version-6 sync menu, and check that the candidate binds the corresponding ROM,
publishes synthetic save and clock data, and reloads both in a new session.
This is an offline interoperability test, not a direct-player launch or a
live sync. If `HC_UPSTREAM_HMOD_ARCHIVE` points to the pinned official archive, the
check also confirms that the save namespace names the exact included core.
The save binding accepts the content-addressed `.sfc` and `.smc` names used
by sync. The durable save stays associated with the game and ROM digest; the
private session's `.srm` and `.rtc` filenames instead follow the held ROM file
descriptor that the player sees. A paired
loader can copy existing battery and clock files into a private session; it
leaves the existing files intact if loading fails. A candidate bridge checks
the selected game/ROM binding before and after loading. The host owner test
simulates a player updating both files, publishes them together in one
checksummed snapshot before the menu handoff, and reloads that snapshot. It
retains previous files and blocks unresolved checkpoints; it does not run the
real player, connect the Mac recovery UI, or establish console behavior. The
host fixture also publishes a changed clock under a second session and reloads
it under a third; it does not run the actual emulator. The read-only metadata
inventory can report the active bundle and retained
workspace sizes. An offline collector can read and validate a retained paired
snapshot, including candidate intended bytes retained before publication and
the current bundle. The collector does not authenticate the record's session
or transaction; these comparisons do not decide which copy is authoritative
or restore it.
The Mac app can decode the paired snapshot against a reviewed game and ROM;
host tests use fixtures written by the C encoder, including separate and
maximum-size save regions. This reader is not connected to a console collector
or a recovery screen and does not authenticate a snapshot or choose a restore.
A separate candidate can retain stable SRAM and clock bytes after an abnormal
player exit as `uncertain.bundle` inside an uncommitted checkpoint, without
changing the confirmed save. Checksummed `uncertain.meta` records which regions
were expected and observed, the exit outcome, session, checkpoint nonce, and a
digest of the optional bundle. The observed mask distinguishes nonempty data,
present-but-empty files, and missing files. Even an observation with no files leaves an
uncommitted checkpoint. The inventory identifies both files and the collector
checks that nonempty observations match their metadata and game/ROM binding.
A subsequent session remains blocked until the incomplete record is resolved.
These bytes may be stale or incomplete, and an unkeyed checksum authenticates
nothing. An interruption before the checkpoint is created leaves no record;
a durable pending-session marker before launch is still needed.
The session owner does not call this path yet: its caller must prove that all
writers, including possible descendants, have stopped before taking the
snapshot. Neither that proof nor the app recovery interface is connected.
A successful candidate publication retains its prior data and writes a local
completion marker after the snapshot is synced and verified. A later host
session checks each marker and can reload the current snapshot; missing or
invalid markers and other unresolved checkpoints still block loading. When
completed checkpoints exist, the current paired snapshot must match one of
their validated retained snapshots before it is copied into the session.
Matching any retained snapshot cannot identify the newest one or rule out a
filesystem rollback. Markers and checksums are not authentication or proof
of console power-loss behavior.
The candidate owner can avoid creating another checkpoint when both save
regions match a validated current snapshot. This keeps earlier copies intact;
an invalid or unfinished checkpoint still blocks this optimization. A host
test exercises the unchanged path through the owner's menu handoff. This does
not clean up existing checkpoints or eliminate the retained-record limit.
`direct-session.c` joins the candidate binding, save loader and monitor into
one session. Its caller must still authenticate and launch the real frontend,
keep the profile available for recovery, and handle deferred menu or power
handoffs. On Linux the game session and the recovery inspector reserve the
same private save directory with an abstract Unix socket. On kernels that
support directory file locks, they also take the lock used by older helpers.
The player inherits the locks through exec. An ARM guest test ends the owner
while a simulated player is still running and verifies that recovery can
read the directory only after the player exits.

On a later launch, the session can finish an interrupted cleanup when the
previous save was fully committed. It checks the single pending record, its
matching checkpoint, and the current save bytes for the same game, ROM,
session and nonce. It renames the intact record directory to
`finished-<nonce>` and syncs the directory before loading the save. Ambiguous
records stay available for recovery. The ARM test covers reopening both
SRAM and clock data. It rejects a valid save from another session and a
matching session whose clock bytes differ from the committed copy.
A host-only console-entry variant now prepares the session from an
already-authenticated game selection and held directories, creates fresh launch
and checkpoint identifiers, and requires a callback that stops any remaining
writers before recording the final save. Startup publishes the complete
session record before releasing the game. If startup stops while writing the
record, a later session can still open the previous save.
A successful menu exit retires its
record with a directory rename before deleting its temporary files. If
cleanup stops after the rename, the next game can still open its save.
The candidate entry now runs session completion after the player stops,
retains the terminal outcome if completion fails, and makes one bounded retry
of known retryable cleanup failures. If a clean player exit is already reaped
when a menu transition or final power-input check fails, the candidate attempts
to publish the final save before returning that error; no menu or power handoff
is reported as successful. Host tests cover paired SRAM/clock reload afterward.
An uncertain save is not handed off as successful. The owner also passes a
confirmed child status to the candidate save handler after an owner-driven stop,
and a later blocking reap can do the same only after the exec handshake was
confirmed. An abnormal or unconfirmed delayed exit is recorded as an uncertain
save, not a successful handoff; missing child status cannot authorize capture.
The lock, fake player, and clean child status do not prove that all real player
descendants have stopped writing; that remains a production prerequisite. The Swift-generated fixture exercises these paths with a fake
player, including failed exec, uncertain publication, a simulated power event,
and an unfinished checkpoint. The host fixture also feeds the candidate
direct-player desktop command generated by the Mac menu builder into the C
manager-argument parser and binds its game and ROM to the session. The entry
uses the held ROM descriptor and an unlinked read-only append configuration
that selects the held private profile directory. The frontend's temporary SRAM
and clock filenames use the ROM descriptor number; the durable save parent
remains scoped to the game and ROM digest. Its fake player reads the selected
ROM, updates the SRAM file, and a later host session with a different descriptor
reloads that save. An isolated
ARM Linux guest also exercises those paths with a fake player and synthetic ROM,
SRAM, and clock files. Neither test runs RetroArch, proves its RTC naming or
extension handling, or uses the SNES kernel. The manager arguments in this fixture are synthetic. Requests for screenshot, state,
play-time, or display behavior are refused by the candidate until implemented;
the normal version-6 sync still uses the older module wrapper. The console
entry still has no authenticated source for those inputs;
this variant cannot be built for the 32-bit SNES target and normal sync does
not use it.
The owned old-kernel entropy API retains a random-device descriptor for a
cleanup retry if closing it fails. The host fixture uses this API; the actual
console bootstrap does not yet. Older callers still use the legacy API, whose
failure cleanup can lose that descriptor.
The candidate save binding verifies the selected ROM before creating a
missing game-specific save hierarchy, checks existing directories, and syncs
each level so an interrupted setup can be retried. Recovery-only observation
remains read-only. A Swift-generated offline fixture starts with an empty save
root, but this does not establish behavior on the console filesystem.
Unresolved saves still need an app recovery workflow, and the candidate
stops admitting new sessions when 256 retained checkpoints are present so the
bounded inventory can still inspect them.
The paired candidate uses separate preparation and publication paths that
retain their acquired descriptors for retry. Other legacy callers of the older
helpers still have failed-close ownership gaps. None of these paths establishes
console filesystem durability or readiness for installation.
The integration variant of the owner is limited to host tests until its
authenticated session setup and recovery path exist. The
console-tested binary remains the separate RAM-only build above.

For RAM-only diagnostics, the Mac staging commands accept an optional trailing
`--display-mode=pixel-perfect`, `--display-mode=keep-aspect-ratio`, or
`--display-mode=crt-filter`. Supply the same choice when staging the game and
player, inspecting or starting it, and observing SRAM: the checked receipts
bind the choice and reject a mismatch. The CRT configuration and overlay image
are staged in temporary memory from the pinned module. These are trial settings,
not persistent-player or normal-sync support; decorative frames are refused.
The generated scripts have offline checks, but actual display rendering and the
console manager's delivery of these arguments still need device verification.

To check the candidate descriptor paths in a disposable ARM Linux guest, run
`python3 scripts/check-snes-direct-procfd-arm.py --kernel <generic-arm-kernel>
--busybox <snes-busybox> --zig <zig> --qemu <qemu-system-arm> --output <scratch>`
from the repository root. The script checks the kernel and BusyBox hashes and
uses only synthetic game/save data; it attaches no disks, network, or console.
It also exercises the paired-save and uncertain-record codecs on ARM, including
metadata corruption checks. This is not a hardware or RetroArch test.

A separate descriptor-trial owner can be built with Zig 0.17.0 using
`scripts/build-snes-direct-ram-descriptor-trial.sh <new-output-file>`. Its hash
is pinned by the temporary launcher; the previously console-tested owner stays
the default. The launcher checks the staged assets and temporary mounts before
executing this owner. The owner's own profile checks do not establish that a
directory is RAM-backed, so invoking the binary by itself is not an approved
RAM-only test. The guest test exercises both descriptor passing and this
owner's profile/ROM bootstrap with synthetic data. It rejects a modified ROM
and a linked profile. The physical Zelda test below covers startup, RESET
and reopening a profile during a single RAM-only boot.

For offline diagnostics, `HC_LOCAL_HMOD_DIRECTORY` may name a directory holding
the original `retroarch.hmod` and `snes9x2010.hmod`; both are independently
checked against the upstream module hashes. It cannot be combined with
`HC_UPSTREAM_HMOD_ARCHIVE`. This does not change the installed sync path.

On the test SNES, selecting Zelda initially produced a black screen. The
startup trace recorded Linux error 38 (`ENOSYS`) while locking the temporary
profile directory, before RetroArch started. The corrected descriptor-trial
owner reserves that directory using a Linux abstract Unix socket. The player
inherits the reservation until it exits.

With this correction, Zelda launched from the temporary menu and accepted a
new profile. RESET returned to the menu, and the Mac read an 8,192-byte SRAM
file. On a second launch the tester selected the same profile and continued
playing. A second RESET returned to the menu and the process snapshot showed
that the emulator had exited. Powering off from the temporary menu and
restarting normally restored the installed game menu. The trial used a fresh
profile in RAM. Recovery after power loss and normal compatibility sync still
need separate verification.
Do not treat this descriptor trial as a successful game or save test.
The --read-snes-startup-lifecycle diagnostic is fixed and read-only. It
accepts only the temporary startup USB identity and validates the bounded
launcher event record. The events can establish whether the player reached the
recorded start point, but do not by themselves identify the cause of failure.
The revised owner uses the checked append configuration and reserves descriptor
200 without replacing an existing descriptor, to give the temporary two-launch
trial a stable SRAM name. It also writes a bounded stage/error record in RAM
when startup fails. The `--read-snes-startup-failure` command reads that record.
On a physical SNES the Zelda trial stopped at phase 5 with errno 38 (ENOSYS)
while reserving the runtime folder. The game had not started. The
`bundled-descriptor` diagnostic option now uses an abstract Unix socket keyed
to the folder. The player inherits the reservation, which the kernel releases
when its last holder closes it. The ARM guest test exercises this with
`flock` returning ENOSYS, including a competing owner and an inherited
reservation after the parent closes its copy. Use the bundled SRAM reader
with this player to inspect its temporary `200.srm` file.
The separate --read-snes-startup-progress diagnostic reads a bounded sequence
of stage numbers written before each preparation step and before and after
the player owner call. This can distinguish a stall in preparation from one
inside that call; stage 11 alone does not prove whether the emulator started.
It is best effort, retains the first trial's record until reboot, and does not
include game or save contents. The original console-tested owner is unchanged.
The separate --read-snes-startup-child-status command can report the first
reaped player's exit code or terminating signal. A clean exit is evidence for
shutdown analysis, not by itself proof that a save reached durable storage.

A separate host check with RetroArch 1.7 and a real local SRAM game found that
the candidate's explicit -s filename did not control the save path when the
content was opened through a descriptor. The player instead attempted to write
beside /dev/fd and SRAM saving failed. With -s omitted and a configured save
directory, the host player saved successfully, but used the content descriptor
number as the filename. The descriptor number is not a durable game identity.
The same host player also ignored an explicit save filename when started with
an ordinary temporary ROM path, saving under the content name instead. This
confirms the observed filename behavior is not specific to descriptor paths.
The regression is reproducible with scripts/check-snes-retroarch-fd-save-host.py
and caller-supplied trusted host player, core and SRAM game; it writes only to
a new private output directory. It does not prove the exact SNES build behaves
the same way, nor explain the console black screen. The candidate now uses an
unlinked append configuration and descriptor-based temporary names; its
bootstrap and behavior on the console remain unverified, and the normal sync
path has not adopted it. The real host-player check uses an ordinary directory
path, while the Linux ARM guest uses a simulated player with the descriptor
directory path; neither exercises that exact combination with the real SNES
player or the console's older kernel. The failure record gives priority to a
cleanup error after player startup fails, so that an incomplete cleanup is not
hidden by an earlier error.

`scripts/check-snes-retroarch-fd-arm.py` adds an offline check using the pinned
Hakchi ARM player and Snes9x2010 module, a synthetic SRAM-writing game, and a
caller-supplied private copy of the runtime libraries. In a generic ARM Linux
guest, periodic saving through the descriptor directory worked, and a changed
descriptor number reloaded the prior data. With autosaving disabled, SIGTERM
ended the headless player without writing the latest change; an attempted stdin
QUIT also failed to produce a clean exit in that configuration. The null video
driver used for this check skips the graphics driver's signal setup, so this is
not proof of the SNES's RESET or power behavior. The generated private output
contains runtime libraries and must not be committed or shared. Final save
verification, interrupted recovery and production sync are still incomplete.
Run it with `--kernel`, `--busybox`, `--zig`, `--qemu`, `--retroarch-hmod`,
`--core-hmod`, `--sysroot` and `--output` pointing to trusted local inputs and
a new private directory outside the repository. The kernel, BusyBox and two
module archives are hash-checked; the runtime libraries are supplied locally.

The local save-session candidate can create a durable pending record before
releasing a player, and refuses a new session when an earlier pending or
unfinished checkpoint exists. The record is scoped to the verified game and
ROM; its checksum detects corruption but does not authenticate it. Read-only
inventory reports pending directories, including a missing record after an
interrupted operation, without deciding whether any save is safe to restore.

The protected session path requires its owner to stop every save writer,
including descendants, before the final snapshot. A successful direct-child
exit alone is not that proof. The pending record may be removed only after
that proof and verified publication, or after the caller proves no player was
launched. Host tests include a descendant's late write and a failed writer
check. A production owner that can establish this guarantee and an app recovery
workflow have not yet been connected, and this is not a console power-loss test.

A read-only C collector now checks a complete pending record against its
workspace name and the selected game/ROM, and the Mac decoder checks the same
record independently. The optional host integration check passes a record
written by C to the Swift tests, including a later session for the same game.
An identical repeated read is only an observation: it does not prove the
console's identity, stopped writers, or which save should be restored. The
collector is exposed through the connection layer, but not the recovery UI.

A separate read-only `direct-recovery` executable can list pending sessions
and read one complete pending record through bounded binary requests. Listing
reports an unconfirmed result for an absent hierarchy without creating it;
unsafe or oversized pending entries are reported for review rather than used
as recovery evidence. The Mac connection layer can issue these requests and
checks repeated observations. The bundled, pinned helper is delivered to the
temporary console runtime during version-6 compatibility sync and re-delivered
on demand for those reads after a restart. This staging and read path has not
been exercised on a physical SNES. The current version-6 sync still launches
the Hakchi wrapper, whose save directory differs from the direct player's
pending-session directory. Delivering this helper therefore does not recover
the wrapper's saves or complete the direct-player integration. A recovery UI,
verified publication, and interrupted-save recovery are still needed.

An isolated ARM Linux guest has exercised the generated delivery script twice
using the pinned BusyBox and synthetic profile data, including refusing an
existing directory at the destination. This is not a physical SNES or
power-loss test. The command
assumes a trusted BusyBox and excludes in-place changes to the executable while
it runs; a held descriptor prevents pathname replacement from changing which
binary executes.

The separately used Hakchi wrapper already retains pending files rather than
running its original wildcard cleanup. Its current SRAM publisher has a further
edge case: if the destination is replaced by a directory after its initial
check, BusyBox `mv` can move the staged file into that directory and return
success; the wrapper may then remove the temporary SRAM. A local publisher
candidate checks the actual destination and its contents before allowing that
removal. A fixture reproduces the original failure and checks the candidate;
`scripts/check-snes-hakchi-save-publisher-arm.py` also exercises the candidate
with the pinned BusyBox and synthetic files in an isolated ARM Linux guest.
The console's pinned BusyBox does not support `mv -T`. The candidate is built
as a separate pinned archive; it is not yet used by normal sync. Recipe 15's
startup image pins the original module and manifest, so adopting the new one
requires a versioned startup and migration path that preserves recognition of
existing installations. This candidate is not a console or power-loss test.
The wrapper's temporary cache is under `/var/cache`; the observed startup
mounts `/var` as tmpfs. Thus preserving a pending file there does not make it
durable across power loss. A persistent staging and recovery path still needs
to be designed and tested before it can protect such interruptions.

An offline recipe 16 now pairs that separate archive's manifest with its own
loader and temporary USB identity. Recipe 15 still reconstructs its original
loader and manifest. The temporary module, direct-player and game staging
commands choose the matching loader and module files for each identity and
reject a package from the other recipe. The sync transfer code can also choose
the matching archive, and saved sync plans record its distinct USB version.
The app can recognize this identity, but recipe 16 is not yet accepted as
installable firmware, so it is not in use for ordinary sync. A complete
recipe-16 image was reconstructed and
reopened using a copied recipe-10 record without contacting a console. Trial
evidence and a verified migration are still needed; no console result is
implied by these tests.
