# Security Policy

## Reporting a vulnerability

Please **do not open a public issue** for security problems.

Report it privately through GitHub instead: go to the **Security** tab of this repository and click
**Report a vulnerability** ([direct link](https://github.com/jozeta/Lada-desktop-mac/security/advisories/new)).
Include what you found, how to reproduce it, and the impact you expect.

This is a personal project maintained in spare time. You can expect an acknowledgement within a
week. Fixes are released as soon as practical, and you'll be credited in the advisory unless you
prefer otherwise.

## Scope

Of particular interest: command injection into the `container` CLI, credentials leaking into logs or CLI previews, and Keychain misuse.

Two paths download code or data from the internet, and are in scope too:

### Updater (Settings > Updates, "Check for Updates…")

- **What it trusts:** the latest published release of `jozeta/Lada-desktop-mac` on GitHub, read from
  `api.github.com` over HTTPS. Every request, every redirect and the final response must be HTTPS to
  `api.github.com`, `github.com`, `objects.githubusercontent.com` or
  `release-assets.githubusercontent.com`; anything else is refused.
- **Download:** only the asset named exactly `Lada-<version>-macOS-arm64.zip`, at most 400 MB, with the
  size the release lists. It is saved under a fixed name in a new `LadaUpdate-<UUID>` folder in the
  user's temporary folder and unpacked there with `ditto` (no shell). The unpacked tree must hold
  exactly one `Lada.app` and no symlink that points outside it.
- **Verification:** the app must have Låda's bundle identifier, exactly the release's version (newer
  than the running one), a valid code signature (strict, all architectures, nested code) and satisfy
  one code requirement: Apple's Developer ID anchor, the leaf certificate's team equal to the running
  copy's Team ID, Låda's bundle identifier, and `notarized`. A copy without a Developer ID Team ID
  (debug builds) never installs updates.
- **Install:** the verified app waits in the temporary folder until you choose Install and Restart, so
  it is moved to a staging folder on the same volume and **verified again in full** right before it
  replaces Låda. Leftover `LadaUpdate-*` folders from earlier sessions are deleted at launch.
- **Out of scope:** a compromised GitHub account or Developer ID signing key; there is no rollback copy
  if a correctly signed new version doesn't start.

### VM image downloads (VM Library, New VM)

- **Hosts:** HTTPS only, to `mesu.apple.com`, `updates.cdn-apple.com`, `cdimage.ubuntu.com`,
  `download.fedoraproject.org`, `dl.fedoraproject.org` and `cdimage.debian.org`.
- **Checksum sources (trust anchors):** Apple's restore-image catalog (`mesu.apple.com`, SHA-1 per
  image, URLs on `updates.cdn-apple.com` only), a built-in list of older macOS releases, and the
  distributions' published checksum lists (`SHA256SUMS` / `CHECKSUM`, SHA-256). These follow no
  redirect at all. The lists are trusted on HTTPS alone; their GPG signatures are not checked.
- **Image files:** may follow HTTPS redirects to allowed hosts, and from `cdimage.debian.org` to any
  HTTPS mirror (Fedora images come from `dl.fedoraproject.org`, which hands out no mirrors), because the whole file (resumed bytes included) is hashed against the published
  checksum before it is kept. A download is stopped and its partial file deleted once it exceeds the
  image's known size, or 20 GB (Linux) / 40 GB (macOS) when no size is known.

## Supported versions

Only the latest version on the `main` branch receives security fixes.
