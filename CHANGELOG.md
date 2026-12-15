# Changelog

All notable changes to Lada-desktop-mac are listed here, newest first.

From 1.6.0 every commit bumps the version (`Scripts/bump-version.sh`); entries up to 1.5.0 were reconstructed from the commit history.

## [Unreleased]

## [1.37.0] - 2026-12-15

### Added

- `Scripts/sign-usb.sh` and `LADA_USB_PROFILE` for `Scripts/package-app.sh`: sign Låda with a Developer ID provisioning profile that grants the Claim USB Accessory capability, after checking the profile matches the app, grants the entitlement, hasn't expired and lists the signing certificate.

### Fixed

- A USB device taken back in Accessory Access while its VM was pausing or resuming could stay with the VM after the resume: the deferred leave was skipped while the step that put it off was still finishing.
- Pause waits for a USB device detach that is already under way, so a device taken back just before the pause can't leave the VM's USB actions (and Save & Quit) waiting until it is resumed. A Pause that waited checks the VM again at its turn: a second click does nothing, and one overtaken by Save State, a snapshot or Shut Down is refused.
- A USB device taken back while its VM was paused leaves the VM at the resume even if it was allowed for Låda again meanwhile (taking it back may have ended the VM's hold on it); attach it again from the USB menu.
- When a new Quick Install VM fails and can't be moved to the Trash either, the error reads as whole sentences instead of a long parenthesis (and leaves out an empty reason).
- Force Stop of a paused VM no longer leaves its "gives the device back" note behind, and that note no longer says the VM is paused when it was only pausing or resuming.
- `Scripts/package-app.sh` decides whether to notarize from the app's signature, so a Developer ID identity given by its SHA-1 hash is notarized too.
- The Remove Missing Items confirmation button has an accessibility identifier, and a page still drawn for a deleted VM no longer builds a throwaway workspace on every redraw.

## [1.36.1] - 2026-12-14

### Fixed

- A USB device taken back while its VM is paused (or pausing) is given back when the VM resumes,
  also for Shut Down, so Save State and Stop never wait on a detach a paused VM can't do (the VM's
  note says so meanwhile); one allowed for Låda again before that stays with the VM
- Save State that can't detach a USB device names the devices it had already disconnected
- Remove Missing Items asks the runtime for a fresh list when clicked: it is offered even when no
  container is left (and then asks first, as a runtime that is still starting lists none), says
  what it took out, and keeps an entry whose container came back
- ⇧-arrow extends and shrinks a Containers selection past folder rows, whichever row the table
  keeps as its anchor; a selected collapsed stack stays selected when the selection grows or
  shrinks around it
- A deleted VM's tab, shell and Files state are let go at once; a page still on screen for it
  keeps one throwaway workspace instead of adding a new one each time it is drawn
- The Dashboard, Container and Machine charts and the disk breakdown use the chart palette (the VM
  charts' colours) instead of the green and amber status colours
- Deleting a VM whose folder can't be moved to the Trash after its Quick Install volume was deleted
  says that the installer will run without the answers; a new VM whose setup failed and that can't
  be removed again is named in the error, so it can be deleted

## [1.36.0] - 2026-12-13

### Added

- Container folders: **New Folder** on the Containers page groups containers and whole stacks in
  collapsible folders. Drag a container or stack row onto a folder (or any row in it) to move it
  in, onto the "take it out" bar or a row outside the folders to move it out; right-click has
  **Move to Folder** and **Remove from Folder**, and a folder's menu **Rename…** and **Delete
  Folder** (its rows go back to the top level; no container is touched). Folders sort by name
  before the other rows, rows inside keep the table's sort, filters hide folders with nothing
  matching. Only Låda's own deletes take items out of folders: a container deleted in Låda
  (Delete, bulk Delete, Prune Stopped, Reclaim Space) leaves its folder, and a stack leaves when
  Låda deletes its last container; a stack or Dockerfile redeploy keeps its place. Containers
  removed outside Låda keep their folder entry, so one created again with the same name returns
  to its folder; a folder's **Remove Missing Items (N)** takes such entries out. Saved in `ContainerFolders.json`, separate from the VM folders

## [1.35.0] - 2026-12-13

### Added

- Physical USB devices pass through to running VMs on macOS 27: the display window's USB menu lists
  the devices allowed for Låda in the system's Accessory Access menu, with Attach and Detach. A
  device goes to one VM at a time (others show which VM has it); one unplugged from the Mac, or
  taken back in the Accessory Access menu, leaves the VM with a note (and if detaching it fails,
  the note says the VM may still hold it). Save State and Stop disconnects devices first (asking
  first), then ejects drives, and says so; if a drive then can't be ejected, the devices stay
  disconnected, and the error names them. Saving a paused VM that holds devices is refused before
  anything is unplugged (resume it, then detach the devices or save it; or Force Stop it), and the
  Save & Quit question names such VMs up front. USB operations on one VM run one at a time. Take Snapshot waits until
  devices are detached. If the system refuses to list devices, Låda asks again the next time the
  USB menu appears. Needs Apple's "Claim USB Accessory" capability and a provisioning profile;
  without them the menu says what to enable (see the README)

### Fixed

- A VM list refresh no longer forgets the USB drives attached to a running VM

## [1.34.10] - 2026-12-13

### Changed

- The New VM wizard asks for the name before the installer or restore image

### Fixed

- A VM whose install finishes while it starts after a failed restore says when its Quick Install
  volume couldn't be deleted
- A damaged VM folder (a copy made in Finder) that still holds a Quick Install volume says so in
  its damaged panel; Låda still leaves the folder alone
- Delete VM no longer fails when the Quick Install volume can't be deleted: the folder goes to the
  Trash, the volume is tried again there, and Låda warns if it is still there
- A VM that stopped with an error as its install finished keeps the error in its note next to
  "Installation finished", as its own sentence
- A Quick Install setup that fails and leaves its volume in the Trash says what failed and that the
  volume is there

## [1.34.9] - 2026-12-13

### Fixed

- When an install finishes but its Quick Install volume can't be deleted, the VM says the
  installation finished and which file is left, instead of "Couldn't detach the installer"
- Scans leave damaged or unreadable VM bundles alone, and only look further at VMs that still hold
  a Quick Install file
- Removing an old leftover warning from a note no longer cuts off the rest of the note

## [1.34.8] - 2026-12-13

### Fixed

- Leftover Quick Install files are retried at every scan of a VM that isn't running (judged from
  its saved settings, so a VM being created or waiting for its image is left alone), and the
  warning shows only while they are still there; it no longer repeats or lingers after a restore
- The warning mentions the password hash only when the Quick Install volume is among the stuck
  files
- A guest read still under way when sampling stops is never recorded as a failure and doesn't
  delay the next read
- Correction to 1.34.6: a command cancelled before launch never starts; one cancelled while
  launching is stopped at once

## [1.34.7] - 2026-12-13

### Fixed

- Quick Install leftovers are cleaned up only when the VM starts, judged from its saved settings,
  never by a scan: a Quick Install volume written after a scan (a new install, or a VM waiting for
  its image) is never deleted
- The note about Quick Install files Låda couldn't delete no longer stays after a refresh, and a
  restored VM shows it next to the restore note instead of losing it
- Chart totals never show stale numbers: a VM's last reading stands in for at most 3 sampling
  intervals (6 s), however rarely that VM was read
- A guest read cancelled because sampling stopped isn't shown as a failed connection and doesn't
  delay the next read
- SIGKILL after a stop also checks that the command is still running

## [1.34.6] - 2026-12-13

### Fixed

- Quick Install files are always cleaned up: a Quick Install volume or status disk left behind
  after the installation finished (deleting it failed) is deleted at the next scan or start, and
  the VM says so if it still can't be
- Streamed lines (logs, builds) arrive in order and all of them before the command counts as
  finished
- A cancelled command never starts, also when it is cancelled while being launched
- SIGKILL after a stop goes only to a command that hasn't exited (tracked by Låda, not by pid)
- A VM workspace opened after the last check is checked too, so a deleted VM's shell still ends
- The total guest charts let a VM's latest reading stand in for up to 1.5 times that VM's own
  measured reading interval (the median of its intervals), not a fixed 2 seconds

## [1.34.5] - 2026-12-13

### Fixed

- Quick Install finish is crash-safe: the VM's settings are written before the Quick Install
  volume and its status disk are deleted, so a failed write never leads to the installer booting
  again; a saved state that can't be restored checks the status disk too before the VM starts
  fresh
- Command output stays bounded: past the output cap Låda stops reading at once and stops the
  command (SIGTERM, then SIGKILL a second later), also after a timeout or a cancel
- Streamed command output (logs, builds) uses the same safe reader as other commands: no crash
  when a command ends mid-read and no wait for a child left holding its output
- A VM's SSH terminal stays open while the VM is paused or saves a snapshot; workspaces are
  checked only when a VM appears, goes or changes state
- The total guest charts bridge one missed reading at most, so old numbers are never shown as
  current
- Files over SSH in a macOS guest offers /Users/<user> as the home folder

## [1.34.4] - 2026-12-13

### Fixed

- No crash when a command ends while its output is being read: the last read and a late
  readability callback can no longer both touch the pipe
- A finished Quick Install never runs again: when the installer's marker is on the status disk
  (Låda quit before the guest stopped, or detaching failed), starting the VM detaches the
  installer and the Quick Install volume first; the VM page says the finish is pending
- A VM's SSH terminal closes when the VM stops or is deleted, even when its page isn't open
- Guest Access → Status follows the connection live; its Configure… button has an
  accessibility identifier
- A Quick Install extra config with an empty `late-commands:` followed by another key is accepted
- Files over SSH as root offers /root as the home folder, not /home/root
- Switching from one VM page to another keeps the VM numbers and shared SSH connections
  (sampling stops 3 seconds after the last VM view closes)
- The total guest charts on VM Overview no longer dip when one VM's reading comes late

## [1.34.3] - 2026-12-13

### Fixed

- A guest command that hangs or a paused VM no longer freezes VM stats or the Files tab: after a
  command exits or times out, Låda reads only what its output already holds (within the output
  cap) instead of waiting for the shared SSH connection to let go, and the shared connection
  notices a stalled guest within about 10 seconds
- Running VMs keep their start time when the VM list is read again, so VMs that were already
  running get their own Mac-side numbers
- VM numbers start and stop exactly with the views that show them
- Each VM's shared SSH connection is named after its whole id, so two VMs can never share one;
  the connection folder is set up again until it can be, and closing a connection is asked only
  when one is open
- Start Installer Again starts with a clean Quick Install status disk, so an old marker can't
  finish the installation early
- A Quick Install that stopped before finishing still says so (with Start Installer Again) after
  Låda starts again
- Quick Install staging folders a Låda that stopped mid-build left in the temporary folder are
  removed at launch (after an hour)

## [1.34.2] - 2026-12-13

### Fixed

- VM stats can't be crashed by a guest: every number read from the guest's /proc (and every sum
  of them) is checked for overflow, and a value too large to count makes that reading unusable
  instead of stopping Låda (and with it every running VM)
- Guest output is capped: the /proc read stops at 1 MiB and a Files command at 16 MiB, and the
  ssh process is killed past the cap
- VM numbers are read only while VM Overview or a VM page is on screen, and each VM's reads share
  one SSH connection (closed 30 seconds after the last read, or when the VM stops) instead of
  logging in every 2 seconds for as long as Låda runs
- VMs that were already running when you opened VM Overview get their own Mac-side numbers: the
  VM service records when it started each VM, and a process older than a VM is never shown as
  that VM's
- Commands in the guest no longer depend on the login shell's quoting (fish, csh): ssh only starts
  `/bin/sh -s` and the command goes in on stdin; the /proc read runs `head` with a fixed PATH
- Låda's SSH key is loaded (or made) by the stats reading, not while drawing a VM page, and a
  key that can't be loaded is retried only on Retry
- Låda's SSH key files and known_hosts get their private mode before anything is written to them;
  known_hosts is replaced through a private temporary file; deleting a VM forgets its host key
  even when the key wasn't loaded yet
- A /proc/stat line with a non-number field is refused instead of reading idle time from the
  wrong column
- Copying files to a guest without an SFTP server says so and how to install it
- VM charts use the chart palette (blue, orange, aqua) instead of the warning colour; two-series
  charts label their peak/average with the series they describe

## [1.34.1] - 2026-12-13

### Fixed

- Quick Install detaches the installer only when the installation really finished: the installer's
  last step (autoinstall `late-commands`, a kickstart `%post --nochroot`) writes a marker to a small
  status disk Låda attaches next to the seed. A VM that powers off without it (a failed or
  cancelled installer) keeps its installer and Quick Install volume, says "The installer stopped
  before finishing" and offers Start Installer Again and Finish Installation
- Quick Install refuses reserved usernames: Subiquity's list (admin and Debian's base-passwd
  users and groups), Fedora's `setup` users and groups (wheel, halt, …), common service users
  and every `systemd-` name
- A VM whose Quick Install volume was never written (Låda stopped while creating it) starts its
  installer normally instead of refusing to start
- The Quick Install files are staged in a private temporary folder, never in the VM's folder;
  staging folders an older version left behind are removed
- Package groups (`@core`, `@^environment`) are accepted for kickstart profiles only
- A profile change that can't be written is undone instead of showing as saved
- Settings → Quick Install: New Profile asks before dropping unsaved changes, Duplicate copies the
  fields as edited, and profile rows, Discard Changes and the Delete confirmation have
  accessibility identifiers

## [1.34.0] - 2026-12-13

### Added

- VM Overview in the container Overview's layout: live CPU, memory, network and disk charts for
  all running VMs (every 2 seconds, 5 minutes, peak and average), and each running VM's CPU and
  memory in the list. CPU, memory and disk are measured on the VM's own process on this Mac
  (`com.apple.Virtualization.VirtualMachine`, read with libproc); network is measured in the
  guests over SSH
- The VM page has tabs: Overview (charts for the VM's process on this Mac and, over SSH, the
  guest's own CPU, memory, network and disk from Linux's /proc), Terminal (an SSH login shell),
  Files (the file browser over SSH and scp), Logs (the serial console log), Settings and Snapshots
- When SSH isn't available, each tab says why in plain words (no user set, no address yet, the
  guest refused Låda's key, no SSH server, the host key changed, no /proc) with what to do:
  Configure Guest Access, Copy Låda's Public Key, Forget Host Key, Try Again
- Configure → Guest Access: the SSH user and port, editable at any time (also while the VM runs),
  with Copy Låda's Public Key and instructions for manual installs. Quick Install fills it in
- Låda's SSH connections use only its own key (no agent, no ~/.ssh/config), never ask for a
  password, and keep host keys per VM in `Application Support/Lada/SSH/known_hosts`
  (first key accepted, a changed key refused); deleting a VM forgets its host key

### Fixed

- Two Låda instances making the SSH key at once can no longer delete each other's public key: the
  private key is written to a temporary file and moved into place only if none is there yet, and
  the public key file is always rebuilt from the private key (a missing `id_ed25519.pub` no
  longer gives a generic error)
- An empty or damaged private key (a crash while it was written) is replaced when no VM was given
  its public key, and reported, never silently replaced, when one was

## [1.33.3] - 2026-12-13

### Fixed

- Activity → Verify reports any fork (two entries following the same entry) as a change; the
  acceptance of forks from unreleased 1.31 test builds is removed (such a log may verify as
  changed: delete it in Settings)
- Compose stacks apply the vulnerable-image rule: a service whose image Låda knows as
  intentionally vulnerable (Juice Shop, DVWA, by reference) starts only when the stack's network
  is internal, checked before anything is created and again before the container starts
- The docs say which images the rule recognises: retags, local builds and mirrors under another
  name aren't

## [1.33.2] - 2026-12-13

### Fixed

- Quick Install refuses hidden line breaks: carriage returns, vertical tabs, form feeds, NEL,
  Unicode line and paragraph separators, byte order marks and other invisible characters in the
  extra config and every text field of a profile (and the username). YAML and kickstart readers
  start a new line on some of them, so they could have put a second `identity:` or `ssh:` after
  Låda's or hidden a `%end`. Låda's own autoinstall keys are also refused in indented lines
- Quick Install uses this Mac's language and keyboard when a profile leaves them empty (for
  example sv_SE.UTF-8 and se), instead of en_US.UTF-8 and us; when Linux has no locale or layout
  for them, the wizard and Settings say which fallback is used. Kickstart files set the layout
  with `--xlayouts`, which Anaconda turns into the console keymap
- A VM cloned from a snapshot taken during a Quick Install, or reverted to one after the
  installation finished, no longer looks for a Quick Install volume it doesn't have
- Låda's SSH key is created exclusively (never through a link or over another Låda's new key),
  and a key file that is a link, belongs to another user, or a key folder others can read is
  refused. A public key left without its private key is replaced
- Settings → Quick Install: Make Default and the custom ISO types say when they can't be saved
  instead of losing the change at the next launch; an unreadable profiles file is kept aside and
  reported instead of being overwritten; picking another profile asks before unsaved changes are
  dropped; every editor control has an accessibility identifier. Duplicate fails rather than
  keep a Quick Install volume it couldn't delete, and the Mock Sandbox no longer leaves profile
  files in the temporary folder

## [1.33.1] - 2026-12-13

### Fixed

- Intentionally vulnerable images get the internal-network rule from every Create path (Run in
  Images, Containers → New, ⌘N, the palette, the menu bar, Duplicate, the Dockerfile editor),
  decided from the image reference against the curated catalog; the Create sheet and the deploy
  itself refuse any other network. The rule no longer sticks to the next Create sheet
- Compose: a file that makes some networks internal and others not is refused (Låda runs a stack
  on one network), and the flow form `default: {internal: true}` is read
- Two Deploys of a lab image at once create the `lada-lab` network once, and a network created
  meanwhile is used instead of reported as a failure
- Activity log: a first write that fails no longer records the genesis of an entry that was never
  stored; logs written by 1.31.1–1.31.3 after a clock set ahead (an entry continued twice, one side
  in a future-dated file) verify; an unreadable `activity-pruned` is reported and never replaced;
  with no head, the next entry follows the entry nothing follows, not the newest-named file's

## [1.33.0] - 2026-12-13

### Added

- Quick Install for Linux VMs: the New VM wizard's System step asks for a username and a
  password (twice) and installs the rest from a Quick Install profile. Låda writes the
  installer's config to a small volume in the VM's folder (mode 0600) and attaches it read-only
  next to the installer: Ubuntu Server's autoinstall (`user-data`, `meta-data` on a `CIDATA`
  volume) and kickstart (`ks.cfg` on an `OEMDRV` volume) for Fedora Server, Rocky Linux and
  AlmaLinux. Images whose installer can't read an attached config without a boot option are
  greyed out with the reason (Ubuntu Desktop, Fedora Workstation, Debian, Kali, openSUSE, Alpine,
  NixOS, macOS); custom ISOs get a Quick Install type in Settings → VM Images. The image list
  marks images that support it. Ubuntu asks once on the VM's screen before it uses the config;
  the wizard says so
- The password is hashed with SHA-512 crypt (`$6$`, random salt) as soon as the VM is created
  and is never stored, logged or shown; Activity and previews show hashes as `<REDACTED>`
- Låda's own SSH key: an Ed25519 key pair made once in `~/Library/Application
  Support/Lada/SSH/` (private key 0600, folder 0700). Quick Install adds its public key to the
  new user's `authorized_keys` and turns on the SSH server
- Settings → Quick Install: the built-in profiles "Ubuntu (autoinstall)" and "Fedora, Rocky and
  AlmaLinux (kickstart)" and your own (Add Profile, Duplicate, Delete), a default per type,
  Reset for the built-ins, and an editor for the hostname pattern, time zone, locale, keyboard,
  disk layout (LVM or plain), extra packages, updates during setup, password login over SSH,
  authorized SSH keys and an extra config block (autoinstall keys or kickstart lines), with
  **Show Generated File**. Values that could break out of the generated file (quotes, new
  lines, `%`, unknown or Låda's own autoinstall keys) are refused with the reason
- The installer and the Quick Install volume are detached, and the volume deleted, when the
  installer powers the VM off at the end, or with **Finish Installation** on the VM's page.
  Deleting a VM deletes its volume instead of moving it to the Trash, and Duplicate doesn't copy it

## [1.32.3] - 2026-12-13

### Fixed

- Activity log retention never makes Verify report a false change: when the clock was set ahead
  and back, a later file can point into a month that retention deletes, which left two starts
  in the chain. Låda now records where retention cuts the chain (`activity-pruned`), and Verify
  accepts exactly those gaps. It now also reports the oldest file, or the first lines of the
  log, removed by hand rather than by retention

## [1.32.2] - 2026-12-13

### Fixed

- Intentionally vulnerable images and stacks never start on an open network. Låda checks the
  runtime's current network list (not a cached one) before deploying a lab; when no internal
  network can be ensured (macOS before 26, a `lada-lab` network that isn't internal, the list
  can't be read, or creating the network fails), the Create sheet says why and won't create the
  container, and it refuses any network picked by hand that isn't internal. A stack whose compose
  file asks for an internal network stops before creating anything when its network exists and
  isn't internal (also when its running services already use such a network), and no longer falls
  back to `default` when the internal network can't be created
- Compose files: only a network's own `internal:` key counts, not one nested under `driver_opts:`
  or `ipam:`
- The Trivy server (Image Library preset and the Security scanners stack) requires a token
  generated per deploy (`TRIVY_TOKEN`; clients pass `--token`)
- USB menu: on macOS 27 and later it says physical USB devices need Apple's USB accessory
  entitlement in a signed release, which this build doesn't have; on earlier macOS that Apple's
  Virtualization framework doesn't support them before macOS 27
- Image Library: Vaultwarden says to turn sign-ups off once your account exists; CyberChef says
  it is a community build
- README: the VM Library "Which servers" text is two sentences again

## [1.32.1] - 2026-12-13

### Fixed

- Activity → Verify follows the chain itself across the monthly files instead of their names, and
  never reports a log with a file dated in the future as intact: it says the log can't be fully
  verified and names the file. A future-dated file whose entries were edited, or one renamed to a
  future month, is no longer accepted as a side branch
- The activity log records its first entry (`activity-genesis`), so a log replaced by a new chain
  is reported. Removing whole oldest month files still can't be told from retention
- A second Quit (or an update) while Låda waits for a VM snapshot is ignored and brings the
  waiting window forward, instead of asking again and answering the first Quit twice
- The internal network note now says what was measured on container 1.7.1: containers on an
  `--internal` network reached no outside address and got no DNS answers (it said outbound TCP
  still worked, apple/container #2062)

## [1.32.0] - 2026-12-13

### Added

- VM Library: Fedora Server 45 (netinst), Rocky Linux 10 and AlmaLinux 10 (minimal), openSUSE
  Leap 16.1 and Tumbleweed (network installer), Alpine Linux (virtual), Kali Linux (installer)
  and NixOS 26.11 (minimal), all arm64. Each is resolved from its publisher's checksum file
  (SHA-256, or SHA-512 for openSUSE Leap) and kept only when the download matches; sizes are the
  ones the servers report. Låda now also contacts download.rockylinux.org, repo.almalinux.org,
  download.opensuse.org (and the HTTPS mirrors it sends downloads to), dl-cdn.alpinelinux.org,
  kali.download, channels.nixos.org and releases.nixos.org
- VM Library: Windows 11 on Arm is listed greyed out with the reason (Apple's Virtualization
  framework doesn't support Windows and has no TPM 2.0 device) and a link to Microsoft's
  Windows 11 Arm64 download page
- Image Library: a **Security** category with OWASP ZAP (its desktop in the browser), OWASP
  Juice Shop, CyberChef, a Trivy server, mitmproxy (mitmweb), Kali Linux, Nmap, Nuclei, Gitleaks,
  Zeek, Suricata and Vaultwarden, every tag checked for an arm64 build. Command-line tools are
  kept running for the Terminal tab
- Intentionally vulnerable images (Juice Shop) carry an "Intentionally vulnerable" badge and
  deploy on the internal network `lada-lab`, which Låda creates when it is missing (macOS 26+);
  their ports are published on 127.0.0.1 only
- Compose Stacks: three templates: **Vulnerable web lab** (Juice Shop, DVWA with MariaDB, ZAP;
  intentionally vulnerable, on an internal network, ports on 127.0.0.1), **Security scanners** (a
  Trivy server with Nuclei, Gitleaks and Nmap) and **Network forensics** (Zeek and Suricata,
  each with a volume for packet captures)
- Compose files: `networks: <name>: internal: true` is read; when every network the file
  declares is internal, the stack's network is created with `--internal`

## [1.31.3] - 2026-12-13

### Fixed

- Quitting (or installing an update) while a snapshot of a running VM is being taken shows a
  small "Waiting for the snapshot of … to finish" window with Cancel, which keeps Låda open. If
  the snapshot still isn't done after two minutes, Låda asks whether to keep waiting, stop the VM
  anyway (the snapshot is then lost) or cancel, instead of stopping it silently
- Activity log: an activity file dated in the future (written while the Mac's clock was set
  ahead) no longer takes every later entry: new entries go into this month's file, retention keeps
  working, Verify still reports the log intact, and Activity notes the future-dated file

## [1.31.2] - 2026-12-13

### Fixed

- Save State and Stop (the stop menu, VM Overview) asks before it unplugs a writable USB drive
  ("Unwritten data in the guest may be lost: eject it in the guest first"), and the Save & Quit /
  restart question names such drives; read-only drives are still ejected without asking
- A VM's installer ISO and images in Låda's VM Library attach only read-only (Låda offers
  read-only instead), and no file inside a VM's folder attaches at all; symbolic links are
  resolved and hard links count as the same image
- Two quick attaches of one image can no longer both succeed; Eject waits until a paused VM
  resumes; the USB button's tooltip lists the attached drives
- A saved state that can't be restored reports both attempts' errors (with and without a USB
  port), and a refused image gets advice that fits it (a compressed .dmg, a file Låda can't write)

## [1.31.1] - 2026-12-13

### Fixed

- Quitting (or installing an update) while a snapshot of a running VM is being taken waits for
  the snapshot, then saves or shuts the VM down as chosen (USB drives are still ejected before
  saving); a VM stopped during its snapshot is no longer reported as "still paused"
- A VM whose revert was interrupted can't be duplicated (the copy would start from mixed files
  without the warning); Duplicate says why
- Default DNS for Containers: quoted text or brackets in a trailing `# comment` are no longer read
  as values or hide a multi-line list, and a line whose values don't change is left as it is
- Activity log: an entry is never written into a month file older than the newest one, so entries
  around midnight at a month's end (two Låda instances, a clock set back) no longer make Verify
  report a change
- Reverts hold a lock on the VM's snapshots: another Låda instance's scan no longer deletes the
  staging folder of a revert in progress (and only removes ones older than an hour), and a second
  revert of the same VM is refused
- Snapshot lists with a cycle are repaired at the edge that closes the cycle
- Duplicate's suggested name ignores case, like the name check; Load More in Activity never shows
  an entry twice after new ones arrive; a VM cloned from a snapshot joins its source's folder;
  VM Overview and Move to Folder menu items have accessibility identifiers

## [1.31.0] - 2026-12-13

### Added

- The VM display window's toolbar is compact: title and controls share one short bar, with small
  controls, so the VM's screen gets the height
- **Configure…** in the display window's toolbar opens the VM's settings there (read-only while
  it runs); **Take Snapshot** stays next to it
- **USB** menu in the display window: **Attach Disk Image…** hot-plugs an `.img`, `.iso`, `.dmg`
  or `.raw` file into the running VM as a USB drive (Read-only on by default), and each attached
  drive has **Eject**. Files inside a Låda VM and images already attached are refused with the
  reason. Physical USB devices can't be passed through: Apple's Virtualization framework has no
  way to do it, and the menu says so
- Linux and macOS VMs get a USB (XHCI) controller when they boot. A state saved before this
  version can't be restored with the controller added, so such a VM resumes without it and says
  "Shut it down and start it again to attach USB drives"
- Save State and Stop ejects attached USB drives first (a restored state comes back without
  them) and says so; Take Snapshot waits until the drives are ejected

## [1.30.2] - 2026-12-13

### Fixed

- VM folders keep a VM's place when it is missing from one scan (an unreadable VM folder): a VM
  leaves its folder only when Låda deletes it
- A damaged `VMFolders.json` is kept as `VMFolders.damaged-<time>.json` (Activity says where)
  instead of being overwritten by the next change
- A drop or move only accepts VMs that exist; a hand-edited file with duplicate folders or a VM
  in two folders is cleaned on load
- A duplicated VM joins its original's folder; the first VM selected is one the list shows (not
  one inside a collapsed folder); a refused folder name's message clears after a change that
  works; the dragged VM type is declared as JSON

## [1.30.1] - 2026-12-13

### Fixed

- A VM whose revert was cut off (Låda quit half-way) can always be recovered: revert it to any
  intact snapshot, or choose Keep Current Files… (after a warning that its disk may be
  inconsistent). The snapshot the revert was restoring can't be deleted meanwhile, and "Take
  Snapshot, Then Revert" is not offered (the files may be mixed, so they are never kept as a
  snapshot); this holds even when that snapshot was deleted outside Låda
- Leftover revert staging folders are removed whenever the VM list is read
- Snapshot Manager: its Take Snapshot button has its own accessibility identifier; the revert and
  delete confirmations have identifiers; Return on Base or "You are here" reaches the sheet's
  default button; the tree has the keyboard focus when the manager opens; a node's help shows its
  full name; Snapshot Manager… in the ⋯ menu follows the Snapshots panel (not offered before
  macOS is installed or while the installer downloads); a refused clone clears only its own alert
- The revert dialog says the changes since the snapshot the VM descends from are lost (not "since
  its last snapshot")

## [1.30.0] - 2026-12-13

### Added

- Folders in the Virtual Machines list: New Folder (named in place), rename, collapse, delete
  (its VMs move to the top level), per-folder VM and running counts, drag VMs onto a folder, out
  to "Not in a Folder" or above another VM to reorder, and Move to Folder / Remove from Folder in
  a VM's right-click menu; VM Overview groups its list by folder. Saved in `VMFolders.json`
  (in memory under the Mock Sandbox); deleted VMs leave their folder

## [1.29.0] - 2026-12-13

### Added

- Snapshot Manager (in a VM's ⋯ menu and its Snapshots panel), modelled on VMware's: a
  left-to-right fork tree from Base through every snapshot to "You are here", with lines drawn
  like the Node Graph's, selection by click or the arrow keys, and the selected snapshot's date,
  kind (disk only, or disk and memory), parent, followers, measured space (its own and shared) and
  note
- Snapshot actions: Take Snapshot… (name and note), Revert to… (keep the current state as a
  snapshot first, or discard it), Delete… (says the later snapshots are kept), Rename & Note…, and
  Clone to New VM… (a linked-clone style VM sharing the snapshot's disk blocks; on a volume
  without APFS clones it offers an explicit full copy)
- Snapshots panel on the VM page: the path from Base to "You are here", the number of snapshots
  and forks, and the space they use of their own
- Take Snapshot… in the VM list's right-click menu and the display window's toolbar

## [1.28.2] - 2026-12-13

### Fixed

- Snapshots of running VMs: when the VM can't be resumed afterwards, Låda says the snapshot was
  taken and the VM is still paused (an Activity warning, a note on the VM and an error with the
  reason) instead of reporting a failure or a silent success; a failed save says too when the VM
  stayed paused
- Pause, resume and shut down are refused while a VM's state is being saved (Force Stop still works)
- A revert that Låda couldn't finish (it quit or crashed half-way) is remembered: the VM can't
  start or take snapshots until it is reverted again, and leftover staging folders are removed
- Revert and clone refuse a snapshot missing the files its VM boots from (macOS: auxiliary storage
  and hardware model); a revert to a snapshot taken before a Linux VM's first start drops the EFI
  variables made later; a clone needs the snapshot's disk
- A snapshot list written by a newer Låda is refused, not rewritten in the older format
- A full copy (clone on a volume without APFS clones) keeps a sparse disk sparse
- The Mock Sandbox writes its DNS settings to its own temporary config.toml, never the user's
  `~/.config/container/config.toml`

## [1.28.1] - 2026-12-13

### Fixed

- Activity log: a line cut off by a crash or a full disk no longer swallows the next entry: a
  line feed is added first, the chain continues from the last readable entry, and Verify reports
  the cut-off line as damaged instead of saying the log was changed. Verify reads under a shared
  lock, so another Låda's write can't land half-way through a check
- Default DNS for Containers: `[ container . dns ]` and quoted keys (`'nameservers'`) are edited
  in place instead of getting a second table or key; values with control characters are refused;
  a replaced line keeps its trailing `# comment`
- The DNS Domains and Default DNS cards share one restart note and one config.toml writer
  (symlink followed, permissions kept, atomic write)

## [1.28.0] - 2026-12-13

### Added

- Virtual machine snapshots (engine; the Snapshot Manager follows): a snapshot is an APFS clone
  of the VM's disk, NVRAM or auxiliary storage, identity files and settings, plus its memory state
  when taken while it runs or is paused (paused, saved, cloned, resumed). Snapshots live in the
  bundle's `Snapshots/` folder with a tree in `snapshots.json` (parent, name, note, date, state,
  and where the current state hangs)
- Revert to a snapshot (stopped or saved VMs): the caller always chooses between keeping the
  current state as a snapshot first and discarding it; files are staged first, so a failed revert
  changes nothing, and the VM keeps its name and Start at launch
- Delete a snapshot (the snapshots taken after it move to its parent), rename it and edit its note
- Clone a snapshot into a new VM: the disk and boot storage are APFS clones sharing their blocks,
  with a new id, MAC address and machine identity and no saved state; on a volume without APFS
  clones Låda refuses with the reason and makes a full copy only when asked
- Measured sizes of each snapshot and each VM: allocated blocks and the blocks only they use
  (APFS private size)
- Snapshot actions are recorded in Activity
- Duplicate no longer copies the original's snapshots (they hold its saved states)

## [1.27.1] - 2026-12-13

### Fixed

- Activity log: a stop between saving an entry and updating `activity-head` no longer makes
  Verify report the log as changed forever: the chain continues from the last saved line, a head
  one entry behind is repaired, and the head is written atomically (a cut-off end is still
  reported)
- Activity log: two Låda processes on the same log keep one chain: entries are appended with
  `O_APPEND` under a lock file, and the chain end is read from the file under the lock
- Activity log: a damaged line hides only that line, not the whole month; the Activity page,
  Load More and Export say which file couldn't be read, and Verify reports an unreadable file or
  folder instead of "empty"
- Activity entries store when the operation started (`startedAt`, CSV `started_at`) as well as
  when it finished
- Restart policies resume after the container system is started while a slow poll is running:
  a change refresh no longer marks the system running ahead of the full refresh that clears the
  suspension and runs outage recovery

## [1.27.0] - 2026-12-13

### Added

- Settings → System & Runtime → Default DNS for Containers (container 1.7.1+): nameservers,
  search domains and resolver options, validated, with a preview of the `[container.dns]` table
  Låda writes to config.toml (`nameservers`, `searchDomains`, `options`; `domain` and the rest of
  the file are kept) and Restart Runtime Services; greyed out with the reason on older runtimes

### Changed

- Tested on container 1.7.1: README compatibility table updated from the 1.7.1 release notes
  (Kubernetes cluster changes not supported, Time Machine exclusion, Kata 4.3.1 kernel), Mock
  Sandbox reports 1.7.1, and parser tests use output captured from 1.7.1
- The live Image Library preset check prints one result line per preset

## [1.26.1] - 2026-12-13

### Fixed

- Starting, stopping or restarting the container system (and installing the recommended kernel)
  updates the Dashboard, Settings, the menu-bar popover and every list at once, even while a
  background refresh is running
- Refresh buttons (menu-bar popover, Setup's Re-run Checks, an error's Retry) and the simulation
  switch no longer do nothing when a background refresh is running
- A container restart by a restart policy no longer puts back a container list older than a
  change you made meanwhile; VM Overview's disk space shows the newest measurement
- A refresh that started before a change now keeps updating disk space, properties, stats and
  ports, and drops only its lists

## [1.26.0] - 2026-12-13

### Added

- Activity is a persistent audit log: every finished operation is saved to
  `~/Library/Application Support/Lada/Activity/activity-YYYY-MM.jsonl` (folder 0700, files 0600,
  append-only, written off the main thread) with its time, category, result, redacted command,
  duration, correlation ID, macOS user name and Låda version; secrets are removed and the home
  folder is written as `~`
- Each entry holds the SHA-256 of the one before; **Verify Log** names the first entry that was
  changed or removed, or entries missing at the end
- Activity page: saved history newest first, 200 at a time with Load More, search, period
  (including a custom date range), category and result filters, and Export as JSON Lines or CSV
- Settings → General → Activity Log: Keep Activity For 30, 90 (default) or 365 days or Forever
  (older months are deleted when Låda opens), Show in Finder, and Delete Log… with a confirmation

### Changed

- Activity no longer starts empty after every launch and no longer drops entries past 250; the
  Dashboard and VM Overview keep showing this session's latest entries

## [1.25.3] - 2026-12-13

### Fixed

- A deleted image leaves the Images list at once: a background refresh that was running during the
  delete could keep the old list, so the image stayed until the next full refresh and deleting it
  again failed
- Every change Låda makes (containers, images, volumes, networks, container machines, registries,
  stacks, DNS domains, Reclaim Space, Settings' simulation switch) refreshes the lists once it's
  done, and a refresh that started before the change no longer puts back an older list
- VM create, duplicate, delete and install re-measure the disk space VMs take on VM Overview
  instead of waiting for the next full refresh

### Changed

- Sidebar: the Infrastructure group comes before Library
- Duplicate… is also in the Virtual Machines list's right-click menu and on each VM Overview
  row's right-click menu, suggests a name no other VM has, and says why it's unavailable

## [1.25.2] - 2026-12-13

### Fixed

- Configure… keeps what Låda changed while the sheet was open: saving no longer brings back a
  finished image download or drops the installer that was just attached
- VMs set to start when Låda opens start once per launch: closing and reopening the main window
  no longer starts VMs you stopped, and the VM Networks warning isn't repeated
- Network Map: a VM on NAT doesn't show an old address from a private VM network, and a VM with no
  network shows no address
- "Start after creating" off is stored with the VM, so Retry after a relaunch still leaves it
  stopped once its installer is attached
- Configure…: renaming a VM or changing Start when Låda opens is never blocked by a hardware
  check, and nested virtualization is checked with the Mac itself before its details are read
- New VM Network ends with a summary of what it will create (name, subnet, this Mac's address and
  internet access)

## [1.25.1] - 2026-12-13

### Fixed

- Configure… is disabled, with the reason, for a VM whose settings (config.json) can't be read,
  and its sheet closes if the VM is deleted while it's open (before, an empty sheet that couldn't
  be closed appeared)
- New VM Network: a problem with the name or subnet shows under that field; the hint says the Mac
  takes the first host address (x.x.x.1), the VMs' gateway
- A custom MAC address is neither checked nor stored when the VM's network is None

## [1.25.0] - 2026-12-13

### Added

- New VM wizard: a **Network** step (NAT, a private VM network on macOS 26 or later, or none;
  an automatic or custom MAC address, checked against the other VMs) and an **Options** step
  (display presets or a custom size, Retina for macOS guests, speaker and microphone, Start after
  creating, Start when Låda opens, nested virtualization where this Mac supports it, console log,
  sparse or full-size disk with a free-space check). The wizard now has six steps, and Review
  lists every choice.
- **Configure…** on a VM's page, in the VM list's right-click menu and on each VM Overview row:
  the VM's settings in the wizard's sections. Stopped VMs can change everything but the disk; a
  saved state allows only the name and Start when Låda opens; running VMs show their settings
  read-only. Problems show under the field they concern.
- **Settings → VM Images → VM Networks:** the private VM networks with their subnet, gateway,
  mode and the VMs that use them; New VM Network… and Delete (refused while a VM uses it, naming
  the VMs)
- The VM page's settings list shows the network, MAC address, display density, audio, startup
  and advanced options

### Fixed

- A Linux VM whose installer was detached can have its settings changed (before, saving asked
  for the installer ISO)

## [1.24.2] - 2026-12-08

### Fixed

- Private VM networks: Låda now gives macOS the network's gateway address (its first host, which
  is the Mac) instead of the subnet address. Before, a VM on a private network started and lost
  its network a moment later.
- A VM whose network connection drops while it runs now says so: its page shows "lost its
  network" with macOS's reason, and Activity records it as a failure
- Network Map: a private VM network with internet access shows its gateway; host-only networks
  show none (their guests get no router)

## [1.24.1] - 2026-12-08

### Fixed

- Virtual machines set to start when Låda opens start in the background: the setup wizard,
  refreshing and the update check no longer wait for them
- Network Map: a VM on a private VM network doesn't show an old NAT address that lies outside
  that network's subnet
- A duplicated VM's disk is listed as sparse (it is a clone sharing the original's blocks, not a
  preallocated disk)

## [1.24.0] - 2026-12-08

### Added

- Virtual machines (engine for the coming wizard and Settings options): each VM's settings now
  hold a network mode (NAT, none, or a Låda private VM network), a custom MAC address, a Retina
  display for macOS guests, a speaker and a microphone, Start when Låda opens, attaching the
  Linux installer, nested virtualization (Linux, on Macs that support it), a serial console log
  (`console.log` in the VM's bundle, kept under 5 MB) and a full-size disk (reserved at
  creation, refused when the disk hasn't that much free space). VMs made by earlier versions
  start exactly as before.
- Private VM networks (macOS 26 or later): stored in
  `~/Library/Application Support/Lada/VMNetworks.json`, each with a name, an IPv4 subnet (a
  private range from /16 to /29 that overlaps no container network or other VM network) and
  internet access on or off (host-only). Låda creates the network when the first VM on it
  starts and releases it when the last one stops. The Network Map shows VMs on a private network
  in that network's own zone.
- New VMs get a speaker (VMs made before keep having none). The app asks for microphone access
  only when a VM with a microphone starts.
- VMs set to start when Låda opens are started after launch (at most two macOS VMs, and none
  while an update installs); each one that can't start is listed in Activity with the reason.
- A custom MAC address is refused when it is malformed, all zeros, multicast, broadcast or used
  by another VM; a duplicated VM gets an automatic one.

## [1.23.1] - 2026-12-08

### Fixed

- Network Map: dragged networks and workloads stay where you put them when containers, networks
  or Hide Stopped change the automatic layout (positions are now kept on the map, not as offsets
  from the automatic places; positions saved by 1.22 and 1.23.0 are not used). Re-arrange
  clears them. Saved positions are tidied only after a refresh that listed every container,
  network and container machine. A press that moved away and back is a drag and opens nothing.
- Networks: opening a network from search or the Node Graph while the Map shows switches to the
  List with that network selected
- Virtual machines: a VM that starts gets its address on the map and on VM Overview once macOS
  hands out its lease (read again after 2, 5, 10 and 20 seconds until it shows)
- Virtual machines: Shut Down of a paused VM is refused while an update installs (it would have
  resumed the VM); Save and Force Stop still work, and quitting for the update forces it off
- VM Overview: the image library's size and missing files are read off the main thread when the
  library changes; Needs Attention also shows without VMs; VM Disk Use shows "—" when the VMs
  couldn't be measured, and 0 for VMs when there are none; Start of a macOS VM is disabled, with
  the reason, while two macOS VMs run
- Node Graph: a cancelled drag can't make the next drag start from a stale place

## [1.23.0] - 2026-12-08

### Added

- VM Overview: a new page for the virtual machines (⌘4), laid out like the container Overview.
  Tiles show how many VMs run (and how many are saved), running macOS VMs of the two macOS
  allows, the CPUs and memory running VMs hold against this Mac's cores and memory, and the disk
  space VMs take (measured size of the VM bundles plus the image library). Needs Attention lists
  VMs downloading or waiting for their image (with the download's progress and Show), damaged VM
  bundles, and library images whose file is gone (with Locate…). The list of all VMs shows each
  one's state, OS, CPUs, memory and, while it runs, its address, with Start, Resume, Save, Stop
  and Open; New VM opens the wizard. Recent VM Activity shows the latest virtual machine
  operations. With no VMs the page offers New Virtual Machine…

### Changed

- Sidebar: the Workloads group is now called Containers, and a new Virtual Machines group holds
  VM Overview and Virtual Machines (which moved out of Infrastructure)

## [1.22.1] - 2026-12-08

### Fixed

- Networks: clicking List or Map switches the page right away
- Network Map and Node Graph: a dragged chip follows the pointer at every zoom level (it moved
  twice as far at 200 %), and a drag that was cancelled no longer makes the next one jump
- Network Map: dragging a workload never also opens it (a click opens, a drag moves); a stopped
  VM shows no address, and a VM's address appears or goes as soon as it starts or stops; leases
  that have expired in macOS's DHCP leases file are ignored, and only regular files are read
  (a FIFO or folder in their place can't stall the refresh)
- Network Map: a line that passes the wire of a network its workload isn't on hops over it, so
  it doesn't look attached
- Network Map: saved positions of networks and workloads that no longer exist are dropped when
  the map saves; the zoom buttons and zone drag handles have accessibility identifiers, and a
  workload's VoiceOver label includes its networks and addresses

## [1.22.0] - 2026-12-08

### Added

- Network Map: the Networks page has a List | Map switch (remembered). Every network is a
  coloured zone with its name, IPv4 (and IPv6) subnet and a wire, with a gateway pill ("gw .1 ·
  NAT") linked to Mac · Internet (internal networks have no link). Containers, container machines
  and virtual machines hang off the wire with a drop line labelled with their reported IPv4
  address on that network; a workload on two networks sits between the two zones with a line into
  each, and on three or more gets one line per wire. Låda's VMs are in a VM NAT (Låda) zone, with
  the address macOS's DHCP leases (`/var/db/dhcpd_leases`, matched by the VM's MAC address)
  report for a running VM. Networks a container names that no longer exist get a "network not
  found" zone. Hover a workload to highlight what it touches, hover a wire for the network's
  details, click to open, drag zones and workloads (positions remembered on this Mac), Hide
  Stopped, Fit, Re-arrange, zoom and pan
- Mock Sandbox: `nginx-ingress` is also on `backend-net` (192.168.65.3), and the running sample
  Linux VM reports 192.168.64.23

## [1.21.3] - 2026-12-08

### Fixed

- Install and Restart: a virtual machine can't be started or resumed while the update installs
  ("Låda is installing an update; start the VM after it restarts."), and one that is running
  anyway right before the restart gets the Save / Stop question again; Cancel keeps Låda open with
  the new version installed

## [1.21.2] - 2026-12-08

### Security

- Updater: the install (moving the update next to Låda and checking it again) runs off the main
  thread, and the staged copy is refused when it is a symlink or holds a symlink that leads out of
  it; symlinks in an update are resolved through the file system (chained links included), and one
  that doesn't resolve is refused
- VM image library: entries in `library.json` whose file name leaves the library folder (empty,
  with a `/`, or starting with `.`) are dropped on load, and Delete removes only a regular file
  directly inside the library folder (or an adopted restore image's `.ipsw` file)
- VM image downloads: `download.fedoraproject.org` is no longer an allowed or mirror-handing host
  (Fedora images come from `dl.fedoraproject.org`); only `cdimage.debian.org` hands out mirrors

### Fixed

- Retry on a waiting macOS VM uses the current build when the old image's library file is gone
- Activity: the Container Machines filter no longer also shows Virtual Machines events; events
  logged as "Machines" by earlier versions still show under Container Machines
- A refused VM image redirect is reported as such, not as "The server answered 302"
- Update download progress no longer steps back from 100% to 99%
- The New VM wizard and the VM Library show an image from a rebuilt library index as downloaded,
  and offer Download again when its file is gone

## [1.21.1] - 2026-12-08

### Security

- Updater: Install and Restart verifies the downloaded app again, in full (bundle identifier,
  version, strict code signature, Developer ID team and notarization), after moving it to the
  staging folder and right before it replaces Låda, so a copy changed in the temporary folder after
  the first check is refused and deleted. Only an app this session verified can be installed
- Updater: `LadaUpdate-<UUID>` folders left in the temporary folder by earlier sessions are deleted
  at launch (real folders with that exact name only; symlinks and files are left alone)
- VM image downloads stop and delete the partial file once the server sends more than the image's
  known size, or more than 20 GB (Linux) / 40 GB (macOS) when no size is known
- SECURITY.md describes what the updater and the VM image downloads trust

### Fixed

- Retry on a macOS VM waiting for its image works again after Apple's current build changed: it
  waits for the catalog's image of the same macOS version (else the current macOS) instead of
  failing with "Refresh the image list"; when nothing can stand in, it says to delete the VM and
  create it again
- Activity no longer reports "Created … and installed macOS / started its installer" for a VM that
  was deleted while its image downloaded
- After a failed relaunch the update sheet says the update is installed and to quit and open Låda
  again, instead of "Låda is unchanged."
- A refused or finished install now always deletes its `LadaUpdate-*` folder (it was left behind
  once the app had been moved out of it)
- README and the VM Library's servers note: Fedora images come from `dl.fedoraproject.org`; only
  Debian sends downloads to mirrors
- Node Graph controls take their accessibility identifiers from `AccessibilityIdentifiers`
- Snapshots set the sidebar, density, accent and appearance choices explicitly, so stored values
  don't change the PNGs

## [1.21.0] - 2026-12-08

### Changed

- **Compose Stacks** and the **VM Library** page use the Image Library's card design: the same
  adaptive grid of cards with a title, one badge, a two-line description, one meta line and the
  action at the bottom right
- Compose Stacks: templates and recently opened compose files are cards under **Templates** and
  **Recent**, with a search field and a Show filter (All, Templates, Recent); each card shows the
  number of services and the host ports its compose file publishes, and **Open** opens it. The
  editor tabs are unchanged
- VM Library: images are cards grouped under **macOS**, **Linux** and **Custom**, with a badge
  (Downloaded, Downloading 42% with a progress bar, Not available right now), the version, size and
  architecture, and one button (Download, Use for New VM…, Cancel, Retry) whose arrow holds Delete,
  Show in Finder and Copy URL. The page has a title and description like the other pages.
  **Settings → VM Images** keeps its compact list
- **Use for New VM…** on a downloaded image opens the New VM wizard on Virtual Machines with that
  image chosen
- Image Library: a card's Pull or Deploy button without other tags is a plain button, with no
  empty arrow

## [1.20.0] - 2026-12-08

### Added

- Virtual Machines: an image library in `~/Library/Application Support/Lada/VMImages/` keeps
  downloaded installer images for reuse; macOS restore images downloaded earlier are added to it
  automatically
- Virtual Machines: Låda can download Ubuntu, Fedora and Debian installer ISOs and older macOS
  restore images itself, resumes interrupted downloads when the server allows it, and keeps an image
  only after it matches the published SHA-256 (Linux) or Apple's SHA-1 (macOS)
- Virtual Machines: add your own .iso, .img or .ipsw to the library; it is used where it is, not copied
- Virtual machines can be created while their installer image downloads: the VM shows the
  download's progress, then installs macOS or starts Linux with the image attached (and opens its
  window). If the download stops, the VM waits with Retry and Delete; it never starts without its
  image. Several VMs can wait for one download; Cancel Download says how many others use it
- **New VM wizard**: creating a virtual machine is now a four-step wizard (System, Resources,
  Sharing, Review) with the steps in a sidebar; Next stays disabled until the step is valid and a
  plain-words line says why, and finished steps can be clicked to go back
- The wizard's System step lists installer images for Linux and macOS (including older macOS
  versions this Mac can run), each marked Downloaded, In library, Download (with the size the
  server reports) or Not available right now, plus "Add a custom ISO…" / "Add a custom .ipsw…";
  choosing an image that isn't downloaded yet creates the VM at once, and the review says what will
  be downloaded first ("Downloads 16.8 GB first, then installs macOS")
- **VM Library** page (sidebar → Library): every installer image Låda offers or keeps (Ubuntu,
  Fedora, Debian, macOS restore images and your own ISOs/.ipsw files) with its status and size,
  Download, Cancel, Retry, Delete, Remove, Locate… for a moved custom file, Add Custom Image…, the
  space the library uses and Show in Finder. The same list is in **Settings → VM Images**
- Deleting an image a virtual machine still uses as its installer warns and names the VMs
- A macOS restore image kept from earlier that a later download duplicates is marked as a duplicate
  and can be deleted
- Navigate → VM Library (⌘⇧I); the page is in the ⌘K palette and can be the landing page

### Changed

- The sidebar has a **Library** group (Image Library, Compose Stacks, VM Library) that folds away
  with a click on its heading; Låda remembers whether it is open. Folded, the heading is
  highlighted when the open page is inside it
- The top bar shows Låda's icon and name at the left and the Search everything field at its right
  end; the grey window title is gone and the sidebar starts straight with its sections
- Search results open under the search field and line up with its right edge
- The Machines page is now called **Container Machines** (sidebar, ⌘K, search, menu, Activity
  filter, New Container Machine sheet); a landing page saved as Machines still opens it

### Removed

- The "Latest from Apple / Local .ipsw file" switch in the create VM sheet (the image list replaces it)

### Fixed

- With the image list offline, a downloaded Linux image no longer shows twice in the New VM wizard
- README and view snapshots show the sidebar again (it rendered empty after the top bar change)

## [1.19.0] - 2026-12-08

### Added

- Node Graph: **Hide Stopped** in the header hides stopped containers and machines, together with the
  ports, IP addresses and Mac folders only they used; images, networks, volumes, subnets, registries
  and stacks stay, and the nodes that remain keep their places

### Changed

- Node Graph: a stopped container or machine is greyed out (grey icon and circle, grey outline,
  "Stopped" in its caption) instead of keeping its type colour

## [1.18.1] - 2026-12-08

### Fixed

- Updates: if installing or reopening the update fails, Låda says so in plain words and asks about
  running virtual machines at Quit again (before, VMs started afterwards were ended without the
  Save / Stop question); a failed install is never offered again without a new download
- Updates: Install and Restart runs once; while virtual machines are saved or stopped the prompt
  shows "Installing…" with the button disabled
- Updates: progress in the prompt is shown with a spinner instead of a warning; a dropped
  connection during the download is logged as "Not Downloaded", not "Refused"; a copy moved to a
  read-only place after the download says why it can't install
- Tests and snapshots no longer store a real update-check time

## [1.18.0] - 2026-12-08

### Added

- Check for updates: at every start (after the first refresh) and from **Låda → Check for Updates…**,
  Låda asks GitHub for its latest release, downloads a newer one in the background and offers
  **Install and Restart** once it is signed with Låda's Developer ID and notarized by Apple; the
  release notes are shown as plain text, first 20 lines
- Running virtual machines get the same Save / Stop / Cancel question before an update restarts Låda
  as before quitting; Cancel installs nothing
- When this copy can't replace itself (development build, a read-only place such as the disk
  image, a folder you can't change, no Developer ID), the prompt offers **View Release** instead
- Settings → General → Updates: "Check for Updates at Startup" (on by default), **Check Now**, the
  last check time and the download's progress; update results appear in Activity under "Updates"

## [1.17.2] - 2026-12-08

### Fixed

- Security: a downloaded update is trusted only if it meets one code requirement that ties Låda's bundle identifier, a Developer ID certificate issued to the running app's team and notarization together (the team field alone is no longer trusted); an unpacked update with a symlink pointing outside it is refused; a refused redirect says so in plain words

## [1.17.1] - 2026-12-08

### Added

- Groundwork for checking for updates (not visible yet)

## [1.17.0] - 2026-12-08

### Changed

- Image Library cards are calmer: name, description and one line (`★ stars · pulls · :port`, plus
  "Pulled" when the image is already on this Mac), with Pull and Deploy at the bottom right; the
  arrow on each button picks another tag instead of a tag picker on every card
- The OFFICIAL badge, category subtitle, architecture chips and "Ports:" label are gone; badges show
  only when informative: "Verified" for verified publishers and "amd64 only · slow" for images
  without an arm64 build
- Image Library header: search, Filter and Sort share one row, category chips sit below

## [1.16.5] - 2026-12-07

### Fixed

- Every view snapshot (not only the README ones) shows the sample Mac’s chip, cores and memory in This Mac

## [1.16.4] - 2026-12-07

### Fixed

- This Mac: the signing row is headed "Virtualization signing"; its icon and text say whether the
  build is signed, so VoiceOver no longer reads a double negative
- The README's Virtual Machines screenshot comes from `testReadmeScreenshots` with a fixed sample
  Mac, so it shows neither the unsigned-build warning nor the hardware of the Mac it was taken on

## [1.16.3] - 2026-12-07

### Fixed

- This Mac: the virtualization row now reads "Not signed for virtualization" when the build lacks
  the entitlement, instead of a heading that said the opposite of its warning
- README screenshots refreshed, with Virtual Machines added

## [1.16.2] - 2026-12-07

### Fixed

- A container with a restart policy is restarted again after it crashes following Låda's own
  Restart, and Auto-start no longer skips it: a successful Restart now ends the stop request
- Virtual machines: two shared folders with the same name next to one called `<name>-2` no longer
  get the same share name, which stopped Låda when the VM started
- Start Missing Services skips services that are already running before checking their
  dependencies, so a running service is no longer held up or marked failed by a `service_healthy`
  wait
- An optional (`required: false`) Compose env file that isn't UTF-8 text is skipped with a note
  instead of stopping the deploy
- Virtual machines: refreshing the list during a macOS download keeps it Downloading with its
  progress, so Start and Delete stay unavailable until it finishes
- CPU from `container` 1.7.1+ (`cpuUtilization`) is read as cores used, as upstream documents it,
  and shown as a share of the container's CPUs (it was shown as a tiny percentage)
- Reclaim Space deletes stopped containers through the same path as Delete, so their restart
  policies go with them

## [1.16.1] - 2026-12-07

### Fixed

- Security: a mount source, target or volume name containing `,`, `=` or a control character (and
  a tmpfs option containing `,` or a control character) is refused everywhere: in the container
  create wizard, in compose files (a plain-words problem in the stack preview; the entry isn't
  applied) and in the service form. Before, a compose entry such as
  `data:/x,type=bind,source=/Users/me/.ssh` could add its own `--mount` options and mount another
  folder without asking
- Security: a stack's bind-mount sources are resolved once; the outside-folder check sees exactly
  the paths that get mounted. Right before each service starts, Låda checks again that every source
  is still the same real path and is inside the stack's folder or was allowed, and doesn't start
  the service otherwise
- Editing a service in the stack builder writes its short `ports:`/`volumes:` items at the same
  indent as the long-syntax items it keeps, so a file that indents lists at the key's level stays
  valid YAML

## [1.16.0] - 2026-12-07

### Added

- Virtual Machines: a new section that runs Linux and macOS virtual machines on Apple's
  Virtualization framework, each in a window of its own
  - Linux installs from an ARM64 ISO, with shared folders, Rosetta for x86-64 programs and
    clipboard sharing; Låda shows the commands to mount them in the guest
  - macOS installs from Apple's latest restore image (downloaded with progress) or a local .ipsw
  - Save state and resume, shut down, force stop, duplicate (an instant APFS clone) and move to the
    Trash; damaged virtual machines are listed with the reason
  - When you quit with virtual machines running, Låda asks whether to save or stop them
- This Mac: a panel in Settings and in Virtual Machines showing the chip, macOS, the container
  runtime and which virtualization features this Mac supports, with the reason when one isn't
- `Scripts/sign-debug.sh` signs debug builds with the virtualization entitlement

## [1.15.3] - 2026-12-07

### Fixed

- Bind mounts in a compose stack that point outside the compose file's folder (`../`, absolute or
  `~` paths, or links that lead out) are listed with the other outside files and need Allow before
  the stack starts. In a compose file that was never saved, every absolute or `~` bind mount needs
  Allow, and a relative one is a plain-words problem. Relative bind mounts (`./data`) now resolve
  against the compose file's folder, as in Compose
- Editing a service in the stack builder keeps long-syntax `ports:` and `volumes:` entries
  (`target:`/`published:`, `type:`/`source:`/`target:`), port ranges and anonymous volumes as they
  were written, instead of deleting them. They are listed as not applied in the stack preview
- An optional env file (`required: false`) that isn't a regular file or is over 1 MB is skipped
  with a note in the stack log instead of stopping the start

## [1.15.2] - 2026-12-07

### Fixed

- Vulnerability scanning no longer lets Trivy contact its maker: both the scan and Update Database
  pass `--skip-version-check` and `--disable-telemetry`. Offline also passes `--skip-java-db-update`.
  The Settings text and the 1.15.0 note are corrected: scans download and refresh the vulnerability
  database from the internet (unless Offline), and the scanner image is pulled once
- Reclaim Space never lists the `lada-trivy-cache` volume or the configured scanner image
- A scanner container that times out or fails is stopped by name, not only when you cancel
- Scan for Vulnerabilities appears in Images as soon as scanning is turned on in Settings

## [1.15.1] - 2026-12-07

### Fixed

- Compose health checks can no longer hang or crash a stack start: `interval` and `timeout` of 0,
  negative or longer than 24 hours (and `retries` outside 1–100) fall back to Compose's defaults
  (30s, 30s, 3) with a warning in the stack preview. Probes are at least a second apart, and one
  service's wait is capped at 30 minutes
- A stack start can be cancelled (Cancel next to Starting…); services already started keep running
- Env files, build contexts and Dockerfiles outside the compose file's folder (absolute, `~` or
  `../` paths, or links that lead out) are listed in the stack preview and the stack log, and Start
  asks before it reads or builds them
- Env files must be regular files of at most 1 MB, so a device such as `/dev/zero` can't stall Låda
- Editing a service in the stack builder keeps the keys Låda doesn't apply (`restart`, `secrets`,
  `deploy`, `build: target`, `depends_on` `restart: true`, a disabled healthcheck, service
  `networks` settings and others) as they were written, instead of deleting them
- Deleting a stack also deletes its `<project>_default` network when Låda created it and no
  container uses it any more

## [1.15.0] - 2026-12-07

### Added

- Opt-in vulnerability scanning of images with Trivy (Settings → Advanced → Vulnerability Scanning,
  off by default). Turning it on pulls the scanner image (default `docker.io/aquasec/trivy:latest`,
  changeable) and Trivy's vulnerability database from the internet; the image itself never leaves the Mac
- Images get **Scan for Vulnerabilities** (image detail and row menu, only while scanning is on).
  Låda saves the image to a private temporary folder, runs the scanner in a throwaway container
  (`--rm`, label `com.lada.role=scanner`, read-only mount, a `lada-trivy-cache` volume for the
  database), shows "Saving image…" and "Scanning…", and deletes the folder afterwards, also on
  failure or cancel. Cancelling stops the scanner container
- The scan sheet shows Critical / High / Medium / Low / Unknown counts as filter chips, a text filter,
  and a table with the version that fixes each finding. A report with no findings reads "No known
  vulnerabilities found"
- **Offline (skip database update)** setting and an **Update Database** button

## [1.14.0] - 2026-12-07

### Added

- Compose stacks read and apply more of the Compose file: `entrypoint` (string or list), `env_file`
  (string, list or long form with `required: false`), `labels` (map or list), `user`, and
  `build:` in its long form (`context`, `dockerfile`, `args`)
- `env_file` paths are resolved against the compose file's folder. The `.env` format supports
  comments, an `export` prefix and single or double quotes. `environment:` values win over the
  file's. A missing file, or a relative path in a compose file that was never saved, stops the
  start with a plain-words problem before anything is created
- `healthcheck` (`test` as `CMD`, `CMD-SHELL` or a string; `interval`, `timeout`, `retries`,
  `start_period`) and `depends_on` with `condition: service_healthy`: Låda runs the test inside
  the dependency with `container exec` every interval, up to `retries` failures after the start
  period, and starts the dependent service only once it passes. `CMD-SHELL` and string tests run as
  `sh -c` inside the container
- Services with `build:` are built first and tagged `<project>-<service>:latest` (or their
  `image:`), then started from that image
- Each stack gets its own network, `<project>_default`, on macOS 26 and later. On older macOS, or
  when services of the stack already run on another network, the stack uses that network and the
  stack log says why
- Keys Låda doesn't apply (for example `restart`, `privileged`, `secrets`, `configs`) are listed in
  the stack preview and the stack log instead of being dropped silently

### Changed

- Named volumes no longer get a fixed 2 GB size: a size is passed only when the compose file gives
  one (`driver_opts: size:`), otherwise the runtime's default applies

### Fixed

- A named volume that can't be created is now shown in the stack log and stops the start, instead
  of being ignored
- Removing a service from a stack also removes its long-form `depends_on` entries (with their
  `condition:` lines) from other services

## [1.13.4] - 2026-12-07

### Fixed

- Reclaim Space with "Remove all unused images" no longer lists the runtime's own images: the init
  image every container VM boots from (`ghcr.io/apple/containerization/vminit`), the builder image
  (`container-builder-shim/builder`, also the one configured in the runtime's build and vminit
  properties) and anything else under `ghcr.io/apple/containerization/`, whatever the tag
- Reclaim Space deletes images by reference only, never by digest
- Command palette: Start all and Stop all now ask inside the palette, before it closes, so the
  confirmation is always shown

## [1.13.3] - 2026-12-07

### Changed

- When the container system goes down without a stop from Låda and comes back, Låda starts the
  containers that were running before and have a restart policy (Always, Unless stopped or On
  failure), unless you stopped them in Låda. This is noted in Activity and doesn't count toward the
  crash-loop limit. Stopping or restarting the system from Låda still leaves containers stopped

### Fixed

- While a listed container has a restart policy, Låda opts out of App Nap
  (`ProcessInfo.beginActivity`), so macOS doesn't slow its background checks and restart timers
  when it is hidden. It opts back in when no container has a policy

## [1.13.2] - 2026-12-07

### Fixed

- Restart policies: every stop, kill, restart and delete in Låda now goes through one place that
  tells the restart supervisor. Before, a delete from a container's row or detail, a stack
  redeploy and a Dockerfile redeploy could be seen as a crash and restarted. A kill with HUP, USR1
  or USR2 no longer counts as a stop
- Stopping or restarting the container system (Settings, Restart Services) no longer restarts
  every container with a policy as if it had crashed when the system comes back
- Policies of containers that no longer exist are dropped after a full container list. A new
  container with an old container's name no longer inherits its policy, because the policy records
  the container's creation date. Låda keeps checking in the background only while a listed
  container has a policy, and then only runs `container list`
- An unreadable `restart-policies.json` is kept as `restart-policies.json.corrupt-<date>` and
  reported in Activity instead of being overwritten, and a failed save is reported in Activity
- A poll during a restart in progress no longer counts as another crash. Builder and machine
  containers are never restarted. Auto-start waits for the container system when it isn't up yet
  at login. A restart policy together with `--rm` is refused. Open at Login explains when macOS
  can't find Låda's login item

## [1.13.1] - 2026-12-07

### Fixed

- Reclaim Space now deletes exactly the items it lists, one command each (`container delete`,
  `image delete`, `volume delete`, `network delete`), instead of `prune` commands that could remove
  stopped machines or the builder that the list never showed. Machines and the builder are never in
  the list, but still count as using their images, volumes and networks
- Reclaim Space reads the lists again before deleting and skips, and reports, anything that is no
  longer unused. Disk usage before and after comes straight from `system df` and reads "not
  available" when the runtime does not report it. Cancel is disabled while it runs
- Command palette: Start all and Stop all ask for confirmation, also when picked from recent actions

## [1.13.0] - 2026-12-07

- Restart policies (No, On failure, Always, Unless stopped), set in the create wizard or a
  container's Overview and kept in `restart-policies.json` in Application Support. `container`
  1.6.1 has no `--restart` flag, so Låda restarts a container itself when it goes from running to
  stopped without a stop from Låda, after 2, 4, 8, 16, 32, then 60 seconds. After 5 restarts in
  10 minutes it stops trying and says so in Activity. Stops, kills, restarts and deletes made in
  Låda (one container, several, a stack, the menu bar, the palette) are never undone. The runtime
  reports no exit code, so On failure works like Always, and the picker says so. While a container
  has a policy, Låda keeps checking containers when it is in the background
- When `container run --help` lists `--restart` (checked once per CLI version), the create wizard
  passes the policy as `--restart <policy>` and Låda leaves that container to the runtime;
  without it, `--restart` stays blocked
- Settings → General → Startup: Open Låda at Login (`SMAppService`; shows "Approve in System
  Settings › Login Items" with a button when macOS waits for approval) and Auto-start Containers
  When Låda Opens (Always, and Unless stopped unless you stopped it in Låda)

## [1.12.0] - 2026-12-07

- Reclaim Space wizard (Overview's disk card and Settings → Advanced): lists the stopped
  containers, unused images (dangling only, or every unused one), volumes no container mounts and
  networks no container uses (never `default`), worked out on the Mac because the runtime has no dry
  run. You pick the kinds, see each command, run them and get `system df` before and after. A stopped
  container still holds its image, volumes and networks, so those are removed on a second run; if
  some container reports no mounts, no volume is listed
- Command palette (⌘K): one box for pages, resources and actions (new container, pull image,
  reclaim space, start or stop all, start, stop, restart or open a terminal for a container, build
  image, new stack, settings). Letters can be skipped ("stp ng" finds "Stop nginx-ingress"), the
  selected container's actions come first, and an empty box shows your recent actions

## [1.11.0] - 2026-12-07

- Settings → Resources & DNS: a DNS Domains card lists the local domains (`container system dns
  list`) with Create…, Delete and Make Default. Create and Delete need administrator rights: Låda
  opens Terminal, which runs `sudo container system dns create|delete <name>` (the name is checked
  first), then checks the list every 2 seconds for up to 90 seconds and reports the result
- Default DNS domain: Make Default writes only the `[dns] domain` key of the runtime's
  `~/.config/container/config.toml` (`$XDG_CONFIG_HOME/container/config.toml` when set), leaving
  every other line as it was, and offers Restart Runtime Services. A symlinked file is edited at
  its target with its permissions kept, CRLF line endings are kept, and a file that sets `dns` in
  another form (dotted key, inline table, quoted header) is left alone with the lines to change
  by hand
- Stacks: "This template needs a DNS domain" with a Fix button when services reach each other by
  name and no default domain is set
- Errors: a fixed set of rules explains common failures in plain words with fix buttons (create a
  DNS domain, start the container system, start the builder, pull a missing image, find a free
  host port)
- Hints that still said `container system property set dns.domain` (removed in container 1.0.0)
  now point to the DNS Domains card

## [1.10.0] - 2026-12-07

- Containers: a Kill submenu (TERM is the default; INT, HUP, USR1, USR2, QUIT; KILL as a separate
  destructive item) in the right-click menu, the inspector's More menu and the bulk bar. The
  inspector header gains a More menu, and the container table gets a right-click menu
- Containers: "Save as Image…" (`container commit`, runtime 1.6.0 or newer) with the image name
  checked before it runs, then the image list refreshes
- Inspect: a sheet with the runtime's own JSON (monospaced, with Copy) for containers, networks,
  volumes and images
- Overview: Start, Stop and Delete on the BuildKit builder card. Start passes CPUs and memory only
  when the runtime reported them for an existing builder; otherwise `config.toml` `[build]` applies
- Runtime 1.7.1: the CPU share from `container stats` (`cpuUtilization`) is used when the runtime
  reports it; older runtimes keep the computation from CPU time deltas. README compatibility table
  lists the 1.7.1 release-note changes
- Networks: an internal network (`--internal`) now says that outbound TCP still works on container
  1.7.1 and older (apple/container #2062), in the create sheet and on the network's detail
- Dockerfile editor: an "Advanced build options" section with build arguments, target stage
  (named stages from the Dockerfile), no cache, pull, labels, secrets (file or environment
  variable), SSH forwarding and output
- Registries: "Log In Again" uses the password saved in the Keychain, and opens the login sheet
  with the server and user filled in when none is saved
- Housekeeping: `.gitignore` brought up to the standard baseline

## [1.9.0] - 2026-12-07

- Charts: a new look everywhere (Overview, container and machine Performance). A thin straight
  line between the measured samples (no smoothing) over a soft fade, faint solid grid lines with
  the values on the left, a time axis with ticks underneath, and a dot on the latest value.
  Short histories label only the times that differ, instead of "now" three times
- Disk rings and bars match: a thinner ring on a faint track, slim capsule bars, and the
  Overview's container memory meter uses the same style. The chart look lives in one place
  (`NordicTheme.ChartStyle`, `NordicMeterBar`), and the Overview's disk ring now reuses the shared
  `NordicDonutChart`
- README screenshots refreshed

## [1.8.4] - 2026-12-07

- Stacks: a Compose `command:` written as a list (`- npm` / `- start` on separate lines) was
  ignored, so the image's default command ran instead; YAML lists such as `['npm', 'run', 'dev']`
  or `[sleep, 10]` were split into broken words. Both now work, and the stack builder writes them
  back as one quoted command line
- Containers: starting several containers (bulk Start, a stack's ▶) cleared each failure when the
  next container started; failures are now collected and shown together. Stack members start in
  `depends_on` order (new stacks record it in a `com.lada.compose.depends_on` label; older ones
  start databases and caches first), and a stack's ■ carries on past a container that fails to stop
- Containers: the Logs tab now starts its live tail when the selected container is started (and
  stops polling when it stops); it used to keep the state from when the container was selected
- Images: "In Use" and the delete warnings counted containers on any tag of the same repository
  (`postgres:16` showed as used by a `postgres:18` container); only the same image or digest
  counts now
- Lists refresh after a failed action too, so a batch that failed part-way shows what did change
- Chart history and stats of deleted containers are dropped, so a new container with an old name
  starts a fresh chart
- Command output: the last chunk could be appended before an earlier one when a process exited,
  which could corrupt large JSON listings; reads are now kept in order
- Registries: if the login worked but the Keychain copy of the password couldn't be saved, Activity
  now says so instead of ignoring it

## [1.8.3] - 2026-11-12

- README: shows the current version, a "What's new" section and the screenshots in a captioned grid

- SwiftLint clean: redundant enum raw values removed, `for … where` loops, the PTY code says
  controlling/terminal side instead of master/slave (also in two error messages). Two rules are off
  with reasons in `.swiftlint.yml` (SwiftUI trailing closures; lossless output decoding on purpose)

- SwiftLint (`.swiftlint.yml`; naming and size rules off for the existing code); CI runs it before
  the tests

## [1.8.2] - 2026-11-03

- Tests: the large-graph timing check is skipped on CI (shared runners took 1.05–1.38 s against
  its 1 s budget, failing every push); it still runs strictly on local builds.

## [1.8.1] - 2026-11-03

- Containers: selecting a stack row selects its containers too, and deselecting it deselects
  them; deselecting one container drops the stack's own tick. A stack with just its own
  containers still opens the stack summary instead of the bulk panel

## [1.8.0] - 2026-11-03

- Containers and Images: select several rows with the new checkboxes, ⌘-click, ⇧-click or ⌘A,
  then start, stop or delete them together (Images: delete). A selected stack row counts as all
  its members. The toolbar and inspector switch to the selection's count and actions; every item
  is attempted, one Activity entry records the batch, and failures name the items and reasons.
  Running containers and images still in use are force-deleted only after a confirmation that
  says so
- Containers: the row actions sit in four fixed columns (terminal · start · stop · delete) on
  every row, greyed out where they don't apply, so each icon lines up straight down the list;
  stack rows use the same start and stop columns

## [1.7.2] - 2026-11-03

- Node Graph: a node stayed highlighted and every other node dimmed, as if selected, and clearing
  the selection seemed to do nothing. The hover handler was attached after `.position`, so each
  chip's hover area was the whole canvas. Hover, click and drag now respond on the chip only,
  and leaving the canvas ends any hover
- Node Graph: hovering only outlines a node; the info card and the dimming of unrelated nodes
  follow a click, so moving the pointer no longer makes the graph blink. The card sits in the
  top-right corner instead of over the nodes
- Node Graph zoom scales the node chips with the distances between them (chips used to stop at
  55%–115%, so zooming spread them apart or piled them up), and pinching zooms around the
  pointer instead of the middle of the view

## [1.7.1] - 2026-11-03

- Release packaging uses the notarytool keychain profile `LadaNotary` by default (was
  `MySpacesNotary`, left over from another project); override with `LADA_NOTARY_PROFILE`

## [1.7.0] - 2026-11-02

- Compose `mem_limit:` and `cpus:` are honoured (and written back by the stack builder); before,
  every stack service got the default memory and CPUs. Metabase gets 2 GB, which its JVM needs
- New templates were run on container 1.6.1. Without a default DNS domain, services can't find
  each other by name: LAMP, Drupal, Matomo, MediaWiki, Uptime Kuma, RabbitMQ and Caddy keep
  running, while apps that exit when their database is unreachable (Ghost, Directus, Keycloak,
  n8n, Nextcloud, Joomla, Odoo, Metabase, Mongo Express) stop until a DNS domain is set
- Live stack test cleans up by container name (a successful start clears the Stacks screen, so
  it used to leave the started stacks behind)

- Stacks: 16 more templates for popular web stacks: LAMP (PHP + MariaDB + phpMyAdmin), MongoDB
  + Mongo Express, Ghost + MySQL, Nextcloud + PostgreSQL + Redis, Drupal, Joomla, Directus,
  n8n, Keycloak, Matomo, Metabase, Odoo, MediaWiki, Uptime Kuma, RabbitMQ and Caddy reverse
  proxy. Every image is pinned to a version with an arm64 build (checked against the
  registries); Prometheus and Grafana are pinned instead of `:latest`
- Compose `command:` now follows Compose: it replaces the image's CMD and keeps its ENTRYPOINT
  (init scripts run), and is split like a shell (quotes group words; list form supported).
  Before, the first word replaced the entrypoint and quoted arguments were split apart
- Dockerfile Editor IntelliSense: the completion list has a reference pane for the highlighted
  suggestion: what the instruction does, how it works, syntax, every parameter and flag (the
  one being completed is highlighted) and an example
- Node Graph is faster and easier to use: the graph is built once per inventory change instead
  of on every hover or drag frame, chips redraw only when their own state changes and no longer
  use a blur and shadow each, and the layouts use spatial grids (Fruchterman–Reingold's grid
  variant for force-directed). Build plus all five layouts for 332 nodes went from 3.7 s to
  0.76 s (debug build). Clicking empty space, Esc or the selection chip's ✕ now deselects
- Info tips open at once (no popover animation) in a lighter, more see-through frosted card

## [1.6.0] - 2026-11-02

- Node Graph (Infrastructure): every resource as a node (stacks, containers, machines, images,
  networks, IP addresses, subnets, volumes, Mac folders, ports, registries) with its own icon,
  linked by relationship (runs, attached to, has address, in subnet, mounts, publishes, member
  of, pulled from) and similarity (same image repository). Drag nodes, pan and zoom, hide types,
  and re-arrange with Force-Directed, Hierarchy, Radial, Circular or By Type layouts; hover for
  a node's configuration, double-click to open it
- Machines: a Containers-style inspector (Overview with live charts, Terminal with the machine's
  real login shell, Files, Logs, Settings with save-and-restart, Inspect), Open in Terminal.app,
  and state kept per machine. Machine data now comes from `machine inspect` (container ID,
  image, home mount, user), which `machine list` doesn't report; home mount was always shown
  as read-write before
- Universal search in the toolbar: finds containers, stacks, images, machines, volumes,
  networks, registries, Image Library presets and pages, with type, location and state, in a
  frosted panel (↑↓, Return, Esc). The old per-list filtering is gone
- Toolbar: New Container, Pull Image and Build Image removed (⌘N, ⇧⌘N and the menus remain).
  Refresh waits for a poll in progress and also reloads open logs, folders and stack logs
- Create Network, Create Volume, Create Machine and Log In to Registry redesigned on one sheet
  layout: icon header, sections, hints and ⓘ tips, live validation in the footer (duplicate
  names, overlapping subnets, sizes), command preview with Copy, and the new item selected
  afterwards. Network suggests a free subnet; Volume shows sizes against the Mac's free space;
  Machine offers common images and disables nested virtualization where unsupported;
  Registry explains where to get a token for well-known registries and warns about HTTP
- ⓘ info tips with hover cards on section headers, Settings controls, machine settings and
  sheets
- Dockerfile completion list is a frosted-glass panel with roomier rows and type labels
- Accent palette: seven new themes (Frost Cyan, Aurora Green, Aurora Violet, Lingonberry,
  Cloudberry, Birch Gold, Midnight Indigo), chosen from colour swatches. The accent now applies
  everywhere; several components always used Fjord Blue before
- Interface Density works: Compact uses smaller controls, tighter panels, shorter rows and a
  denser sidebar. Settings changes now update the whole window at once
- Settings → About: version, the runtime and this Mac, Copy Version Info, links and licences
- Versioning: `Scripts/bump-version.sh` updates Info.plist, the Xcode project, `AppVersion` and
  this changelog together; a test checks they agree
- Security: the Terminal.app launcher quotes every argument, so container or machine names and
  a custom CLI path can't inject shell commands

- Translucent window: the desktop and windows behind Låda show through, blurred, under a lighter
  Nordic tint; panels use a thinner glass so the frost is visible (Reduce Transparency makes both
  solid). Sections no longer stack extra copies of the backdrop
- Container inspector: a disk donut per container showing what its root filesystem image uses on
  this Mac and how much it can still grow (measured from the sparse `rootfs.ext4`, so it works
  for stopped containers)
- Dockerfile Editor: code completion while typing (instructions, then each instruction's
  arguments: images, build stages for `COPY --from=`, `ARG`/`ENV` variables, flags, ports,
  signals, earlier WORKDIRs and USERs, OCI labels), brighter text, and the code on the same glass
  as other panels instead of an opaque slab; header and inspector restyled to match Stacks
- Dashboard: Quick Actions removed; Active Containers, disk usage and recent operations pack into
  columns without gaps (masonry layout) and reflow to one column when narrow
- Performance: one 2-second poll loop feeds every chart (the dashboard and inspector no longer
  run their own stats loops); poll results only publish when they changed, `isRefreshing` no
  longer re-renders the window, telemetry history is published once per poll, and the drag-and-
  drop helper walks the view tree only when the section changes
- Files tab: fits the inspector at the default window size (it overflowed and clipped both
  edges), toolbar buttons fall back to icons when narrow, and the cached listing stays visible
  while it refreshes
- README: new screenshots and feature descriptions checked against the code (8-tab inspector,
  actual linter rules and templates, no Builds page or terminal quick-command bar)

- Dashboard: a hollow pie (donut) of the drive that holds the runtime's data, split into images,
  containers, volumes, other files and free space, with the free space in the middle
- Every panel uses the same frosted glass (Image Library cards and filter bar, menu-bar rows, drop
  overlays, chart hover readouts); small chips use one translucent chip style instead of opaque
  fills
- All tables share the Containers table design: transparent, no stripes, icon + semibold name,
  12 pt secondary columns, plain column titles. The Files tab is now such a table (Name, Size,
  Modified, Permissions, Owner) with double-click to open
- The code surface and backdrop are cool Nordic tones instead of warm beige, and the Dockerfile
  Editor highlights with a Nordic palette chosen for contrast in each appearance (re-applied when
  you switch light/dark)
- Stacks starts empty with two ways in: build your own (name it, then Add Service) or pick one of
  the template cards. The stack name is editable in the header. After a stack starts successfully
  (every service running) the window clears and shows a confirmation with Show in Containers; the
  compose file is remembered so Open in Stacks on the stack's group in Containers can reopen it. If
  any service fails, nothing is cleared
- Frosted-glass look: one calm Nordic backdrop (a soft fjord-to-sand gradient) behind every
  section, panels and cards in frosted material with a fine light edge and soft shadow, toolbars
  and headers in bar material, and a translucent sidebar. Terminal, code editors and logs stay solid
  for contrast; with Reduce Transparency the system makes the materials opaque
- Stacks is a stack builder: Add Service (and Edit/Remove on each service) opens a form for name,
  image (autocomplete or an Image Library preset with generated secrets), ports, settings, storage,
  start order and command, with a preview; saving writes only that service's block into the compose
  file (other text and comments are kept), and services typed in the Compose File tab appear under
  Services. Starting a stack keeps running if you leave the screen
- Containers groups each started stack under one collapsible row named after the stack (members by
  service name, "2/3 running", start/stop all); selecting it shows a stack summary. Collapsed groups
  are remembered
- Stack templates: added PostgreSQL + Adminer, Gitea + PostgreSQL, NATS + Valkey, Mailpit + private
  registry and Vault (dev mode); updated tags; passwords are generated each time a template is used
  (shared ones stay consistent). Templates & Files has New Empty Stack, Open Recent, Save and Save As
  and opens any `.yml`/`.yaml` compose file
- Fix: the WordPress template ran nginx instead of WordPress and pointed at the database by
  container name; it now runs `wordpress:php8.4-apache` against the `mysql` service
- Removed the Builds page; build images in the Dockerfile Editor (the toolbar's Build Image and the
  dashboard action open it)
- Stacks redesigned for clarity: a one-line explanation, the stack's state in words ("2 of 3
  services running"), Start / Stop / Remove next to it, and Services, Compose File and Logs tabs.
  Services is the default, with a three-step "How it works" guide until the stack is started
  (including whether services can reach each other by name) and cards that show the short image,
  start order, what each service waits for and its localhost ports
- Fix: the compose editor reset to the first template whenever you left Stacks, losing edits, and a
  file opened from the Dockerfile Editor was re-applied on every return; the compose file, tab and
  activity are now kept in `AppState` and a handed-over draft is applied once
- Builds redesigned as a guided flow: what a build is, (1) choose the project folder (the
  Dockerfile/Containerfile is detected), (2) name the image (validated, suggested from the folder),
  (3) Build, with "step 2 of 3" progress, the BuildKit error line when it fails, and Run This Image
  when it succeeds. Everything else is under Advanced options in plain language (CLI flags in
  tooltips); the BuildKit helper VM is explained rather than managed up front (it starts by
  itself). Recent builds show image, source folder and duration and can be reused. The form and a
  running build survive leaving the screen
- Fix: the default build file was the relative path `Containerfile`, which the CLI resolves against
  Låda's own working directory, so builds used the wrong file; it is now resolved in the folder
- Each container keeps its own workspace while the app runs: its tab, a terminal shell that keeps
  running in the background (screen and scrollback intact), the Files folder, selection and
  unsaved editor text, and the Logs search/pause/boot-log settings. It all survives switching
  containers and visiting other sections. A container opened for the first time starts on the tab
  you used last; shells end when a container stops, and workspaces are dropped when it is deleted
- Graphs are more detailed: a value scale (rounded to readable steps), the time span, peak and
  average over the window, and a hover crosshair with exact values and how long ago they were
  measured. History covers 5 minutes (was ~80 s). Dashboard network/disk graphs plot real bytes per
  second (they were pre-divided to KB/s) and use the same short titles as the inspector
- Byte sizes are always numeric ("0 bytes", not "Zero KB")
- Terminal tab works like a traditional terminal: a VT100/xterm screen model (cursor movement,
  carriage-return rewrites, erase/insert/delete, scroll regions, alternate screen for `vi`/`top`,
  16/256/true colour, OSC titles ignored, cursor position reports) on a dark background with a
  block cursor and real font metrics. You type directly into it (it focuses itself); Return sends
  `\r`, Ctrl-letter, Delete, Home/End, Page Up/Down and Esc are encoded like xterm, ⌘V pastes. The
  separate command bar and quick-command chips are gone, and output is no longer re-parsed from the
  start on every chunk
- Fix: the terminal stayed connected to the previous container after selecting another one, and
  typed commands were silently dropped after switching tabs or containers (a replaced session's
  exit handler shut down the new session). The inspector rebuilds per container, keeps the
  selected tab, and connects when a container starts while its Terminal tab is open
- Fix: the Logs tab showed the previous container's logs after switching, kept stale text when
  loading failed, and never refreshed; it now clears on switch, shows load errors, and tails every
  2 s while open (the Pause control now works)
- Charts draw smooth monotone curves that never overshoot the measured values
- Redesign, step 2 (Containers): a flat list without striped filler rows, short image names
  (`nginx:1.27-alpine`), compact port mappings, and columns that fit beside the inspector;
  inspector sections are "Details", "Performance" and "Maintenance" with plain labels; chart cards
  (also on the dashboard) use sentence-case titles, numbers that roll to new values, and show
  "Collecting…" / "Not running" instead of a flat line when there is no measured data. All panels
  share one `nordicSurface()` style. The running status dot no longer pulses
- Fix: opening a container's Terminal tab crashed the app (regression from the Swift 6 switch: the
  PTY read handler, written inside a main-actor class, was treated as main-actor code and trapped
  when called on a background queue). Background callbacks (PTY, drag-and-drop loading,
  notification permission) are now explicitly `@Sendable`; terminal output also keeps multi-byte
  characters split between reads intact
- Redesign, step 1 (foundation): spacing, radius and motion tokens (`NordicTheme.Spacing`,
  `.Radius`, `.Motion`) with Reduce Motion respected; cards and panels share one style (continuous
  10 pt corners, hairline border); status badges are softer capsules and a running container's dot
  pulses; the main sidebar uses Nordic rows (accent pill, hover) instead of the translucent system
  list, and its badges only count live resources (containers as running/total)
- Security: no more well-known database passwords. Låda no longer injects
  `POSTGRES_PASSWORD=postgres` / `MYSQL_ROOT_PASSWORD=rootpassword`; presets get a fresh random
  24-character secret per deploy, the environment editor has a generate button, and creating a
  Postgres/MySQL/MariaDB container without credentials is blocked with a clear message
- Security: secret environment values are no longer passed as `-e KEY=value` (readable by any local
  user via `ps`); they go through the `container` process's environment (`-e KEY`)
- Fix: an empty environment value was sent as `-e KEY`, which copies Låda's own variable of that
  name (HOME, PATH, tokens…) into the container; it is now sent as `KEY=`
- Fix: database tweaks matched image names by substring (e.g. `postgres-exporter`); they now match
  the repository name. System notifications are only used inside a real `.app` bundle
- Fix: the Xcode build compiled the new test files into the app target; all test files are now
  excluded from it
- Fix: with the inspector open, the Containers filter overlapped "Prune Stopped…" and the
  inspector title was truncated (e.g. "ng…ss"). The filter falls back to a menu, the header
  actions to icon-only buttons with tooltips, and "Unknown" is only offered when relevant
- Fix: pushing or saving a pulled image failed ("content with digest … not found") because only
  the host's platform is present locally; push and save now pass that platform. Verified with a
  local registry: tag, push, save and load round-trip
- Fix: since 1.6 the BuildKit builder VM appears in `container list`, so it showed up (and could be
  deleted) as a user container; runtime-managed containers are now hidden from the list
- Create Container: image names autocomplete as you type (local images first, then the Image
  Library catalog; after `repo:` it completes that repository's arm64 tags). ↑/↓, Return/Tab and
  Esc work from the keyboard; nothing is fetched over the network while typing. The Presets menu
  lists the whole catalog instead of the first 10
- Settings: the section list is drawn with Nordic surfaces instead of a second translucent system
  sidebar (in light mode its selected row was unreadable), and forms sit in standard Nordic panels
  instead of the system's grouped inset box. Adds a shared `nordicPanel()` modifier
- Image Library: 17 new presets (httpd, MariaDB, ClickHouse, Memcached, Valkey, NATS, PHP, Ruby,
  Eclipse Temurin, Bun, a local OCI registry, Vault dev mode, Gitea, Mailpit, Adminer, BusyBox,
  Fedora). All 35 presets were launched against container 1.6.1 and stay running
- Image Library: tags refreshed to current releases that have arm64 builds (several were years
  old; `grafana/grafana:oss` no longer exists), and stars, pulls and update dates are a real Docker
  Hub snapshot (2026-11-02) instead of invented numbers and "now minus N hours"
- Fix: the Grafana preset failed because it cannot write its root-owned named volume; it now runs
  as root
- Opt-in live tests: `LADA_LIVE_PRESETS` (launch presets) and `LADA_SNAPSHOT_DIR` (render views
  to PNG in light and dark mode)
- Fix: every Image Library launch used `run -d -i -t`, which container 1.6.1 rejects from a
  non-terminal with "Operation not supported by device". Detached runs no longer get `-i`;
  shell images (alpine, ubuntu, …) get `-t` so they keep running, and services get no terminal
  flags. Shell images are now recognised by repository name (e.g. `docker.io/library/alpine`)
- Fix: failed CLI commands showed progress output (`[0/6] [0s]`) as the error. The CLI's `Error:`
  line is shown instead, and a dropped XPC connection (for example a 1.6.1 CLI against a
  still-running 1.5.0 API server, where `run` fails but `list` works) is reported as an API server
  problem with "Restart Services" as the fix
- Fix: dashboard "Cluster CPU Load" averaged per-container percentages; it is now weighted by
  allotted vCPUs (cores in use ÷ vCPUs). System points only combine containers measured in the
  same round, and an inspector refresh no longer adds a system point mixing fresh and stale data
- CPU cards show cores in use ("0.70 of 4 vCPU busy"); the dashboard's Active Containers list is
  sorted by live CPU and shows CPU and network rates. Counter semantics were checked against a
  real 1.6.1 container (CPU time = cgroup `usage_usec`, block and network bytes exact)
- DNS aliases (container 1.6): set them in the Create Container wizard (validated against
  upstream's rules), see them in the container's Networking tab, and keep them when cloning
- Compose stacks give each service its name, plus any `networks: <net>: aliases:`, as DNS aliases
  so peers can reach it as e.g. `db`. Single-label names need a default DNS domain; without one,
  or when another container already uses a name, the alias is skipped with a note in the stack
  console. Previously stacks had no name resolution between services at all
- Read the `machine.*` system properties (default CPUs, memory, home mount, virtualization),
  show them in Settings → System & Runtime, and use them as the starting values for Create Machine
- Health check: warn when the API server runs a different release than the CLI (for example
  after upgrading to 1.6.1 without restarting services), with a "Restart Services" action in the
  Setup wizard and on the dashboard
- Health check: runtimes older than 1.6.0 are flagged for GHSA-vgrw-36j7-r93w and
  GHSA-fqxg-rrf3-358v; the recommended runtime is now 1.6.1 (Mock Sandbox reports 1.6.1 too)
- Fix: telemetry charts showed invented values. The first CPU value was derived from the raw
  counter, first network/disk rates were totals divided by 30, ten jittered seed points were
  back-filled, and CPU never went below 0.2 %. Charts now start after two real snapshots and
  show only measured rates (0 % when idle)
- Fix: missing fields were filled with invented values (DNS server 1.1.1.1, 4 cores / 8 GiB for
  machines). DNS now means "runtime default" when empty and unknown machine resources show "—";
  cloning a container no longer drops an explicit 1.1.1.1 resolver
- Files tab moves data with `container copy` instead of base64 through `sh -c`: binary-exact
  transfers with no size cap (the old path hit Linux's 128 KiB per-argument limit), and no shell inside the
  container for listing, mkdir or delete
- Fix: the file editor truncated files over 128 KiB on save. It now loads whole files and refuses
  files over 1 MiB or binary files (use Download…) instead of cutting them short
- Fix: saving a file reset its permissions and owner (for example scripts lost their execute bit);
  the original mode and owner are now restored
- Fix: a failed download wrote a corrupt file; make-folder and delete reported success even when
  they failed. Errors are now shown
- Fix: device files (`/dev`) showed garbled names in the Files tab
- Fix: command output was dropped when a multi-byte character (å, ä, ö, emoji) was split between
  two pipe reads, and streamed build/pull lines could be split in two
- Build the SwiftPM targets in Swift 6 language mode (matching the Xcode project); fix the
  resulting strict-concurrency errors in `CommandRunner`, the Dockerfile completion catalog and
  a UI workflow test
- Add parser tests against real `container` 1.6.1 output, and `CommandRunner` tests (stdout,
  stdin, exit status, timeout termination)
- `Scripts/package-app.sh` names the dmg and zip after the version in `Info.plist` instead of a
  hardcoded 1.5.0
- Correct CLAUDE.md: the packaging script is in the repo
- Bump `actions/checkout` from 4 to 7
- Add CHANGELOG.md
- Ignore macOS, Claude Code and secret files
- Add CLAUDE.md with project guidance for Claude Code
- Add CI workflow, Dependabot config, security policy

## [1.5.0] - 2026-10-19

- Initial release of Låda v1.5.0 — Native macOS GUI for Apple Containers
- Use ASCII 'Lada' for all filenames, bundle paths, CLI output, and scripts
- Package distribution zips with --norsrc --noextattr and notarize/staple builds
