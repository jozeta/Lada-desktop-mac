# Låda (`Lada`) — Native macOS GUI for Apple Containers

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: macOS](https://img.shields.io/badge/Platform-macOS%20Apple%20Silicon-black.svg)](#prerequisites)
[![Swift: 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](#building-testing-and-packaging)

**Låda** (Swedish for *"box"* or *"crate"*) is a native macOS desktop application written in Swift and SwiftUI for managing Apple's official [`container`](https://github.com/apple/container) runtime (`v1.5.0+`; tested against `v1.7.1`).

Designed with a **Nordic frosted-glass** look (translucent window, glass panels, custom vector icons), Låda exposes Apple's lightweight Linux VM-per-container architecture (`Virtualization.framework`, `vmnet`, `virtiofs`, and `container-apiserver`) with real-time telemetry, multi-container Compose stacks, an in-container file browser & editor, an interactive PTY terminal, a Docker Hub Image Library, and a Dockerfile Editor with code completion — without modifying or replacing Apple's upstream binaries or data directories.

**Version: 1.37.0** · [Changelog](CHANGELOG.md)

![Låda Overview Dashboard](docs/screenshots/overview.png)

## What's new in 1.37.0

This section covers 1.17.0 to 1.37.0; see [CHANGELOG.md](CHANGELOG.md) for every change and older versions.

- **1.37.0:** `LADA_USB_PROFILE` / `Scripts/sign-usb.sh` sign Låda with your Claim USB Accessory provisioning profile for physical USB passthrough (see [USB device passthrough: signing](#usb-device-passthrough-signing)).
- **1.36.1:** fixes: USB devices on paused VMs, clearer Save State and Delete VM errors, Remove Missing Items and ⇧-arrow in container folders, chart colours.
- **1.36.0:** folders on the Containers page: drag containers and whole stacks into folders, rename, collapse, Remove Missing Items.
- **1.35.0:** physical USB devices (macOS 27): allow a device from the Accessory Access menu, then attach it to a running VM from its USB menu (needs the Claim USB Accessory capability, see below).
- **1.34.10:** the New VM wizard asks for the name first; Delete VM no longer fails on a Quick Install volume that can't be deleted; a damaged VM folder that still holds one says so; finish notes keep the guest's error and name leftover files after a failed restore.
- **Fixes (1.34.9):** a finished install whose Quick Install volume can't be deleted says it finished and what is left, and scans leave damaged bundles alone.
- **Fixes (1.34.8):** leftover Quick Install files are retried and reported on every scan (the warning goes once they are gone), and a cancelled SSH read is never a failure; a command cancelled before launch never starts, one cancelled while launching is stopped at once.
- **Fixes (1.34.7):** Quick Install leftovers are cleaned up only when a VM starts (a scan never deletes them), chart totals never show stale numbers, and a cancelled guest read isn't shown as a failed connection.
- **Fixes (1.34.6):** Quick Install files are always cleaned up, streamed lines stay in order, and cancelled commands never start.
- **Fixes (1.34.5):** finishing a Quick Install is crash-safe, command output stays bounded even when a command ignores being stopped, and streamed logs use the same safe reader.
- **Fixes (1.34.4):** no crash when a command ends mid-read, finished Quick Installs never rerun, and VM terminals close when the VM stops.
- **Fixes (1.34.3):** VM commands never hang on a stuck or paused guest, running VMs keep their start time, and Start Installer Again survives a relaunch with a clean status disk.
- **Fixes (1.34.2):** VM stats can't be crashed or flooded by a guest, are read only while a VM view is on screen over one shared SSH connection per VM, and VMs that were already running get their own numbers.
- **Fixes (1.34.1):** Quick Install keeps the installer and its volume until the installer reports that it finished (a stopped installer offers Start Installer Again), and refuses reserved usernames such as admin.
- **Fixes (1.33.3):** Verify reports any fork in the activity log, and compose stacks start a known vulnerable image only on an internal network.
- **Fixes (1.33.1):** intentionally vulnerable images need an internal network from every Create path, compose files with internal networks are honoured or refused, and activity log edge cases (failed first write, 1.31 forks, unreadable records) are handled.
- **VM stats, terminal and files (1.34.0):** VM Overview gets live CPU, memory, network and disk charts for the running VMs and each VM's live numbers; a VM's page gets tabs: **Overview** with its numbers on this Mac and, over SSH, inside the guest, **Terminal**, **Files**, **Logs** (serial console), **Settings** and **Snapshots**. **Configure → Guest Access** sets the SSH user and port (Quick Install fills it in). See [Virtual Machines](#virtual-machines).
- **Fixes (1.33.2):** Quick Install refuses hidden line breaks and invisible characters in every profile field, uses this Mac's language and keyboard when a profile leaves them empty (and says when it falls back), and handles snapshots, the SSH key and profile saving more carefully.
- **Quick Install (1.33.0):** new Linux VMs can install themselves: enter a username and password in the wizard and the rest comes from a Quick Install profile (Ubuntu Server's autoinstall; kickstart for Fedora Server, Rocky Linux and AlmaLinux). The password is stored only as a SHA-512 crypt hash on a private volume that is deleted when the installation finishes, and Låda's own SSH key and the SSH server are set up too. **Settings → Quick Install** edits the profiles (add, duplicate, reset, delete, a default per type) with a preview of the generated file. Images that can't install unattended are greyed out with the reason. See [Quick Install](#quick-install).
- **Fixes (1.32.3):** Activity log retention never makes Verify report a false change, and Verify now tells retention from the oldest entries being removed by hand.
- **Fixes (1.32.1):** Verify follows the activity log's chain and never calls a log with a future-dated file intact, a log started again is reported, a second Quit while Låda waits for a VM snapshot is ignored, and the internal network note matches what container 1.7.1 does.
- **Fixes (1.32.2):** intentionally vulnerable images and stacks never start on an open network (the Create sheet and the stack log say why instead), the Trivy server needs a generated token, and the USB menu explains physical USB passthrough on macOS 27.
- **More Linux distributions, security images and stacks (1.32.0):** the VM Library adds Fedora Server 45, Rocky Linux 10, AlmaLinux 10, openSUSE Leap 16.1 and Tumbleweed, Alpine Linux, Kali Linux and NixOS 26.11, each checked against its publisher's SHA-256 or SHA-512; Windows 11 on Arm is listed greyed out with the reason it can't run. The Image Library gains a **Security** category (ZAP, Juice Shop, CyberChef, Trivy, mitmproxy, Kali, Nmap, Nuclei, Gitleaks, Zeek, Suricata, Vaultwarden), and Compose Stacks three security templates: a vulnerable web lab, scanners and network forensics. Intentionally vulnerable images and stacks run on an internal network. See [Docker Hub Image Library](#6-docker-hub-image-library).

- **Fixes (1.31.3):** quitting during a VM snapshot shows its progress and can be cancelled (and asks before stopping the VM when it takes too long); an activity file dated in the future no longer takes over the log.
- **Fixes (1.31.2):** Save State asks before it unplugs a writable USB drive (and Save & Quit names such drives); installer ISOs and VM Library images attach only read-only, and files inside a VM never attach.
- **Fixes (1.31.1):** quitting waits for a VM snapshot in progress, half-reverted VMs can't be duplicated, comments in config.toml stay comments, Activity month files follow write order, and a revert in one Låda can't lose its files to another's scan.
- **VM display window (1.31.0):** a compact toolbar with Configure…, Take Snapshot and a USB menu that attaches disk images (`.img`, `.iso`, `.dmg`, `.raw`) to a running VM as USB drives, read-only by default, with Eject. Physical USB devices aren't passed through (see [Virtual Machines](#virtual-machines)).
- **Fixes (1.30.2):** VM folders keep their VMs through a scan that misses them and keep a damaged folder file aside, drops accept only existing VMs, and a duplicate joins its original's folder.
- **Fixes (1.30.1):** a VM whose revert was cut off can always be recovered (revert to any intact snapshot, or Keep Current Files… after a warning); Snapshot Manager keyboard and accessibility fixes.
- **VM folders (1.30.0):** group virtual machines in folders on the Virtual Machines page: New Folder, rename, collapse, and drag VMs onto a folder, out of it or above another VM; VM Overview groups by folder too.
- **Fixes (1.28.1):** the Activity log recovers from a line cut off by a crash or a full disk (the line is reported as damaged, nothing else is lost), and the DNS settings share one safe config.toml writer that keeps comments and never duplicates a table or key.
- **Snapshot Manager (1.29.0):** a VMware-style fork tree of each VM's snapshots, from Base to "You are here", with Take Snapshot, Revert (keep the current state first, or discard it), Delete, Rename & Note and Clone to New VM (sharing the snapshot's disk blocks); Take Snapshot also in the VM list and the display window. See [VM snapshots](#vm-snapshots).
- **Fixes (1.28.2):** a snapshot of a running VM that can't be resumed says so (warning, note, error) instead of failing or succeeding silently; an interrupted revert blocks starting until it's reverted again; the Mock Sandbox never edits the real config.toml.
- **VM snapshots, engine (1.28.0):** snapshots of stopped, running or paused VMs as APFS clones (with the memory state when running), revert (keeping the current state as a snapshot first, or discarding it), delete with children kept, rename and notes, and clones of a snapshot into a new VM that share its disk blocks; sizes are measured. The Snapshot Manager comes next.
- **Fixes (1.27.1):** the Activity log survives a crash between saving an entry and its head, two Låda instances writing at once and damaged lines (only that line is lost, and unreadable files are named), and entries keep their start time; restart policies resume when the container system is started during a slow refresh.
- **Default DNS for containers (1.27.0):** Settings → System & Runtime sets the nameservers, search domains and resolver options new containers get (`[container.dns]` in config.toml, container 1.7.1+), with a preview and a Restart Runtime Services button. Låda is now tested on container 1.7.1, and all 35 Image Library presets start on it.
- **Fixes (1.26.1):** starting or stopping the container system updates the Dashboard, Settings, the menu-bar popover and every list at once, and the Refresh and Retry buttons always refresh.
- **Activity is an audit log (1.26.0):** Activity is now saved on this Mac and kept across launches (30, 90 or 365 days or forever; 90 by default) instead of being cleared. Each entry is linked to the one before, so **Verify Log** shows whether anything was changed or removed. The page has search, period, category and result filters, and **Export** saves the shown entries as JSON Lines or CSV with secrets removed. See [Activity](#12-activity-audit-log).
- **Fixes (1.25.3):** a deleted image leaves the Images list at once (before, it could stay until the next full refresh, and deleting it again failed); every change Låda makes refreshes the lists when it's done, and an older background refresh can no longer put back what was removed. The sidebar's Infrastructure group now comes before Library, and **Duplicate…** is also in the Virtual Machines list's and VM Overview's right-click menus.

- **Fixes (1.25.2):** Configure… no longer undoes an image attached while it was open, VMs set to start when Låda opens start once per launch (not again when the window reopens), the Network Map shows no stale VM addresses, and "Start after creating" off survives a relaunch.
- **Fixes (1.25.1):** Configure… is disabled, with the reason, for a VM whose settings can't be read; New VM Network shows name and subnet problems under their field; a custom MAC address is ignored when the network is None.
- **VM network and options, Configure… (1.25.0):** the New VM wizard has a **Network** step (NAT, a private VM network on macOS 26 or none, and an automatic or custom MAC address) and an **Options** step (display size and Retina, speaker and microphone, start after creating and when Låda opens, nested virtualization, console log, sparse or full-size disk). **Configure…** on a VM's page, in the VM list's menu and on VM Overview changes a stopped VM's CPUs, memory, network, sharing and options. **Settings → VM Images** lists the private VM networks, with New VM Network… and Delete. See [Virtual Machines](#virtual-machines).
- **Fixes (1.24.2):** VMs on a private VM network keep their network (Låda now hands macOS the network's gateway address), a VM whose network drops while it runs says so on its page and in Activity, and the Network Map shows a gateway only for private networks with internet access.
- **Fixes (1.24.1):** VMs set to start when Låda opens start in the background, so start-up no longer waits for them; a VM on a private VM network never shows an old NAT address on the Network Map.
- **VM network and options groundwork (1.24.0):** new VMs get a speaker (VMs made before keep having none), VMs set to start when Låda opens start after launch (at most two macOS VMs; the rest are listed in Activity with the reason), and the Network Map shows VMs on a private VM network in that network's own zone. The settings behind the coming Network and Options steps of the New VM wizard (NAT, none or a private VM network on macOS 26, a custom MAC address, Retina display, microphone, serial console log, nested virtualization and full-size disks) are in place; the wizard and the VM's Settings tab offer them in the next version.

- **Fixes (1.23.1):** dragged items on the Network Map stay put when the map changes around them, opening a network from search shows it in the list, a VM that starts gets its address as soon as macOS hands it out, and a paused VM can't be resumed by Shut Down while an update installs.
- **VM Overview and a Virtual Machines sidebar group (1.23.0):** the sidebar's Workloads group is now called **Containers**, and a new **Virtual Machines** group holds **VM Overview** (⌘4) and Virtual Machines. VM Overview shows how many VMs run, running macOS VMs of the two macOS allows, the CPUs and memory running VMs hold of this Mac, the disk space VMs and their images take, what needs attention (a VM downloading or waiting for its image, a damaged VM, an image whose file is gone) and the latest VM activity, with Start, Resume, Save, Stop and Open for each VM. See [VM Overview](#vm-overview).
- **Network Map fixes (1.22.1):** List and Map switch at once, dragged chips follow the pointer at any zoom and never open by accident, stopped VMs show no address and expired DHCP leases are ignored, and a line passing a network it isn't on hops over that wire.
- **Network Map (1.22.0):** the Networks page has a **List | Map** switch. The map shows every network as a coloured zone with its subnet and a wire through it, and the containers, container machines and virtual machines on it hanging off the wire with their address on that network. A workload on two networks sits between the two zones with a line into each; Låda's VMs are in their own VM NAT zone. Hover, click to open, drag to rearrange. See [Networks and the Network Map](#10-networks-and-the-network-map).
- **Updates and running VMs (1.21.3):** while an update installs, virtual machines can't be started, and a VM running right before Låda restarts gets the Save / Stop question again.
- **Fixes (1.21.2):** installing an update no longer freezes the window while it is checked again, and a staged update with a symlink leading out of it is refused. Deleting a VM image removes only a file inside the library folder. Retry on a waiting macOS VM also falls back when the old image's file is gone, a rebuilt image library shows images on disk as downloaded, and the Activity filter keeps Container Machines and Virtual Machines apart.
- **Safer updates and image downloads (1.21.1):** Install and Restart checks the downloaded update again, in full, right before it replaces Låda, and leftover update copies are deleted at launch. VM image downloads stop once a server sends more than the image's size. Retry on a waiting macOS VM falls back to the current macOS build when Apple's catalog has moved on.
- **Library cards (1.21.0):** **Compose Stacks** and the **VM Library** page use the Image Library's card design. Stack templates and recent compose files are cards with the number of services and their ports, a search field and a Templates/Recent filter; VM images are cards grouped under macOS, Linux and Custom with their status, version and size, and **Use for New VM…** opens the wizard with that image chosen.
- **New VM wizard (1.20.0):** four steps (System, Resources, Sharing, Review) with a list of installer images for Linux and macOS: Ubuntu, Fedora, Debian and Apple's restore images, including older macOS versions this Mac can run. An image that isn't downloaded yet downloads first; the VM appears at once and installs or starts its installer when the download has been checked. See [Virtual Machines](#virtual-machines).
- **VM Library (1.20.0):** a new page in the sidebar (and **Settings → VM Images**) with every installer image, its status and size, downloads with Cancel and Retry, your own ISO and .ipsw files, and the space the library uses.
- **Sidebar and top bar (1.20.0):** a **Library** group (Image Library, Compose Stacks, VM Library) that folds away; Låda's name sits at the left of the top bar and Search everything at its right end. The Machines page is now called **Container Machines**.
- **Node Graph (1.19.0):** stopped containers and container machines are greyed out, and **Hide Stopped** in the header hides them with the ports, IP addresses and Mac folders only they used.
- **Check for updates (1.18.0, 1.18.1):** Låda looks for a newer release on GitHub each time it starts and from **Låda → Check for Updates…**. A newer version is downloaded in the background, checked (signed with Låda's Developer ID, notarized by Apple) and offered with **Install and Restart**; running virtual machines are saved or stopped first, with the same choice as when you quit. See [Updates](#updates).
- **Calmer Image Library cards (1.17.0):** name, description and one line with stars, pulls and the port, then **Pull** and **Deploy** at the bottom right; badges show only when they tell you something, and an image already on your Mac is marked "Pulled".

## Screenshots

<table>
<tr>
<td align="center"><img src="docs/screenshots/overview.png" width="300" alt="Overview dashboard"><br>Overview dashboard</td>
<td align="center"><img src="docs/screenshots/containers-overview.png" width="300" alt="Containers and inspector"><br>Containers and inspector</td>
<td align="center"><img src="docs/screenshots/container-files.png" width="300" alt="In-container file browser and editor"><br>In-container file browser and editor</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/compose-stacks.png" width="300" alt="Compose stacks"><br>Compose stacks</td>
<td align="center"><img src="docs/screenshots/image-library.png" width="300" alt="Docker Hub image library"><br>Docker Hub image library</td>
<td align="center"><img src="docs/screenshots/dockerfile-editor.png" width="300" alt="Dockerfile editor"><br>Dockerfile editor</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/machines.png" width="300" alt="Container Machines"><br>Container Machines</td>
<td align="center"><img src="docs/screenshots/node-graph.png" width="300" alt="Node graph"><br>Node graph</td>
<td align="center"><img src="docs/screenshots/virtual-machines.png" width="300" alt="Virtual machines"><br>Virtual machines</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/vm-wizard.png" width="300" alt="New VM wizard: pick an installer image"><br>New VM wizard: pick an installer image</td>
<td align="center"><img src="docs/screenshots/vm-library.png" width="300" alt="VM Library: installer images, downloads and custom ISOs"><br>VM Library: installer images, downloads and custom ISOs</td>
<td align="center"><img src="docs/screenshots/network-map.png" width="300" alt="Network Map: which containers, container machines and VMs are on which subnet"><br>Network Map: which containers, container machines and VMs are on which subnet</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/vm-overview.png" width="300" alt="VM Overview: running VMs, what they hold of this Mac, and what needs attention"><br>VM Overview: running VMs, what they hold of this Mac, and what needs attention</td>
<td align="center"><img src="docs/screenshots/vm-wizard-network.png" width="300" alt="New VM wizard, Network step: NAT, a private VM network or none, and the MAC address"><br>New VM wizard, Network step: NAT, a private VM network or none, and the MAC address</td>
<td align="center"><img src="docs/screenshots/vm-wizard-options.png" width="300" alt="New VM wizard, Options step: display, audio, startup and advanced"><br>New VM wizard, Options step: display, audio, startup and advanced</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/vm-configure.png" width="300" alt="Configure…: change a stopped VM's CPUs, memory, network, sharing and options"><br>Configure…: change a stopped VM's CPUs, memory, network, sharing and options</td>
<td align="center"><img src="docs/screenshots/vm-networks.png" width="300" alt="Settings → VM Images → VM Networks: private networks for VMs"><br>Settings → VM Images → VM Networks: private networks for VMs</td>
<td align="center"><img src="docs/screenshots/vm-snapshots.png" width="300" alt="Snapshot Manager: the fork tree from Base to You are here, with the selected snapshot's details and actions"><br>Snapshot Manager: the fork tree from Base to You are here, with the selected snapshot's details and actions</td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/image-library-security.png" width="300" alt="Image Library, Security category: scanners, proxies, training targets and forensics tools"><br>Image Library, Security category: scanners, proxies, training targets and forensics tools</td>
<td align="center"><img src="docs/screenshots/stack-templates-security.png" width="300" alt="Compose Stacks: the vulnerable web lab, security scanners and network forensics templates"><br>Compose Stacks: the vulnerable web lab, security scanners and network forensics templates</td>
<td align="center"><img src="docs/screenshots/vm-library-windows.png" width="300" alt="VM Library: Windows 11 on Arm, greyed out with the reason it can't run"><br>VM Library: Windows 11 on Arm, greyed out with the reason it can't run</td>
</tr>
</table>

---

## Key Features

### Virtual Machines

Låda runs full Linux (ARM64, from an installer ISO) and macOS (from Apple's restore image) virtual machines using Apple's Virtualization framework. They run while Låda is open: when you quit, Låda asks whether to save their state or shut them down. Each VM is a bundle in `~/Library/Application Support/Lada/VirtualMachines/`. Each VM is on Apple's shared NAT, a Låda private VM network (macOS 26 or later) or no network. New VMs have a speaker; the app asks for microphone access only when a VM with a microphone starts. macOS allows at most two macOS VMs at the same time, a limit shared with apps such as UTM and VirtualBuddy. Building from source? Run `Scripts/sign-debug.sh` after `swift build` so the debug binary may use virtualization.

- **Creating a VM:** click **Create Virtual Machine**. The wizard walks through six steps: **System** (Linux or macOS, the installer image and a name), **Resources** (CPUs, memory and disk, limited to what this Mac allows), **Network**, **Sharing** (shared folders; for Linux also Rosetta and the clipboard), **Options** and **Review**. Next stays disabled until a step is valid, with a plain-words line that says why, and finished steps can be clicked to go back. Add your own installer with **Add a custom ISO…** or **Add a custom .ipsw…**; Låda uses the file where it is.
- **Quick Install:** on the System step, after the image and name. Turn it on, enter a **Username** (lowercase letters, digits, - and _, up to 32, starting with a letter or _, not root), a **Password** (at least 8 characters) and **Confirm**, and pick a **Profile** (the default for the image's type is chosen). See [Quick Install](#quick-install).
- **Network step:** **NAT** (the default: Apple's shared NAT, the guest reaches the internet and the Mac), **Private VM network** or **None** (no network device; the guest is offline). A private VM network is a network only for VMs: pick one or click **New VM Network…** (a name, a private IPv4 subnet from /16 to /29 that no other VM or `container` network uses, and **Internet access** on for shared mode or off for host-only, where VMs reach only each other and this Mac). VMs on the same private network reach each other. Låda creates the network when the first VM on it starts; on macOS 15–25 the option isn't offered and the step says why. **MAC address:** **Automatic** (generated once and kept with the VM) or **Custom** (six pairs of hex digits; multicast, all-zero, broadcast and addresses another Låda VM uses are refused with the reason; a locally administered address, second hex digit 2, 6, a or e, is recommended).
- **Options step:** **Display**: 1280 × 800, 1920 × 1200 (default), 2560 × 1600 or a custom size from 640 × 480 to 6016 × 3384; macOS guests also get **Retina (HiDPI)** (off by default: 110 ppi; on: 220 ppi, so 2560 × 1600 looks like 1280 × 800); Linux scales its own display. **Audio**: **Speaker** (on) and **Microphone** (off; macOS asks for permission the first time such a VM starts). **Startup**: **Start after creating** (Linux, on; off leaves the VM stopped with its installer attached; macOS always installs straight away) and **Start when Låda opens** (off). **Advanced**: **Nested virtualization** (Linux, off; shown only on Macs that support it, M3 or later, otherwise the step says why), **Console log** (off; the guest's serial console in `console.log` in the VM's bundle, kept under 5 MB) and **Disk allocation**: **Sparse** (default, uses space as the guest writes) or **Full size** (reserved at creation; refused when this Mac hasn't that much free space). **Review** lists every choice.
- **Configure…:** the button in a VM's header (also in the VM list's right-click menu and on each VM Overview row) opens the VM's settings in the wizard's sections: name, CPUs and memory, network and MAC address, shared folders, Rosetta and the clipboard, and every option above, plus **Attach the installer** for a Linux VM that still has its installer (off boots from the disk and keeps the installer). A stopped VM can change everything but its disk; a VM with a saved state only its name and Start when Låda opens (restoring needs the same hardware); a running VM shows its settings read-only with "Stop the VM to change these settings. Guest Access changes at any time." (Guest Access can always change). Problems appear under the field they concern, for example an older VM whose display is larger than 6016 × 3384. **Show Log** opens the console log.
- **Duplicate…:** in a VM's ⋯ menu, the VM list's right-click menu and each VM Overview row's right-click menu. It copies a shut-down VM under a new name (Låda suggests "<name> copy", numbered if that is taken) as an APFS clone, so the copy takes almost no space at first; for a running, paused or unreadable VM it is unavailable and says why.
- **Folders:** **New Folder** in the Virtual Machines list adds a folder and lets you name it at once (double-click a folder or use its right-click **Rename…** later; names are unique, ignoring case, up to 64 characters). Drag a VM onto a folder to move it in, onto **Not in a Folder** to take it out, or onto another VM to put it just above that one (in a folder or at the top level); a dashed outline shows where it will go. A VM's right-click menu also has **Move to Folder** and **Remove from Folder**. Each folder shows how many VMs it holds and how many run, and its arrow collapses or expands it. **Delete Folder** removes only the folder: its VMs move to the top level. A VM leaves its folder only when Låda deletes it (a VM missing from one scan keeps its place), and a duplicate joins its original's folder. A damaged folder file is kept as `VMFolders.damaged-<time>.json` and the list starts without folders. VM Overview lists the VMs under their folder names too. One level of folders; a VM is in at most one. Saved in `~/Library/Application Support/Lada/VMFolders.json` (the Mock Sandbox keeps folders in memory only).
- **Display window:** a running VM's screen opens in its own window with a compact toolbar: **Configure…** (the VM's settings, read-only while it runs), **Take Snapshot**, **USB**, **Pause/Resume** and the stop menu (Save State and Stop, Shut Down, Force Stop).
- **USB drives from disk images:** the display window's **USB** menu → **Attach Disk Image…** picks an `.img`, `.iso`, `.dmg` or `.raw` file and plugs it into the running VM as a USB drive; **Read-only** (on by default) keeps the VM from changing the image. Attached drives are listed with **Eject** (eject it in the guest first, as with a real USB stick). Only raw images work: a compressed `.dmg` is refused with the framework's error. A file already attached to a VM is refused. VMs get their USB port when they boot; a VM resumed from a state saved by Låda 1.30 or earlier has none until it is shut down and started again (the menu says so). **Save State and Stop** ejects the drives first (it asks first when a drive is writable, and the Save & Quit question names such drives), and **Take Snapshot** waits until they are ejected. A VM's installer ISO and images in Låda's VM Library attach only read-only (Låda offers that instead), and no file inside a VM's folder attaches at all.
- **USB devices (macOS 27):** physical USB devices (sticks, keyboards, phones, serial adapters) can be passed through to a running VM. First allow the device for Låda from the system's **Accessory Access** menu in the menu bar: Låda only sees devices allowed there and never captures one on its own. The display window's **USB** menu then lists them under **USB Devices** by the name and vendor:product ID the device reports, with **Attach** (the VM captures it; the Mac can't use it meanwhile) and **Detach** (gives it back to the Mac). A device is attached to one VM at a time: in another VM's menu it shows which VM has it. A device unplugged from the Mac leaves the VM, and the VM's note says so. **Save State and Stop** disconnects attached devices first (it asks first, and the Save & Quit question names them), as a restored state comes back without them; a paused VM holding devices can't be saved until it is resumed (then detach the devices or save it; or Force Stop it), and the Save & Quit question names such VMs; **Take Snapshot** waits until they are detached; shutting the VM down gives them back to the Mac. This needs macOS 27 and a Låda signed with Apple's restricted **Claim USB Accessory** capability (see [USB device passthrough: signing](#usb-device-passthrough-signing)); without it the menu explains what's missing instead of listing devices, and disk images as USB drives still work.
- **VM Overview:** tiles (running VMs, macOS VMs, allocated vCPUs and memory, disk use), **Live VM Performance** charts for all running VMs together (CPU, memory, network, disk; every 2 seconds for the last 5 minutes, with peak and average and a hover readout), every VM with its live CPU and memory next to its settings, things that need attention and recent VM activity. CPU, memory and disk are measured on each VM's process on this Mac: macOS runs every VM in its own `com.apple.Virtualization.VirtualMachine` process, which Låda reads with libproc (CPU time, memory footprint, disk reads and writes). Låda tells its VMs' processes from other apps' by the app macOS records as responsible for them, and which process is which VM by when Låda started the VM; VMs whose processes can't be told apart count only in the total (the page says so). Network is measured inside the guests over SSH. Numbers are read only while VM Overview or a VM page is on screen, over one SSH connection per VM that closes 30 seconds after the last read or when the VM stops (sampling stops 3 seconds after the last VM view closes).
- **A VM's page** has six tabs: **Overview** (its process on this Mac: CPU as a share of its vCPUs, memory, disk; and **In the Guest**: Linux's own CPU, memory, network and disk from `/proc`, read over SSH), **Terminal** (a login shell over SSH in Låda's terminal), **Files** (the container file browser over SSH: browse, edit, upload, download, new folder, delete; copies use `scp`), **Logs** (the serial console log, when **Console log** is on), **Settings** (the settings, Guest Access and the guest commands) and **Snapshots**.
- **Guest access (SSH):** Låda logs in as the VM's guest user with its own key (`~/Library/Application Support/Lada/SSH/id_ed25519`). Quick Install sets the user and installs the key; for a manual install, set the user in **Configure… → Guest Access** (user, SSH port, default 22; editable at any time, also while the VM runs), click **Copy Låda's Public Key** and add the line to the user's `~/.ssh/authorized_keys` in the guest. Every connection uses only that key (no SSH agent, no `~/.ssh/config`), never asks for a password, and checks the guest's host key against Låda's own `known_hosts` (in the same folder), stored per VM: the first key is accepted, a changed one is refused until you click **Forget Host Key**. When SSH isn't available the tabs say why: no user set, no address yet (Låda reads it from macOS's NAT leases), no network, the guest refused the key, no SSH server, the guest doesn't answer, or the host key changed. Guest numbers need Linux; a macOS guest with Remote Login on gets Terminal and Files only.
- **Snapshots:** see [VM snapshots](#vm-snapshots) below. **Take Snapshot…** is in a VM's ⋯ menu, its Snapshots panel, the VM list's right-click menu and the display window's toolbar.
- **VM Networks:** **Settings → VM Images** lists the private VM networks under the image library, with their subnet, gateway (networks with internet access only), mode and the VMs set to use them. **New VM Network…** creates one; **Delete** is refused while any VM uses the network, naming those VMs. The list is stored in `~/Library/Application Support/Lada/VMNetworks.json`.
- **Images that aren't downloaded yet** download first: the VM appears in the list right away with the download's progress, and installs (macOS) or starts its installer in a window (Linux) once the download has been verified. If the download fails, is cancelled or Låda quits, the VM shows "Waiting for image" with the reason, Retry and Delete; it never starts without its image. Deleting a waiting VM doesn't stop the download, and Cancel Download says how many other VMs wait for it.
- **VM Library:** Låda keeps installer images in `~/Library/Application Support/Lada/VMImages/`. Open **VM Library** in the sidebar to see every image it offers as cards grouped under macOS, Linux and Custom (**Settings → VM Images** shows the same images as a compact list): Ubuntu 26.04 LTS Desktop and Server, Ubuntu 24.04 LTS Server, Fedora Workstation 43, Fedora Server 45 (netinst), Debian 13 (netinst), Rocky Linux 10 and AlmaLinux 10 (minimal), openSUSE Leap 16.1, openSUSE Tumbleweed (network installer), Alpine Linux (virtual), Kali Linux (installer), NixOS 26.11 (minimal), and Apple's macOS restore images (the current one and the last release of each older major version this Mac can run). Each card shows a badge when the image is downloaded, downloading (with a progress bar) or not available right now, then the version, its size as the server reports it ("size unknown" when it doesn't) and arm64 for the images Låda offers, and one button: Download, Cancel, Retry or **Use for New VM…** (opens the New VM wizard with the image chosen). Its arrow holds Delete, Show in Finder and Copy URL. **Add Custom Image…** adds an `.iso`/`.img` (Linux) or `.ipsw` (macOS) file where it is, without copying it; Remove forgets it and keeps the file, and a moved file shows "Missing: <path>" with Locate…. Deleting an image that a VM still uses as its installer tells you which VMs. The header shows the space the library uses and opens the folder in Finder (⌘⇧I opens the page). Interrupted downloads resume when the server allows it, and an image is kept only after it matches the SHA-256 (Linux; SHA-512 for openSUSE Leap) or Apple's SHA-1 (macOS) its publisher lists; restore images downloaded by earlier versions are added automatically. Arch Linux ARM isn't offered: it publishes no installer ISO for arm64 UEFI machines.
- **Windows:** Windows 11 on Arm is listed in a **Windows** section, greyed out, with the reason and a link to Microsoft's Windows 11 Arm64 page. Apple's Virtualization framework doesn't support Windows (Apple lists macOS and Linux guests only) and has no TPM 2.0 device, which Windows 11 requires; apps built on Apple's Hypervisor framework with their own virtual hardware (UTM with QEMU, Parallels Desktop, VMware Fusion) can run it.
- **Which servers:** Låda contacts Apple (`mesu.apple.com`, `updates.cdn-apple.com`) and the distributions (`cdimage.ubuntu.com`, `dl.fedoraproject.org`, `cdimage.debian.org`, `download.rockylinux.org`, `repo.almalinux.org`, `download.opensuse.org`, `dl-cdn.alpinelinux.org`, `kali.download`, `channels.nixos.org`, `releases.nixos.org`, plus the HTTPS mirrors Debian and openSUSE send downloads to; Fedora images come from `dl.fedoraproject.org` itself). Checksum files follow no redirect except NixOS's channel to its release folder and openSUSE's "Current" name to the dated snapshot, both within the publisher's own servers. Låda contacts these servers only while an image list is open (to refresh the list, at most once a day) and when you download an image.

| Setting | Where | What it does |
|---|---|---|
| VM Images | Settings → VM Images | The VM image library (the same list as the VM Library page) |
| VM Networks | Settings → VM Images | Private VM networks: name, IPv4 subnet, internet access (on by default); none exist until you create one |
| Quick Install profiles | Settings → Quick Install | The install profiles, the default per type and the generated-file preview (see [Quick Install](#quick-install)) |
| Quick Install for Custom ISOs | Settings → VM Images | Off (default), Ubuntu autoinstall or Kickstart for each custom Linux ISO |

#### Quick Install

Quick Install sets up a new Linux VM without questions: the installer reads a config file Låda writes from your username, password and a Quick Install profile. Låda can't change an ISO's boot menu, so it is offered only for installers that find their config on an attached volume by themselves, as their publishers document:

| Image | Quick Install | Why |
|---|---|---|
| Ubuntu Server 26.04, 24.04 | Yes (autoinstall) | Subiquity reads `user-data`/`meta-data` from a volume labelled `CIDATA` (cloud-init NoCloud). It asks once on the VM's screen "Continue with autoinstall? (yes\|no)": type yes. |
| Fedora Server 45, Rocky Linux 10, AlmaLinux 10 | Yes (kickstart) | Anaconda loads `ks.cfg` from a volume labelled `OEMDRV` when no boot option names one. |
| Ubuntu Desktop, Fedora Workstation | No | The desktop installer reads no attached config; Fedora Workstation is a live image without kickstart. |
| Debian, Kali | No | debian-installer needs a boot option (`preseed/file`, `url`) to read a preseed file. |
| openSUSE Leap, Tumbleweed | No | Agama needs the `inst.auto` boot option. |
| Alpine, NixOS | No | Installed by hand (setup-alpine, nixos-install). |
| macOS | No | macOS always runs Setup Assistant. |
| Custom ISO | When given a type | **Settings → VM Images → Quick Install for Custom ISOs**: Off (default), Ubuntu autoinstall or Kickstart. |

- **What happens:** when the VM is created Låda hashes the password (SHA-512 crypt, `$6$`, random salt; the password itself is never stored, logged or shown), writes the files with `hdiutil makehybrid` into `QuickInstallSeed.iso` in the VM's folder (mode 0600) and attaches it read-only next to the installer. The installer creates the user (with sudo: `wheel` on kickstart, Ubuntu's default groups), installs the SSH server with Låda's key and the profile's keys, partitions the whole disk and, as its last step, writes a completion marker to a 1 MiB status disk (`QuickInstallStatus.img`, attached writable next to the volume) before powering the VM off. Only when that marker is there does Låda detach the installer and delete the volume; a VM that powers off without it (a failed or cancelled installer) keeps both and shows **Start Installer Again** and **Finish Installation**, which detaches them by hand once Linux is installed. Usernames the installer or a system service already uses (admin, daemon, wheel, `systemd-*`, …) are refused. Deleting the VM deletes the volume rather than moving it to the Trash, and Duplicate doesn't copy it.
- **Låda's SSH key:** an Ed25519 key pair made the first time Quick Install runs, in `~/Library/Application Support/Lada/SSH/` (`id_ed25519`, mode 0600, in a 0700 folder, and `id_ed25519.pub`). Its public key is always authorized for the new user, so `ssh -i ~/Library/Application\ Support/Lada/SSH/id_ed25519 <user>@<address>` works once the VM runs. The private key has no passphrase and, like the rest of Application Support, is in Time Machine backups. Låda refuses to use the key when a key file is a link, belongs to another user, or the file or folder can be read by others. `id_ed25519.pub` is rebuilt from the private key when it's missing. A damaged private key (empty or unreadable) is replaced when no VM was given its public key; when one was, Låda says so and leaves it for you to restore or delete.
- **Settings → Quick Install:** the profiles by type, **Ubuntu (autoinstall)** and **Fedora, Rocky and AlmaLinux (kickstart)** built in, and your own. **Add Profile** (a new autoinstall or kickstart profile), **Duplicate**, **Make Default** (used for new VMs of that type unless you pick another in the wizard), **Reset** (built-ins, back to Låda's settings) and **Delete** (your own). **Show Generated File** previews the file for a VM named my-vm with the password hash hidden. Editing a profile never changes VMs already created. Stored in `~/Library/Application Support/Lada/QuickInstallProfiles.json` (mode 0600).

| Profile setting | Default | What it does |
|---|---|---|
| Hostname | `{name}` | The guest's host name; `{name}` is the VM's name in lowercase letters, digits and hyphens |
| Time zone | empty: this Mac's | An IANA time zone such as Europe/Stockholm |
| Locale | empty: this Mac's | The system language, such as sv_SE.UTF-8 (this Mac's language and region; en_US.UTF-8, with a note in the wizard and Settings, when Linux has none for them) |
| Keyboard | empty: this Mac's | The keyboard layout as an X11 name, such as se (from this Mac's current keyboard layout; us, with a note, when Låda knows no Linux name for it) |
| Disk | LVM (whole disk) | LVM or plain partitions; the whole VM disk is used either way |
| Packages | none | Extra packages (kickstart: also `@group` names), separated by spaces |
| Install updates during setup | on | Ubuntu: `updates: all` (off: security only); kickstart: `dnf -y upgrade` after installing |
| Allow password login over SSH | off | Keys always work; off turns password login over SSH off |
| Authorized SSH keys | none | One public key per line, added next to Låda's key |
| Extra config | empty | Autoinstall keys (YAML, under `autoinstall:`, such as `late-commands:`) or kickstart lines (such as a `%post` … `%end` section) appended to the file. Keys Låda writes itself (at any indentation), unknown keys, tabs (autoinstall), line breaks other than a plain new line (carriage returns, Unicode line separators) and invisible characters, and unclosed kickstart sections are refused with the reason. Every other text field refuses line breaks and invisible characters too |

#### VM snapshots

A snapshot keeps a VM's disk, boot storage (NVRAM or macOS auxiliary storage), identity and settings as APFS clones, and its memory too when it is taken while the VM runs or is paused (Låda pauses it for a moment, saves the memory into the snapshot, clones the files and lets it carry on). Clones share their blocks, so a snapshot takes space only as the VM changes afterwards. Snapshots live in the VM's bundle (`Snapshots/`), so deleting the VM deletes them; Duplicate doesn't copy them. They need the VM folder on an APFS volume (the Mac's own disk is).

- **Snapshots panel** (VM page): **Take Snapshot…**, **Snapshot Manager…**, and the path from **Base** through the snapshots to **You are here** (the VM's current state); click a step to open it in the Snapshot Manager. It also says how many snapshots and forks there are and how much space they use on their own (measured).
- **Snapshot Manager:** like VMware's, a tree from left to right: **Base** (the VM before its first snapshot), each snapshot after the one it was taken after (a camera with a clock when it holds the memory), and **You are here** after the snapshot the VM now descends from. Reverting to an older snapshot and taking a new one starts a fork on a row of its own. Click a node or move with the arrow keys; the panel below shows its name, date, kind, the snapshot before it, how many follow it, its space (what it uses of its own and what it shares, measured) and its note.
- **Take Snapshot…:** a name (Låda suggests "Snapshot <n>") and an optional note.
- **Revert to…:** only while the VM is shut down or saved. Låda asks what happens to the current state: **Take Snapshot, Then Revert** keeps it as a snapshot first, **Revert and Discard Changes** throws it away (with its saved state, if any). Nothing is changed until every file of the snapshot is staged, so a failed revert leaves the VM as it was; a revert that Låda couldn't finish (it quit half-way) blocks Start and new snapshots until you revert to any intact snapshot or choose **Keep Current Files…** (after a warning that the disk may be inconsistent); meanwhile the snapshot it was restoring can't be deleted and the current files can't be kept as a snapshot. The VM keeps its name and Start when Låda opens. A snapshot that holds the memory resumes from that moment on the next Start.
- **Delete…:** deletes that snapshot's files; the snapshots taken after it are kept and follow its parent. The VM itself doesn't change, and VMs cloned from the snapshot keep working.
- **Rename & Note…:** change the name and the note (double-click a snapshot does the same).
- **Clone to New VM…:** like a linked clone: a new, stopped VM whose disk and boot storage are APFS clones of the snapshot, so it shares the snapshot's blocks and only what either side changes later takes new space. It gets its own id, MAC address and machine identity, no saved state and no snapshots (a snapshot with memory starts the clone with a normal boot). On a volume without APFS clones the sheet says why and offers **Make a Full Copy** instead; Låda never copies the disk in full without asking.
- **Activity:** taking, reverting, deleting, renaming and cloning are logged. When a running VM can't be resumed after its snapshot, the entry is a warning that says the snapshot was taken and the VM is still paused.

#### VM Overview

**VM Overview** (first page of the sidebar's Virtual Machines group, ⌘4) shows the virtual machines at a glance, in the same layout as the container Overview. It shows only what Låda can read: macOS doesn't report how busy a guest's CPU or memory is, so the page counts the settings of running VMs instead.

- **Tiles:** **Running** (running or paused VMs of all VMs, and how many have a saved state), **macOS VMs** (running macOS VMs of the two macOS allows at once), **Allocated** (the vCPUs and memory of running VMs, next to this Mac's cores and memory; amber when they add up to more than the Mac has) and **VM Disk Use** (the space the VM bundles really take on disk, measured on each refresh, plus the image library's files).
- **Needs Attention:** a VM downloading its installer image (with the progress) or waiting for it (with the reason), a damaged VM bundle, and a library image whose file was moved or deleted. **Show** opens the VM on the Virtual Machines page; **Locate…** chooses the image's file again.
- **All Virtual Machines:** each VM's state, OS, vCPUs, memory and, while it runs, the address macOS's NAT gave it. **Start**, **Resume** (a paused VM, or one with a saved state), **Save** (save the state and stop) and **Stop** (ask the guest to shut down) work as on the Virtual Machines page and are logged in Activity; they are disabled while an update installs, and Start of a macOS VM is disabled while two macOS VMs run. **Open** shows the VM on the Virtual Machines page and **New VM** opens the New VM wizard.
- **Recent VM Activity:** the latest six Activity entries for virtual machines.


### 1. Overview Dashboard
- **Live Telemetry Charts**: CPU (weighted by each container's vCPUs), memory, network RX/TX and block I/O across all running containers, with a 5-minute history, hover readouts and peak/average.
- **Disk Space Donut**: This Mac's disk split into images, containers, volumes, other files and free space, next to the `container system df` breakdown with reclaimable space.
- **Packed Panel Layout**: Active Containers (busiest first), disk usage and recent operations pack into columns without gaps and reflow to one column in a narrow window.
- **One Poll Loop**: Containers, stats and port health are refreshed every 2 seconds while Låda is the active app (pausing when it is in the background), and views only redraw when a value actually changed.

### 2. Containers & Live Port Health

- **Container Table with Stack Groups**: Containers started from a stack are grouped under the stack's name in a collapsible row, with Start All / Stop All and Open in Stacks.
- **Container Folders**: **New Folder** groups containers and whole stacks in your own collapsible folders (one level; separate from the VM folders). Drag a container or stack row onto a folder or any row in it to move it in; drag it onto the "take it out of its folder" bar or a row outside the folders to move it out (a stack moves as a whole; its containers stay in it). Right-click a row for **Move to Folder** / **Remove from Folder**, a folder for **Rename…** (or double-click it) and **Delete Folder**, which only removes the folder. Folders sort by name above the other rows, rows inside them follow the table's sort, and with a status filter on only folders with matching rows show. Låda takes items out of folders only when it deletes them itself: a container deleted in Låda (Delete, bulk Delete, Prune Stopped, Reclaim Space) leaves its folder, and a stack leaves when Låda deletes its last container; a stack or Dockerfile redeploy keeps its place. Containers removed outside Låda (the `container` CLI, another tool) keep their folder entry, so a container created again with the same name returns to its folder. A folder's right-click **Remove Missing Items (N)** takes out the entries that match no current container or stack (offered only while the runtime is running and lists containers). Saved in `~/Library/Application Support/Lada/ContainerFolders.json` (the Mock Sandbox keeps them in memory only).
- **Select Several at Once**: Tick the row checkboxes (or ⌘-click / ⇧-click, ⌘A) to start, stop or delete many containers in one go; a stack row stands for all its members. The Images list works the same way for deleting images. Row actions (terminal · start · stop · delete) sit in four fixed columns, greyed out where they don't apply, so each icon lines up down the list.
- **8-Tab Inspector**: **Overview**, **Logs**, **Terminal**, **Files**, **Config**, **Network**, **Storage** and **Env**. Each container keeps its own tab, terminal session, folder and logs when you switch containers or sections.
- **Per-Container Disk Donut**: How much space the container's root filesystem image really uses on this Mac, and how much it can still grow (the smaller of the image's size and the Mac's free space). It is measured from the sparse `rootfs.ext4`, so it works for stopped containers too.
- **Live Port Health Probes**: Published ports are probed in the background and badged **HTTP Ready**, **TCP Ready** or **Unreachable**, with an Open button for HTTP.
- **Restart Policies**: **No**, **On failure**, **Always** or **Unless stopped**, chosen in the create wizard or the container's Overview (stored in `~/Library/Application Support/com.lada.desktop/restart-policies.json`). Låda restarts the container while Låda is running when it stops without a stop from Låda: after 2, 4, 8, 16, 32, then 60 seconds, and at most 5 times in 10 minutes before it gives up and says so in Activity. Stops, kills (KILL, TERM, INT, QUIT), restarts, deletes and container-system stops made in Låda are never undone, and a policy goes away with its container (a new container with the same name starts without one). If the container system stops on its own and comes back, containers with a policy that were running are started again; stopping it from Låda leaves them stopped. While a container has a policy, Låda opts out of App Nap. On failure works like Always because the runtime reports no exit code. If your `container` lists `--restart` in `container run --help`, new containers get `--restart <policy>` and the runtime restarts them instead. Settings → General → Startup has **Open Låda at Login** (off by default; if macOS asks, approve it in System Settings › Login Items) and **Auto-start Containers When Låda Opens** (off by default).
- **Crash Diagnostics**: When a container exits right after starting, Låda shows its output (`container logs`) and the VM boot log (`container logs --boot`).
- **Terminal.app Launch**: Open a running container's shell in macOS Terminal (`container exec -it <id> <shell>`).

### 3. In-Container File Browser & Editor (`Files` Tab)

- **Agentless Browsing**: Breadcrumbs, Quick Jump (`/`, `/etc`, `/var/log`, `/usr/share/nginx/html`, `/app`, `/tmp`), permissions, owners and sizes, using `container exec` (no shell) and `container copy`.
- **In-Place Editor**: Edit text files up to 1 MiB inside the running container; saving keeps the file's mode and owner. Binary and larger files are refused rather than truncated.
- **Upload & Download**: Byte-exact transfers between your Mac and the container, including drag and drop from Finder.

### 4. Interactive Terminal (`Terminal` Tab)
- **Real Terminal**: A native POSIX pseudo-terminal (`openpty`) running `container exec -it`, rendered by Låda's own VT100/xterm screen model: 16/256-colour and true-colour SGR, cursor movement, alternate screen (`vim`, `top`, `less`), scrollback and xterm key encoding.
- **Sessions Stay Open**: Each container keeps its session while you switch containers or sections.

### 5. Stacks (`docker-compose.yml`)

- **Starts Empty**: Build a stack yourself or start from a template. After a stack starts successfully, the screen clears and the stack lives on in Containers (Open in Stacks reopens its compose file).
- **Two-Way Stack Builder**: Add or edit services with a form (image with autocomplete or an Image Library preset, ports, settings, storage, start order) or type in the Compose File tab. Both stay in sync, and only the affected service is rewritten, so your comments are kept.
- **Dependency Order & DNS Aliases**: `depends_on` decides the start order (with `condition: service_healthy`, the dependent waits until the dependency's `healthcheck` passes; Låda runs the test with `container exec` every `interval`, up to `retries` failures after `start_period`), `build:` services are built first (tagged `<project>-<service>:latest`), named volumes are created (a size only when `driver_opts: size:` gives one), and each service gets its name (plus Compose `aliases:`) as a DNS alias on the stack's own `<project>_default` network (macOS 26+; `default` on older macOS), so peers reach it as e.g. `db`. Single-label names need a default DNS domain (Settings → Resources & DNS → DNS Domains: Create, then Make Default; the Stacks section shows a Fix button when one is missing); without one the stack log says which aliases were skipped.
- **Compose Keys**: `image`, `build` (`context`, `dockerfile`, `args`), `container_name`, `command`, `entrypoint`, `environment`, `env_file` (relative paths resolve next to the compose file, so save it first; `required: false` skips a missing file; regular files up to 1 MB). Env files, build contexts, Dockerfiles and bind mounts outside the compose file's folder are listed in the preview, and Start asks before using them, `labels`, `user`, `working_dir`, `ports`, `volumes`, `depends_on`, `networks` aliases, `healthcheck`, `mem_limit` and `cpus`. Anything else (for example `restart`, `privileged`, `secrets`) is listed in the stack preview as not applied, and kept as written when you edit the service in the form. Health checks wait at most 30 minutes per service; Cancel stops a start in progress.
- **28 Templates**: Website + PostgreSQL + Redis, WordPress + MySQL, LAMP (PHP + MariaDB + phpMyAdmin), Ghost + MySQL, Nextcloud + PostgreSQL + Redis, Drupal, Joomla, MediaWiki, Directus, Keycloak, n8n, Matomo, Metabase, Odoo, MongoDB + Mongo Express, PostgreSQL + Adminer, Gitea + PostgreSQL, Prometheus + Grafana, Uptime Kuma, Python API + Redis, NATS + Valkey, RabbitMQ, Caddy reverse proxy, Mailpit + private registry, Vault (dev mode), and three security stacks: **Vulnerable web lab** (OWASP Juice Shop on 127.0.0.1:3010, DVWA with MariaDB on 127.0.0.1:4280 and the ZAP desktop on http://127.0.0.1:8075/zap/), **Security scanners** (a Trivy server on 127.0.0.1:4955 with Nuclei, Gitleaks and Nmap kept running for the Terminal tab, Nuclei and Gitleaks each with a `/work` volume) and **Network forensics** (Zeek and Suricata, each with a `/pcap` volume: copy a capture in with the Files tab, then run `zeek -r /pcap/<file>` or `suricata -r /pcap/<file> -l /pcap`). The lab is intentionally vulnerable: its card says so, its compose file declares `networks: default: internal: true`, so Låda creates the stack network with `--internal` (macOS 26+). If no internal network can be had (older macOS, a network of that name that isn't internal, or the create fails), the stack doesn't start and the stack log says why; a compose file that makes only some of its networks internal is refused the same way (Låda runs a stack on one network), and its ports are published on 127.0.0.1 only. Images are pinned to arm64 builds and passwords are generated per use. Apps that reach their database by service name (`db`) need the default DNS domain described above; without it they stop when they can't connect. Open and save any `.yml`/`.yaml` compose file, with recent files.
- **Template and Recent Cards**: With no stack open, templates and recently opened compose files are cards in the Image Library's grid, under **Templates** and **Recent**. Each card shows the number of services and the host ports its compose file publishes (recent files show their folder and path); search by name or description, filter with **Show** (All, Templates, Recent), and **Open** loads it into the editor.

### 6. Docker Hub Image Library

- **Search & Curated Catalog**: Search Docker Hub or browse 47 curated presets across web servers, databases, caching & queues, languages & runtimes, base OS images, DevOps tools and security.
- **Security category**: OWASP ZAP (the ZAP desktop in your browser at http://127.0.0.1:8070/zap/, 2 GB of memory), OWASP Juice Shop (127.0.0.1:3000), CyberChef (127.0.0.1:8071), a Trivy server (127.0.0.1:4954, its database in a volume; `trivy image --server http://127.0.0.1:4954 <image>`), mitmproxy's mitmweb (proxy on 127.0.0.1:8072, web interface on 127.0.0.1:8073; the login link is in the container's logs), Kali Linux (a shell; install tools with `apt`), Nmap, Nuclei, Gitleaks, Zeek, Suricata (kept running with `sleep infinity` so you run the tool from the Terminal tab) and Vaultwarden (127.0.0.1:8074, data in a volume). Every port is published on 127.0.0.1 only.
- **Intentionally vulnerable images**: training targets such as Juice Shop carry an amber **Intentionally vulnerable** badge and deploy on the internal network `lada-lab` (host-only, `--internal`: reachable from this Mac through the published port; see the internal network note under [Upstream Runtime Compatibility](#upstream-runtime-compatibility-applecontainer-v171)), which Låda creates when it is missing (macOS 26+), checking the runtime's current network list first. If no internal network can be ensured (older macOS, a `lada-lab` that isn't internal, or the create fails), the Create sheet says why and won't create the container; it also refuses any network you pick that isn't internal. The rule follows the image, not the button: Run in Images, Containers → New, Duplicate and the Dockerfile editor put a known vulnerable image on `lada-lab` too, the Create sheet and the deploy refuse any other network, and a compose stack with such an image starts only when its network is internal. Låda knows these images by their reference (for example `bkimminich/juice-shop` or `ghcr.io/digininja/dvwa`, with any tag): a retagged copy, a local build or a mirror under another name isn't recognised, so keep those on `lada-lab` yourself. Keep them there and never publish their ports beyond 127.0.0.1.
- **Tuned for Apple `container`**: Database presets use a data subdirectory so the volume's `lost+found` never blocks initialisation, and database passwords are generated at deploy time. Presets start detached without `-i` (which `container run -d -i -t` rejects from a non-terminal), shell images get a TTY so they keep running, and runtimes without a long-running default idle for use from the Terminal tab. Every preset tag has an arm64 build, and all 47 presets were verified to start and keep running on `container` 1.7.1 (the 12 security presets on 2026-12-13).

### 7. Dockerfile Editor

- **IntelliSense**: beside the completion list, a reference for the highlighted suggestion: what the instruction does, how it works, its syntax, every parameter and flag (the one you're typing highlighted) and an example.
- **Code Completion While You Type**: Suggestions follow the cursor's context: instructions at the start of a line, then each instruction's arguments. That includes images on this Mac and from the library after `FROM`, build stages after `COPY --from=`, `ARG`/`ENV` names after `$`, flags (`--mount=type=cache`, `--chown=`, `--platform=`), ports, signals, earlier `WORKDIR`s and `USER`s, and OCI labels.
- **Syntax Highlighting**: Nordic palette tuned for light and dark mode, on the same glass as the rest of the app, with line numbers.
- **Starter Templates**: Nginx static site, Python HTTP service, Node.js 22, Swift 6, Go 1.23 and PostgreSQL 16 (ext4-tuned).
- **Live Linter with Quick Fixes**: Unpinned base image tags, `COPY`/`ADD` before `WORKDIR`, `apt-get install` without `-y`, PostgreSQL without a `PGDATA` subdirectory, and no `EXPOSE`.
- **Build & Run**: Edit the container name, ports, environment, storage, CPUs and memory with live name and port conflict checks, then build with live BuildKit output and run, or open the settings in the Create Container wizard.
- **Drag and Drop**: Drop a `Dockerfile`, `Containerfile`, `docker-compose.yml` or project folder anywhere on the window.

### 8. Container Machines

- **Machine Inspector**: like a container's, with **Overview** (details from `machine inspect`, live CPU, memory, network and disk charts, Run a Command), **Terminal** (the machine's real login shell as your user, via `container machine run -i -t`), **Files** (browse, edit, upload and download through the machine's container), **Logs** (machine or boot log), **Settings** (CPUs, memory, home-folder sharing, nested virtualization; save, or save and restart) and **Inspect** (raw JSON).
- **Open in Terminal.app** for a full native terminal, and state kept per machine when you switch.

### 9. Node Graph

- **Every Resource on One Canvas**: stacks, containers, container machines, images, networks, IP addresses, subnets, volumes, Mac folders, ports and registries, each with its own icon and colour.
- **Relationships**: *runs* (image), *attached to* (network), *has address* and *in subnet*, *mounts* (volume or Mac folder), *publishes* (port), *member of* (stack), *pulled from* (registry), and *same repository* for containers built from different tags of one image.
- **Layouts**: Force-Directed (Fruchterman–Reingold), Hierarchy (Sugiyama-style layers with crossing reduction), Radial (rings by distance from the selected node), Circular and By Type; overlapping nodes are always pushed apart.
- **Stopped resources**: a stopped container or machine is greyed out, and **Hide Stopped** in the header removes it, along with the ports, IP addresses and Mac folders only it used; the other nodes keep their places.
- **Interactive**: drag nodes (they keep their place), pan and zoom, hide resource types, hover for a node's configuration, and double-click to open it.

### 10. Networks and the Network Map

- **List**: every `container network` with its mode, IPv4 subnet, gateway and attached containers; create (with a free-subnet suggestion), inspect, delete and prune.
- **Map**: switch the header's **List | Map** to **Map** (Låda remembers the choice). Each network is a coloured zone with its name, IPv4 subnet (and IPv6, when it has one) and a wire. The pill at the start of the wire shows the gateway and mode (for example *gw .1 · NAT*) and has a dashed line up to **Mac · Internet**; internal (host-only) networks have no such line.
- **What hangs off a wire**: containers, container machines and virtual machines, each with a drop line labelled with its IPv4 address on that network. The address is the one the runtime reports (`container inspect`, `machine inspect`); a stopped container shows its configured network without an address. A workload on two networks sits between the two zones with a drop line into each (zones that share workloads are placed next to each other); on three or more, it gets one drop line per wire.
- **Låda's virtual machines** are in the purple, dashed **VM NAT (Låda)** zone. A running VM's address is shown when macOS has handed it one: Låda reads it from `/var/db/dhcpd_leases` by the VM's MAC address. Otherwise no address is shown.
- **Networks the runtime doesn't list** (a container still names a deleted network) get a grey, dashed zone with "network not found"; workloads with no network at all go into "No network reported".
- **How to use it**: hover a workload to light up its lines and the wires it touches (the rest dims); hover a wire for the network's subnet, gateway, mode and how many workloads are on it; click a workload to open its page. Drag a zone by its title, or drag a workload, to move it (a drag never opens it); positions are remembered on this Mac. A line that passes the wire of a network its workload isn't on hops over it. **Hide Stopped** hides stopped containers, machines and VMs, **Fit** fits the map in the window, **Re-arrange** puts everything back in its automatic place, and zoom with a pinch or the − / + buttons (bottom right); drag the background to pan.

### 11. Universal Search, Info Tips and Settings
- **Sidebar and top bar**: the sidebar groups pages into Containers (Overview, Containers, Images, Dockerfile Editor), Virtual Machines (VM Overview, Virtual Machines), Infrastructure (Networks, Volumes, Container Machines, Node Graph, Registries), Library (Image Library, Compose Stacks, VM Library; click the heading to fold it, and Låda remembers it) and System (Activity, Settings). Låda's icon and name sit at the left of the top bar; Refresh, Settings and Search everything at its right end.
- **Search Everything** from the toolbar (at the right end of the top bar): containers, stacks, images, container machines, volumes, networks, registries, Image Library presets and pages, each with its type, where it lives and its state. ↑↓ to move, Return to open.
- **ⓘ Info Tips**: hover cards explain sections, settings and form fields across the app.
- **Create Sheets**: networks, volumes, container machines and registry logins share one layout with live validation (duplicate names, overlapping subnets, sizes vs. free space), a command preview and plain-language hints.
- **Appearance**: ten accent themes shown as swatches, light/dark/system, and an Interface Density setting (Compact: smaller controls, tighter panels and rows).
- **Default DNS for Containers** (Settings → System & Runtime, container 1.7.1 or newer): nameservers (IPv4 or IPv6 addresses), search domains and resolver options (`rotate`, `ndots:2`, `timeout:1`…), separated by commas or spaces and checked as you type. A preview shows the `[container.dns]` table Låda writes to `~/.config/container/config.toml` (or `$XDG_CONFIG_HOME/container/config.toml`); Save changes only the `nameservers`, `searchDomains` and `options` lines and leaves `domain`, comments and other tables as they are (an empty field removes its line). The runtime reads the file when its services start, so restart them (**Restart Runtime Services**); containers created afterwards get these settings unless they pass their own `--dns` flags, and running containers keep theirs. Files Låda can't edit safely (dotted keys, inline tables, multi-line lists) are left alone, with the lines to add by hand. On older runtimes the card is greyed out and says which version is needed.
- **DNS Domains** (Settings → Resources & DNS): list, create and delete local DNS domains, and choose the default domain. Creating or deleting one needs your Mac password: Låda opens Terminal, which runs `sudo container system dns create|delete <name>`, and then watches the domain list for up to 90 seconds. Make Default writes only `[dns] domain` in `~/.config/container/config.toml` (or `$XDG_CONFIG_HOME/container/config.toml` when that is set in Låda's own environment; a value only in your shell profile doesn't reach an app opened from the Dock) and offers to restart the runtime services, which read the file when they start. A symlinked file is edited at its target with its permissions kept. If `dns` is written in a form Låda doesn't edit safely (a dotted key such as `dns.domain = …`, an inline table, a quoted `["dns"]` header, mixed line endings), Låda leaves the file alone and shows the lines to change by hand.
- **Error fixes**: common failures are explained in plain words with a fix button: create a missing DNS domain, start the container system, start the builder, pull a missing image, or find a free host port.
- **About**: version, runtime and Mac details with Copy Version Info.

### 12. Activity (Audit Log)
Activity is a persistent audit log of what you do in Låda; it is no longer cleared when Låda quits.
- **What is logged:** every operation Låda records (create, start, stop, delete, pull, push, build, login, VM actions, settings that change the runtime, update checks) with its start and finish times, category, title, result (Succeeded, Failed or Warning), the command it ran, how long it took, a correlation ID, your macOS user name and Låda's version. Secrets (passwords, tokens, keys) are removed before anything is saved, and your home folder is written as `~`. A "Running" note (for example while Låda waits for Terminal) shows only while it lasts; the finished operation is saved as its own entry.
- **Where:** `~/Library/Application Support/Lada/Activity/`, one JSON Lines file per month (`activity-YYYY-MM.jsonl`, by UTC month) plus `activity-head` (the last entry), `activity-genesis` (the first entry ever) and `activity-pruned` (where retention cut the chain). The folder is private to your user (0700, files 0600), and lines are only ever added, never rewritten. **Settings → General → Activity Log** has Show in Finder.
- **Retention:** **Keep Activity For** in Settings → General: 30, 90 (default) or 365 days, or Forever. When Låda opens, monthly files that ended before that are deleted, and Activity says which months went. Nothing else deletes entries: **Delete Log…** (in the same place, after a confirmation) deletes the whole log, and the new log starts with an entry saying so.
- **Browsing:** the page shows the saved history newest first, 200 entries at a time (**Load More** for older ones), with a search field (title, detail, command, correlation ID) and filters for the period (last 24 hours, 7, 30, 90 or 365 days, all time, or a custom date range), the category and the result.
- **Verify Log:** each saved entry holds the SHA-256 of the entry before it, and `activity-head` holds the hash of the last one. Verify Log checks the whole chain and either says the log is intact or names the file and line where it breaks: an entry that was edited, entries that were removed, or entries missing at the end. Verify follows the chain itself rather than the file names, so entries written while the Mac's clock was set ahead still check out; while a file is dated in the future it says the log can't be fully verified and names that file. An entry may point at an entry that retention deleted only where `activity-pruned` records that cut, so removing the oldest file or the first lines by hand is reported, and a log started again with a new first entry is reported too. Two entries that follow the same entry are always reported as a change. A log written by unreleased 1.31 test builds while the Mac's clock was set ahead may verify as changed for that reason; delete it in **Settings → General → Activity Log → Delete Log…** to start a clean one. If Låda stopped between saving an entry and updating `activity-head`, the log still verifies and the next entry repairs the head. Two copies of Låda running at once (for example a development build next to the installed app) take turns through a lock file (`.lock`), so their entries form one chain. A line cut off by a crash or a full disk stays one damaged line (the next entry starts on a new line and follows the last readable entry), and Verify Log reports damaged lines as damaged rather than changed. A damaged line loses only that line: the page and exports leave it out and say which file it is in, Verify Log names it, and a file or folder Låda can't read is reported as such, never as an empty or intact log. The chain shows changes; it doesn't stop someone with access to your user account from rewriting the whole log.
- **Export:** **Export → JSON Lines… / CSV…** saves the entries the filters show, oldest first, with secrets removed again (CSV columns: `timestamp` (finish), `started_at`, `id`, `correlation_id`, `category`, `title`, `detail`, `command`, `outcome`, `duration_ms`, `user`, `version`). In CSV, a cell that a spreadsheet would run as a formula starts with `'`.

### 13. Menu Bar Popover
- A `MenuBarExtra` with runtime status, running containers with live CPU and memory, and one-click Open in Browser, Terminal, Start and Stop, plus New Container and Stacks.

## Updates

Låda updates itself from its [GitHub releases](https://github.com/jozeta/Lada-desktop-mac/releases):

- **When:** once at every start, after the first refresh so start-up isn't slowed, and whenever you choose **Låda → Check for Updates…** or **Check Now** in Settings → General → Updates. The check at start is silent when Låda is up to date or offline; a manual check always tells you the result.
- **What it checks:** the latest published release (drafts and pre-releases are never offered), and only if its version is newer than yours. The download is the release's `Lada-<version>-macOS-arm64.zip`, at most 400 MB, from GitHub over HTTPS only.
- **Verification:** the unpacked download must be exactly one `Lada.app` with Låda's bundle identifier and the release's version, signed with the same Developer ID team as the running Låda and notarized by Apple. Anything else is refused with the reason in plain words, and the download is deleted.
- **Install:** Låda asks first (**Install and Restart** or **Later**, with the release notes as plain text). Running virtual machines get the Save / Stop / Cancel choice from quitting. Låda then replaces itself and opens the new version; if replacing fails, the old version stays. **Later** offers the update again at the next start.
- **When Låda can't replace itself** (a development build, running from the disk image or another read-only place, a folder you can't change, or a build without a Developer ID), the prompt offers **View Release** to download it yourself.

| Setting (Settings → General → Updates) | Default | What it does |
|---|---|---|
| Check for Updates at Startup | On | Checks GitHub once each time Låda starts |

Nothing updates until a release with the zip is published on GitHub.

---

## Upstream Runtime Compatibility (`apple/container` v1.7.1)

| Capability | Upstream `container` 1.7.1 CLI / Service | Låda Support Status |
|---|---|---|
| **Host Baseline** | Apple silicon (`arm64`) + macOS 26+ | **Supported** — Verified by `RuntimeDiscoveryService` & `RuntimeHealthService` |
| **System Lifecycle** | `container system start \| stop \| status \| version \| df \| logs \| property \| dns \| kernel` | **Supported** — Dashboard, Setup Wizard, Menu Bar Popover, and Settings → System & Runtime |
| **Local DNS Domains** | `container system dns list \| create \| delete` (create and delete need administrator rights); default domain in `config.toml` `[dns] domain` (`system property set` was removed in 1.0.0) | **Supported** — Settings → Resources & DNS; create and delete run with `sudo` in Terminal.app, Låda never holds the password |
| **Default DNS for Containers** | `config.toml` `[container.dns]`: `nameservers`, `searchDomains`, `options` (1.7.1+, apple/container#1614), used by `container run`, `container build` and `container builder start` when no `--dns`, `--dns-search` or `--dns-option` is given; read when the container services start | **Supported (1.7.1+)** — Settings → System & Runtime → Default DNS for Containers: validated fields, a TOML preview, Save (only these three keys change; `domain` and the rest of the file stay as they are) and Restart Runtime Services. Greyed out, with the reason, on older runtimes |
| **Container Lifecycle** | `container run \| create \| start \| stop \| kill \| delete \| clean \| prune \| ls \| inspect \| logs \| stats \| exec \| export` (Låda's Restart is `stop` + `start`; upstream has no `restart`) | **Supported** — Container table with stack groups, creation wizard, 8-tab inspector, live command preview, Kill submenu with signal choice, Inspect JSON sheet |
| **In-Container File Browser** | `container copy` for transfers; `container exec` (no shell) for `ls`, `mkdir`, `rm`, `stat` | **Supported** — Directory browser, editor for text files up to 1 MiB (keeps mode and owner on save), byte-exact upload and download |
| **Multi-Container Stacks** | `docker-compose.yml` / `compose.yaml` orchestration | **Supported** — Topological service ordering, `build:`, `healthcheck` with `service_healthy` waits (via `container exec`), `env_file`, named volumes, a `<project>_default` network per stack on macOS 26+, service names as DNS aliases (needs a default DNS domain for single-label names) |
| **DNS Aliases** | `--network <name>,alias=<name>` (1.6.0+) | **Supported** — Create Container wizard (validated against upstream rules), Networking tab, Compose `aliases:` |
| **Interactive Terminal** | `container exec -i -t <id> <shell>` | **Supported** — Native POSIX pseudo-terminal (`openpty`) with an xterm-compatible screen model, and a macOS `Terminal.app` launcher |
| **OCI Images & Docker Hub** | `container image list \| inspect \| pull \| push \| tag \| delete \| prune \| save \| load` | **Supported** — Multi-platform variant inspection, layer history, tar archive save/load, Docker Hub catalog |
| **Image Builds** | `container build`, `container builder start \| status \| stop \| delete` | **Supported** — In the Dockerfile Editor: code completion, linter, live BuildKit output, build and run, advanced options (build args, target, no cache, pull, labels, secrets, SSH, output); builder controls on the Overview |
| **Virtual Networks (`vmnet`)** | `container network list \| create \| inspect \| delete \| prune` | **Supported** — Isolated NAT networks, IPv4/IPv6 CIDR validation, attached container topology |
| **Named Volumes & VirtioFS** | `container volume list \| create \| inspect \| delete \| prune` | **Supported** — Ext4 sparse volume sizing (`-s`), journal mode (`ordered`, `writeback`, `journal`), Finder reveal |
| **Container Machines** | `container machine list \| create \| inspect \| stop \| delete \| set \| set-default \| logs \| run` (start = `machine run … true`); `machine.*` defaults from `system property list`; `stats`, `exec` and `copy` on the machine's `containerId` | **Supported** — Inspector with live charts, login-shell terminal, file browser, logs, settings (save and restart), Terminal.app |
| **OCI Registries** | `container registry login --password-stdin \| logout \| list` | **Supported** — macOS Keychain (`Security.framework`) credential storage + stdin piping (never passed in CLI argv) |
| **Nested Virtualization** | `--virtualization` (`CONFIG_KVM=y` on Apple silicon M3+) | **Supported (Hardware-Gated)** — Automatically enabled on M3/M4/M5 chips; explained when unavailable |
| **Path Masking** | `--masked-path`, `--read-only-path` | **Experimental** — Clearly badged as experimental since `container` 1.5.0 |
| **Runtime Health** | `container system status`, `system version` | **Supported** — Flags a CLI/API-server version mismatch (e.g. after upgrading without restarting services) with a Restart Services action, and runtimes older than 1.6.0 for GHSA-vgrw-36j7-r93w and GHSA-fqxg-rrf3-358v |
| **Kubernetes Clusters** | `container cluster create \| list \| delete \| write-config` (experimental; 1.7.1 adds `--shared-image-store` and worker `--workers count=,cpus=,memory=`, removes `load-image`, shows one row per cluster in `list`, and container lifecycle commands no longer act on cluster nodes) | **Not supported** — Låda doesn't manage clusters; cluster node containers are left alone |
| **Commit** | `container commit <id> <reference>` (1.6.0+) | **Supported** — "Save as Image…" on the container menu and inspector, gated on runtime 1.6.0+ |
| **Runtime 1.7.1** | Tested on 1.7.1. From its release notes: `container stats` JSON gains `cpuUtilization`; image snapshots and container filesystems are excluded from Time Machine; the default kernel is Kata 4.3.1 (`vmlinux-6.18.56-208-debug`, `container system kernel set --recommended`); Containerization 0.54.0 and vminit 0.54.0; builder shim 0.13.3 and `container build` fixes; default DNS in `config.toml` (row above). Internal networks: checked on 1.7.1 (2026-12-13, an Alpine container on a new `--internal` network), containers reached no outside address (TCP to 1.1.1.1:443, 8.8.8.8:53 and an Apple server, HTTP, ping; the gateway didn't answer on port 53 either) and got no DNS answers, while the same probe on `default` reached them; apple/container #2062 reported outbound TCP getting through | **Supported** — Låda uses `cpuUtilization` when present (falls back to CPU time deltas), shows the kernel and builder image the runtime reports, and needs nothing for the Time Machine exclusion. All 35 earlier Image Library presets start and keep running on 1.7.1 (`LADA_LIVE_PRESETS=all`), and the 12 security presets were checked the same way on 2026-12-13 |
| **Restart Policies** | `--restart` (not in 1.6.1 or 1.7.1; apple/container#286) | **Supervised by Låda** — Låda restarts containers itself (backoff 2–60 s, gives up after 5 restarts in 10 minutes). `--restart` is passed only when `container run --help` lists it, and blocked by `ValidationUtils` otherwise |

---

## Project Architecture

```text
Lada/
├── App/
│   ├── LadaApp.swift                      # SwiftUI @main entry point, MenuBarExtra, keyboard shortcuts
│   ├── AppDelegate.swift                  # Window lifecycle, dock menu, quit behavior
│   ├── AppState.swift                     # @MainActor state coordinator, single poll loop & drag-and-drop
│   ├── ContainerWorkspaces.swift          # Per-container inspector state (tab, terminal, files, logs)
│   ├── StackWorkspace.swift               # The Stacks screen's compose file and deploy state
│   ├── UniversalSearchPanel.swift         # Toolbar search results panel
│   ├── AppVersion.swift                   # Version shown in About (kept in sync by Scripts/bump-version.sh)
│   ├── UpdateController.swift             # Check for Updates: check, download, prompt, install and restart
│   └── MainWindowView.swift               # NavigationSplitView shell, global drop overlay, status bar
├── Core/
│   ├── Models/                            # Typed models & deterministic CLI argument builders
│   ├── Errors/LadaError.swift             # Structured error taxonomy & actionable remediation
│   ├── Utilities/
│   │   ├── ComposeParser.swift            # Multi-container docker-compose.yml parser & topological planner
│   │   ├── ComposeDocument.swift          # Edits one service block at a time (two-way Stacks sync)
│   │   ├── ComposeDeploy.swift            # env_file, healthcheck wait, durations for stack starts
│   │   ├── DockerfileCompletionEngine.swift # Context-aware Dockerfile completions
│   │   ├── ResourceGraph.swift            # Node Graph model, relationships and layout algorithms
│   │   ├── UniversalSearch.swift          # Search across every resource
│   │   ├── CreateSheetHelpers.swift       # Subnet overlap/suggestion, size parsing, name checks
│   │   ├── ExternalTerminalScript.swift   # Quoted Terminal.app launcher scripts
│   │   ├── DiskSpace.swift                # Host and per-container disk measurements for the donuts
│   │   ├── ImageReferenceSuggester.swift  # Image name autocomplete
│   │   ├── SecretGenerator.swift          # Random database passwords for presets and templates
│   │   ├── DockerfileParser.swift         # Dockerfile / Containerfile parser & auto-configuration builder
│   │   ├── PortHealthProber.swift         # Live TCP & HTTP port reachability prober
│   │   ├── SecretRedactor.swift           # Automatic secret/token masking for logs & CLI previews
│   │   ├── StructuredLogger.swift         # Privacy-aware ring buffer + os.Logger
│   │   ├── KeychainService.swift          # macOS Keychain & in-memory test credential stores
│   │   └── ValidationUtils.swift          # Upstream-aligned naming, CIDR, MAC, and port validators
│   └── Configuration/
│       └── AppPreferences.swift           # UserDefaults-backed app settings (separate from runtime config)
├── Runtime/
│   ├── CommandRunner.swift                # Non-shell Process actor with stdout/stderr streaming & cancellation
│   ├── ContainerRuntimeService.swift      # Service protocol for live & mock implementations
│   ├── ContainerCLIClient.swift           # Live integration with Apple's `container` CLI
│   ├── ContainerFileOperations.swift      # Files tab: list, read, write via exec (no shell) and copy
│   ├── DockerHubService.swift             # Curated OCI catalog & live Docker Hub search API client
│   ├── MockContainerRuntimeService.swift  # Deterministic simulation service for tests & sandbox preview
│   ├── RuntimeDiscoveryService.swift      # Hardware/OS sysctl checks & CLI binary discovery
│   ├── RuntimeHealthService.swift         # 10-point prerequisite evaluator + HTTPS/SHA-256/pkgutil verifier
│   ├── RuntimeCapabilities.swift          # Feature-capability matrix evaluator
│   ├── OutputParsers/
│   │   └── ContainerOutputParser.swift    # JSON/text parsers for all `container` subcommands
│   └── VirtualMachines/                   # Virtualization framework VMs; Images/ catalog, library, downloads
├── Features/
│   ├── Setup/SetupWizardView.swift
│   ├── Dashboard/DashboardView.swift      # Telemetry charts, disk donut, packed panels
│   ├── Containers/
│   │   ├── ContainersView.swift           # Container table with collapsible stack groups
│   │   ├── StackGroupSummaryView.swift    # Inspector for a selected stack group
│   │   ├── ContainerDetailView.swift      # 8-tab container inspector
│   │   ├── ContainerFileBrowserView.swift # In-container file browser, viewer/editor & host import/export
│   │   └── CreateContainerWizardView.swift
│   ├── Stacks/StacksView.swift            # Stack builder: services form, compose file, logs
│   ├── Stacks/StackServiceEditorView.swift # Add/edit one service (writes the compose file)
│   ├── Terminal/InteractiveTerminalView.swift # PTY session and terminal canvas
│   ├── Terminal/TerminalScreen.swift      # VT100/xterm screen model
│   ├── Terminal/TerminalScreenRenderer.swift
│   ├── Images/ImagesView.swift            # Local OCI image manager & layer inspector
│   ├── ImageLibrary/ImageLibraryView.swift # Docker Hub search & 1-click preset deployment
│   ├── Editor/DockerfileEditorView.swift  # Dockerfile Editor: completion, linter, build & run
│   ├── Networks/NetworksView.swift        # vmnet virtual network manager (List | Map)
│   ├── Networks/NetworkMapView.swift      # Network Map: subnet zones, wires, workloads and addresses
│   ├── Volumes/VolumesView.swift          # Ext4 sparse volume & VirtioFS manager
│   ├── Machines/MachinesView.swift        # Container Machines list and New Container Machine
│   ├── Machines/MachineDetailView.swift   # Machine inspector (overview, terminal, files, logs, settings)
│   ├── NodeGraph/NodeGraphView.swift      # Relationship graph canvas
│   ├── VirtualMachines/                   # VM list, New VM wizard, VM Library page
│   ├── Registry/RegistriesView.swift      # OCI registry authentication manager
│   ├── MenuBar/MenuBarPopoverView.swift   # macOS menu bar quick-control popover
│   ├── Activity/                          # Activity page: saved audit log, filters, Verify, Export
│   └── Settings/SettingsView.swift        # Settings (incl. About)
├── Shared/
│   ├── DesignSystem/NordicTheme.swift     # Tokens, frosted glass, backdrop, syntax palette
│   ├── Icons/LadaIcons.swift              # Custom 1.5pt geometric SwiftUI Shape vector icons
│   ├── Components/ReusableComponents.swift # Charts, headers, badges, editors
│   ├── Components/MasonryLayout.swift     # Gap-free packed panel layout
│   ├── Components/NordicDonutChart.swift  # Hollow pie chart for disk space
│   ├── Components/NordicSheet.swift       # Shared create-sheet layout, fields, command preview
│   ├── Components/NordicInfoTip.swift     # ⓘ hover cards
│   ├── Components/FloatingGlassPanel.swift # Frosted floating panels (completion, search)
│   ├── Components/ImageReferenceField.swift # Image field with autocomplete
│   └── Accessibility/AccessibilityIdentifiers.swift
├── Resources/
│   ├── AppIcon.icns
│   ├── Info.plist
│   └── Lada.entitlements
└── Tests/
    ├── UnitTests/
    ├── IntegrationTests/
    └── UIAutomationTests/
```

---

## Building, Testing, and Packaging

### Prerequisites
- **macOS 15.0+** to build and run the Låda application UI (`macOS 26+` on Apple silicon required by Apple's `container` runtime for live Linux micro-VM execution).
- **Swift 6.0+** / **Xcode 16+**.
- Apple's [`container`](https://github.com/apple/container) CLI installed at `/usr/local/bin/container` or `/opt/homebrew/bin/container` (Låda also includes a built-in Setup Wizard and Mock Sandbox mode).

### Build & Run via SwiftPM
```bash
swift build
swift run Lada
```

### Run Automated Test Suites
```bash
swift test
# README screenshots (Mock Sandbox data), written as readme-<name>-<light|dark>.png:
LADA_SNAPSHOT_DIR=/tmp/lada-shots swift test --filter testReadmeScreenshots
```

### Versioning
Every commit bumps the version: `Scripts/bump-version.sh minor` for features, `patch` for fixes. It updates `Lada/Resources/Info.plist`, the Xcode project and `Lada/App/AppVersion.swift`, and turns the CHANGELOG's Unreleased section into the new version's section.

### Package Native `Lada.app` Bundle & `.dmg`
```bash
chmod +x Scripts/package-app.sh
./Scripts/package-app.sh
open "build/Lada.app"
```

### USB device passthrough: signing

Passing physical USB devices through to VMs uses Apple's AccessoryAccess framework (macOS 27), which
only works in an app signed with the restricted `com.apple.developer.accessory-access.usb`
entitlement. Låda checks the running binary for it and, while it is missing, the USB menu explains
what to enable instead of listing devices. The entitlement is deliberately **not** in
`Lada/Resources/Lada.entitlements`: `Scripts/sign-debug.sh` and `Scripts/package-app.sh` sign with that
file, and a restricted entitlement without a matching provisioning profile stops the app from
launching. To enable it:

1. In the Apple Developer account (Certificates, Identifiers & Profiles → Identifiers), create an
   explicit App ID for Låda's bundle identifier (`app.lada.desktop`, from `Lada/Resources/Info.plist`)
   and enable the **Claim USB Accessory** capability (Apple may have to approve the request first;
   wildcard App IDs can't carry it).
2. Under Profiles, create a **Developer ID** provisioning profile for that App ID with your Developer
   ID Application certificate, and download it.
3. Build with it: `LADA_USB_PROFILE=~/path/to/profile.provisionprofile Scripts/package-app.sh`.
   `Scripts/sign-usb.sh` (which the package script calls; it also signs an already built
   `Lada.app` on its own: `Scripts/sign-usb.sh Lada.app profile.provisionprofile`, but then doesn't
   notarize: the new signature drops an earlier notarization, so notarize and staple again before
   handing that app on) first checks
   that the profile is for `TEAMID.app.lada.desktop`, grants the USB entitlement, hasn't expired
   and lists the signing certificate, and stops with the reason if not. It then embeds the
   profile as `Contents/embedded.provisionprofile` and signs with `Lada.entitlements` plus
   `com.apple.developer.accessory-access.usb`, `com.apple.application-identifier` and
   `com.apple.developer.team-identifier` taken from the profile.

The profile is tied to the Developer ID certificate it was made with: when that certificate is
renewed, make the profile again. A Låda installed from a release without the profile (for
example through the in-app updater) has no USB passthrough until it is built and signed this way.

---

## License

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.
