import XCTest
@testable import Lada

/// SHA-512 crypt against the test vectors published with the algorithm
/// (https://www.akkadia.org/drepper/SHA-crypt.txt, "tests2").
final class SHA512CryptTests: XCTestCase {
    func testPublishedVectors() throws {
        let vectors: [(setting: String, password: String, expected: String)] = [
            ("$6$saltstring", "Hello world!",
             "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1"),
            ("$6$rounds=10000$saltstringsaltstring", "Hello world!",
             "$6$rounds=10000$saltstringsaltst$OW1/O6BYHV6BcXZu8QVeXbDWra3Oeqh0sbHbbMCVNSnCM/UrjmM0Dp8vOuZeHBy/YTBmSK6H9qs/y3RnOaw5v."),
            ("$6$rounds=5000$toolongsaltstring", "This is just a test",
             "$6$rounds=5000$toolongsaltstrin$lQ8jolhgVRVhY4b5pZKaysCLi0QBxGoNeKQzQ3glMhwllF7oGDZxUhx1yxdYcz/e1JSbq3y6JMxxl8audkUEm0"),
            ("$6$rounds=1400$anotherlongsaltstring",
             "a very much longer text to encrypt.  This one even stretches over morethan one line.",
             "$6$rounds=1400$anotherlongsalts$POfYwTEok97VWcjxIiSOjiykti.o/pQs.wPvMxQ6Fm7I6IoYN3CmLs66x9t0oSwbtEW7o7UmJEiDwGqd8p4ur1"),
            ("$6$rounds=77777$short", "we have a short salt string but not a short password",
             "$6$rounds=77777$short$WuQyW2YR.hBNpjjRhpYD/ifIw05xdfeEyQoMxIXbkvr0gge1a1x3yRULJ5CCaUeOxFmtlcGZelFl5CxtgfiAc0"),
            ("$6$rounds=123456$asaltof16chars..", "a short string",
             "$6$rounds=123456$asaltof16chars..$BtCwjqMJGx5hrJhZywWvt0RLE8uZ4oPwcelCjmw2kSYu.Ec6ycULevoBK25fs2xXgMNrCzIMVcgEJAstJeonj1"),
            ("$6$rounds=10$roundstoolow", "the minimum number is still observed",
             "$6$rounds=1000$roundstoolow$kUMsbe306n21p9R.FRkW3IGn.S9NPN0x50YhH1xhLsPuWGsUSklZt58jaTfF4ZEQpyUNGc0dqbpBYYBaHHrsX.")
        ]
        for vector in vectors {
            XCTAssertEqual(try SHA512Crypt.hash(vector.password, setting: vector.setting), vector.expected, vector.setting)
        }
    }

    func testNewHashesUseARandomSaltOfSixteenCharacters() throws {
        let a = try SHA512Crypt.hash("correct horse")
        let b = try SHA512Crypt.hash("correct horse")
        XCTAssertNotEqual(a, b)
        let parts = a.split(separator: "$")
        XCTAssertEqual(parts.first, "6")
        XCTAssertEqual(parts[1].count, 16)
        XCTAssertTrue(parts[1].allSatisfy { SHA512Crypt.alphabet.contains($0) })
        XCTAssertEqual(try SHA512Crypt.hash("correct horse", setting: "$6$" + parts[1]), a)
        XCTAssertFalse(a.contains("correct horse"))
    }

    func testBadSettingsAreRefused() {
        XCTAssertThrowsError(try SHA512Crypt.hash("x", setting: "$5$salt"))
        XCTAssertThrowsError(try SHA512Crypt.hash("x", setting: "$6$sa$lt"))
    }
}

/// Låda's own SSH key (installed by Quick Install, used to reach the VM over SSH).
final class LadaSSHKeyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-ssh-\(UUID().uuidString)/SSH")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    func testKeyIsCreatedOnceWithPrivateFilesOnly() throws {
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        XCTAssertTrue(key.publicKeyLine.hasPrefix("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI"), key.publicKeyLine)
        XCTAssertTrue(key.publicKeyLine.hasSuffix(" lada@test"))
        let attributes = try FileManager.default.attributesOfItem(atPath: key.privateKeyURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        XCTAssertEqual((folderAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let again = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        XCTAssertEqual(again.publicKeyLine, key.publicKeyLine)
        let pem = try String(contentsOf: key.privateKeyURL, encoding: .utf8)
        XCTAssertTrue(pem.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n")) // secret-scan:allow (PEM header text, no key)
        XCTAssertTrue(pem.hasSuffix("-----END OPENSSH PRIVATE KEY-----\n"))
    }

    /// OpenSSH itself reads the private key and derives the same public key.
    func testOpenSSHReadsThePrivateKey() throws {
        let keygen = "/usr/bin/ssh-keygen"
        guard FileManager.default.isExecutableFile(atPath: keygen) else { throw XCTSkip("no ssh-keygen") }
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: keygen)
        process.arguments = ["-y", "-f", key.privateKeyURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let derived = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(derived.split(separator: " ").prefix(2), key.publicKeyLine.split(separator: " ").prefix(2))
    }

    func testLinksForeignModesAndLeftoversAreHandled() throws {
        let fm = FileManager.default
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        // A link in place of the private key is refused, even to a 0600 file.
        let elsewhere = folder.deletingLastPathComponent().appendingPathComponent("other")
        try fm.moveItem(at: key.privateKeyURL, to: elsewhere)
        try fm.createSymbolicLink(at: key.privateKeyURL, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try LadaSSHKey.ensure(in: folder, comment: "lada@test"))
        try fm.removeItem(at: key.privateKeyURL)
        // Only the public key left (an interrupted first run): a new pair is made.
        let fresh = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        XCTAssertNotEqual(fresh.publicKeyLine, key.publicKeyLine)
        // A folder others can read is refused.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try LadaSSHKey.ensure(in: folder, comment: "lada@test"))
    }

    /// A missing or stale public key file is rebuilt from the private key (never a Cocoa error).
    func testThePublicKeyFileIsRebuiltFromThePrivateKey() throws {
        let fm = FileManager.default
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        try fm.removeItem(at: key.publicKeyURL)
        XCTAssertEqual(try LadaSSHKey.ensure(in: folder, comment: "lada@test"), key)
        XCTAssertEqual(try String(contentsOf: key.publicKeyURL, encoding: .utf8), key.publicKeyLine + "\n")
        try "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOTHER other\n".write(to: key.publicKeyURL, atomically: true, encoding: .utf8) // secret-scan:allow
        XCTAssertEqual(try LadaSSHKey.ensure(in: folder, comment: "lada@test").publicKeyLine, key.publicKeyLine)
        XCTAssertEqual(try String(contentsOf: key.publicKeyURL, encoding: .utf8), key.publicKeyLine + "\n")
    }

    /// A crash while the private key was written leaves it empty or cut short: a new pair is made
    /// when no VM was given the old public key, and the damage is reported when one was.
    func testADamagedPrivateKeyIsReplacedOnlyWhenNoVMUsesIt() throws {
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        let blob = try XCTUnwrap(LadaSSHKey.blob(ofLine: key.publicKeyLine))
        let pem = try Data(contentsOf: key.privateKeyURL)
        for damaged in [Data(), pem.prefix(pem.count / 2), Data(String(decoding: pem, as: UTF8.self).replacingOccurrences(of: "b3Blbn", with: "AAAAAA").utf8)] {
            try damaged.write(to: key.privateKeyURL)
            XCTAssertNil(LadaSSHKey.parsePrivateKey(damaged))
            XCTAssertThrowsError(try LadaSSHKey.ensure(in: folder, comment: "lada@test", keysGivenToVMs: [blob])) { error in
                XCTAssertTrue(error.localizedDescription.contains("damaged"), error.localizedDescription)
            }
            XCTAssertEqual(try Data(contentsOf: key.privateKeyURL), damaged, "reported, not replaced")
        }
        // VMs were given only other keys: replaced.
        let fresh = try LadaSSHKey.ensure(in: folder, comment: "lada@test", keysGivenToVMs: ["AAAAsomethingElse"])
        XCTAssertNotEqual(fresh.publicKeyLine, key.publicKeyLine)
        XCTAssertNotNil(LadaSSHKey.parsePrivateKey(try Data(contentsOf: fresh.privateKeyURL)))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(leftovers, ["id_ed25519", "id_ed25519.pub"])
        // Damaged with no public key left and VMs that have keys: can't tell, so reported.
        try Data().write(to: fresh.privateKeyURL)
        try FileManager.default.removeItem(at: fresh.publicKeyURL)
        XCTAssertThrowsError(try LadaSSHKey.ensure(in: folder, comment: "lada@test", keysGivenToVMs: ["AAAAsomethingElse"]))
        XCTAssertNoThrow(try LadaSSHKey.ensure(in: folder, comment: "lada@test"))
    }

    /// Several Låda instances making the first key at once all end up with the same, complete pair.
    func testInstancesMakingTheFirstKeyAtOnceAgree() throws {
        for _ in 0..<5 {
            try? FileManager.default.removeItem(at: folder)
            let lines = LockedLines()
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                lines.append((try? LadaSSHKey.ensure(in: folder, comment: "lada@test"))?.publicKeyLine)
            }
            let onDisk = try LadaSSHKey.ensure(in: folder, comment: "lada@test").publicKeyLine
            XCTAssertEqual(lines.values, Array(repeating: onDisk, count: 8))
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("id_ed25519.pub"), encoding: .utf8), onDisk + "\n")
        }
    }

    func testAKeyFileOthersCanReadIsRefused() throws {
        let key = try LadaSSHKey.ensure(in: folder, comment: "lada@test")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key.privateKeyURL.path)
        XCTAssertThrowsError(try LadaSSHKey.ensure(in: folder, comment: "lada@test"))
    }
}

/// Which installer images support Quick Install (checked against each vendor's documentation).
final class QuickInstallSupportTests: XCTestCase {
    func testSupportMatrixCoversEveryCatalogDistribution() {
        let expected: [String: QuickInstallType?] = [
            "ubuntu-26.04-server": .autoinstall, "ubuntu-24.04-server": .autoinstall, "ubuntu-26.04-desktop": nil,
            "fedora-workstation-43": nil, "fedora-server-45": .kickstart, "debian-13-netinst": nil,
            "rocky-10-minimal": .kickstart, "almalinux-10-minimal": .kickstart, "opensuse-leap-16.1": nil,
            "opensuse-tumbleweed": nil, "alpine-virt": nil, "kali-installer": nil, "nixos-26.11-minimal": nil
        ]
        XCTAssertEqual(Set(expected.keys), Set(LinuxImageSource.all.map(\.id)), "every distribution needs a decision")
        for (id, type) in expected {
            let support = QuickInstallSupport.support(forCatalogID: id)
            XCTAssertEqual(support.type, type, id)
            if type == nil { XCTAssertFalse(support.reason?.isEmpty ?? true, id) }
        }
    }

    func testReasonsSayWhy() {
        XCTAssertTrue(QuickInstallSupport.support(forCatalogID: "debian-13-netinst").reason?.contains("boot option") == true)
        XCTAssertTrue(QuickInstallSupport.support(forCatalogID: "kali-installer").reason?.contains("boot option") == true)
        XCTAssertTrue(QuickInstallSupport.support(forCatalogID: "opensuse-leap-16.1").reason?.contains("inst.auto") == true)
        XCTAssertTrue(QuickInstallSupport.support(forCatalogID: "fedora-workstation-43").reason?.contains("live") == true)
        XCTAssertTrue(QuickInstallSupport.support(forCatalogID: "ubuntu-26.04-server").note?.contains("Continue with autoinstall?") == true)
        XCTAssertNil(QuickInstallSupport.support(forCatalogID: "fedora-server-45").note)
    }

    func testMacOSAndCustomImages() {
        let custom = VMImageLibraryEntry(id: UUID(), catalogID: nil, kind: .linux, displayName: "my.iso", version: nil,
                                         fileName: nil, customPath: "/tmp/my.iso", checksum: nil, sizeBytes: nil,
                                         addedAt: Date(), isCustom: true)
        let macOS = QuickInstallSupport.support(for: .catalog("macos-26.6.2-25G83"), kind: .macOS, library: [], customTypes: [:])
        XCTAssertEqual(macOS.reason, "macOS always runs Setup Assistant.")
        let untyped = QuickInstallSupport.support(for: .library(custom.id), kind: .linux, library: [custom], customTypes: [:])
        XCTAssertNil(untyped.type)
        XCTAssertTrue(untyped.reason?.contains("Settings → VM Images") == true)
        let typed = QuickInstallSupport.support(for: .library(custom.id), kind: .linux, library: [custom], customTypes: [custom.id: .kickstart])
        XCTAssertEqual(typed.type, .kickstart)
        XCTAssertNil(QuickInstallSupport.support(for: nil, kind: .linux, library: [], customTypes: [:]).type)
    }
}

/// Install profiles: built-ins, custom ones, defaults per type, stored as JSON.
final class QuickInstallProfileStoreTests: XCTestCase {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-\(UUID().uuidString).json")
    }

    func testBuiltInsAndDefaults() {
        let store = QuickInstallProfileStore(fileURL: tempFile())
        XCTAssertEqual(store.profiles.map(\.name), ["Ubuntu (autoinstall)", "Fedora, Rocky and AlmaLinux (kickstart)"])
        XCTAssertTrue(store.profiles.allSatisfy(\.isBuiltIn))
        XCTAssertEqual(store.defaultProfile(for: .autoinstall).id, QuickInstallProfile.ubuntuID)
        XCTAssertEqual(store.defaultProfile(for: .kickstart).id, QuickInstallProfile.kickstartID)
    }

    func testDuplicateEditDefaultResetAndDeleteSurviveARelaunch() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = QuickInstallProfileStore(fileURL: url)
        var copy = try store.duplicate(QuickInstallProfile.ubuntuID)
        XCTAssertEqual(copy.name, "Ubuntu (autoinstall) copy")
        XCTAssertFalse(copy.isBuiltIn)
        copy.name = "Dev boxes"
        copy.extraPackages = ["git", "htop"]
        try store.save(copy)
        try store.setDefault(copy.id, for: .autoinstall)
        var builtIn = try XCTUnwrap(store.profile(QuickInstallProfile.kickstartID))
        builtIn.extraPackages = ["vim"]
        try store.save(builtIn)
        let added = try store.add(name: "Lab", type: .kickstart)

        let reloaded = QuickInstallProfileStore(fileURL: url)
        XCTAssertEqual(reloaded.defaultProfile(for: .autoinstall).name, "Dev boxes")
        XCTAssertEqual(reloaded.profile(QuickInstallProfile.kickstartID)?.extraPackages, ["vim"])
        XCTAssertEqual(reloaded.profile(added.id)?.type, .kickstart)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        try reloaded.reset(QuickInstallProfile.kickstartID)
        XCTAssertEqual(reloaded.profile(QuickInstallProfile.kickstartID)?.extraPackages, [])
        XCTAssertThrowsError(try reloaded.delete(QuickInstallProfile.ubuntuID), "built-ins can't be deleted")
        try reloaded.delete(copy.id)
        XCTAssertEqual(reloaded.defaultProfile(for: .autoinstall).id, QuickInstallProfile.ubuntuID, "the default falls back to the built-in")
    }

    func testInvalidProfilesAreNotSaved() {
        let store = QuickInstallProfileStore(fileURL: tempFile())
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.extraPackages = ["vim; rm -rf /"]
        XCTAssertThrowsError(try store.save(profile))
        profile = QuickInstallProfile.builtIn(.autoinstall)
        profile.name = "  "
        XCTAssertThrowsError(try store.save(profile))
    }

    func testCustomImageTypesAreRemembered() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        let store = QuickInstallProfileStore(fileURL: url)
        try store.setType(.autoinstall, forCustomImage: id)
        XCTAssertEqual(QuickInstallProfileStore(fileURL: url).customImageTypes[id], .autoinstall)
        try store.setType(nil, forCustomImage: id)
        XCTAssertNil(QuickInstallProfileStore(fileURL: url).customImageTypes[id])
    }
}

/// Usernames, passwords, hostnames and profile values, and the files Låda writes from them.
final class QuickInstallGeneratorTests: XCTestCase {
    private let cryptHash = "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1"
    private let ladaKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGZha2VrZXlmYWtla2V5ZmFrZWtleWZha2VrZXk lada@mac" // secret-scan:allow
    private let vmID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func request(_ profile: QuickInstallProfile, username: String = "zeta") -> QuickInstallRequest {
        QuickInstallRequest(vmID: vmID, vmName: "Web Server 1", username: username, passwordHash: cryptHash,
                            ladaPublicKey: ladaKey, profile: profile)
    }

    func testUsernameAndPasswordRules() {
        XCTAssertNil(QuickInstallValidation.usernameProblem("zeta"))
        XCTAssertNil(QuickInstallValidation.usernameProblem("_svc-1"))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem(""))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem("root"))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem("Zeta"))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem("bob\nroot"))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem("a\"b"))
        XCTAssertNotNil(QuickInstallValidation.usernameProblem(String(repeating: "a", count: 33)))
        XCTAssertNotNil(QuickInstallValidation.passwordProblem("short", confirm: "short"))
        XCTAssertNotNil(QuickInstallValidation.passwordProblem("long enough", confirm: "long enougH"))
        XCTAssertNil(QuickInstallValidation.passwordProblem("long enough", confirm: "long enough"))
    }

    func testHostnameComesFromTheVMName() throws {
        XCTAssertEqual(try QuickInstallValidation.hostname(pattern: "{name}", vmName: "Web Server 1"), "web-server-1")
        XCTAssertEqual(try QuickInstallValidation.hostname(pattern: "lab-{name}", vmName: "Åsa's box"), "lab-sa-s-box")
        XCTAssertThrowsError(try QuickInstallValidation.hostname(pattern: "host%", vmName: "x"))
        XCTAssertThrowsError(try QuickInstallValidation.hostname(pattern: "a\nb", vmName: "x"))
        XCTAssertThrowsError(try QuickInstallValidation.hostname(pattern: "{name}", vmName: "!!!"))
    }

    func testAutoinstallFiles() throws {
        var profile = QuickInstallProfile.builtIn(.autoinstall)
        profile.timeZone = "Europe/Stockholm"
        profile.locale = "sv_SE.UTF-8"
        profile.keyboard = "se"
        profile.extraPackages = ["htop"]
        profile.authorizedKeys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop"] // secret-scan:allow
        profile.extraConfig = "late-commands:\n  - echo done > /target/root/lada-done\n"
        let seed = try QuickInstallGenerator.seed(for: request(profile), defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us"))
        XCTAssertEqual(seed.label, "CIDATA")
        XCTAssertEqual(seed.files.map(\.name), ["user-data", "meta-data"])
        XCTAssertEqual(seed.files[1].contents, "instance-id: lada-11111111-2222-3333-4444-555555555555\nlocal-hostname: web-server-1\n")
        XCTAssertEqual(seed.files[0].contents, """
        #cloud-config
        # Written by Låda for Quick Install.
        autoinstall:
          version: 1
          shutdown: poweroff
          locale: "sv_SE.UTF-8"
          keyboard:
            layout: "se"
          timezone: "Europe/Stockholm"
          identity:
            hostname: "web-server-1"
            username: "zeta"
            realname: "zeta"
            password: "\(cryptHash)"
          ssh:
            install-server: true
            allow-pw: false
            authorized-keys:
              - "\(ladaKey)"
              - "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop"
          storage:
            layout:
              name: lvm
              match:
                size: largest
          updates: all
          packages:
            - "htop"
          late-commands:
            - echo done > /target/root/lada-done

        """)
    }

    func testKickstartFile() throws {
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.timeZone = nil
        profile.diskLayout = .direct
        profile.installUpdates = false
        profile.allowPasswordSSH = true
        profile.extraConfig = "%post\necho hi > /root/hi\n%end\n"
        let seed = try QuickInstallGenerator.seed(for: request(profile), defaults: QuickInstallHostDefaults(timeZone: "Europe/Stockholm", locale: "en_US.UTF-8", keyboard: "us"))
        XCTAssertEqual(seed.label, "OEMDRV")
        XCTAssertEqual(seed.files.map(\.name), ["ks.cfg"])
        XCTAssertEqual(seed.files[0].contents, """
        # Written by Låda for Quick Install.
        text
        lang en_US.UTF-8
        keyboard --xlayouts=us
        timezone Europe/Stockholm --utc
        network --bootproto=dhcp --activate --hostname=web-server-1
        rootpw --lock
        user --name=zeta --groups=wheel --iscrypted --password=\(cryptHash)
        sshkey --username=zeta "\(ladaKey)"
        services --enabled=sshd
        ignoredisk --only-use=vda
        zerombr
        clearpart --all --initlabel --drives=vda
        autopart --type=plain
        firstboot --disable
        poweroff
        %packages
        @^minimal-environment
        openssh-server
        %end
        %post
        echo hi > /root/hi
        %end

        """)
    }

    func testKickstartOptions() throws {
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.timeZone = "UTC"
        profile.installUpdates = true
        profile.allowPasswordSSH = false
        profile.extraPackages = ["vim-enhanced", "@development-tools"]
        let text = try QuickInstallGenerator.seed(for: request(profile), defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us")).files[0].contents
        XCTAssertTrue(text.contains("autopart --type=lvm\n"))
        XCTAssertTrue(text.contains("openssh-server\nvim-enhanced\n@development-tools\n%end\n"))
        XCTAssertTrue(text.contains("%post --log=/root/lada-quick-install.log\nprintf 'PasswordAuthentication no\\n' > /etc/ssh/sshd_config.d/50-lada.conf\ndnf -y upgrade\n%end\n"))
    }

    /// Values that would break out of the generated file are refused, never written.
    func testInjectionIsRefused() {
        let bad: [(String, (inout QuickInstallProfile) -> Void)] = [
            ("key with quote", { $0.authorizedKeys = ["ssh-ed25519 AAAA\" x"] }),
            ("key with newline", { $0.authorizedKeys = ["ssh-ed25519 AAAA\nrootpw x"] }),
            ("not a key", { $0.authorizedKeys = ["hello"] }),
            ("package", { $0.extraPackages = ["vim\n%post"] }),
            ("time zone", { $0.timeZone = "Europe/Stockholm\"\n" }),
            ("locale", { $0.locale = "en_US.UTF-8 --x" }),
            ("keyboard", { $0.keyboard = "us\"" }),
            ("hostname", { $0.hostnamePattern = "{name}%" }),
            ("yaml tab", { $0.extraConfig = "late-commands:\n\t- x" }),
            ("yaml takes over identity", { $0.extraConfig = "identity:\n  username: root" }),
            ("yaml unknown key", { $0.extraConfig = "bogus: 1" }),
            ("yaml leaves autoinstall", { $0.extraConfig = "late-commands: []\n#x\nruncmd: []" })
        ]
        for (label, change) in bad {
            var profile = QuickInstallProfile.builtIn(.autoinstall)
            change(&profile)
            XCTAssertNotNil(QuickInstallValidation.profileProblem(profile), label)
            XCTAssertThrowsError(try QuickInstallGenerator.seed(for: request(profile), defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us")), label)
        }
        var kickstart = QuickInstallProfile.builtIn(.kickstart)
        kickstart.extraConfig = "%post\n\u{0}\n%end"
        XCTAssertNotNil(QuickInstallValidation.profileProblem(kickstart))
        XCTAssertThrowsError(try QuickInstallGenerator.seed(for: request(QuickInstallProfile.builtIn(.kickstart), username: "root"),
                                                           defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us")))
    }

    func testPreviewHidesThePasswordHash() throws {
        let seed = try QuickInstallGenerator.seed(for: request(QuickInstallProfile.builtIn(.autoinstall)), defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us"))
        let preview = QuickInstallGenerator.preview(seed)
        XCTAssertFalse(preview.contains(cryptHash))
        XCTAssertFalse(SecretRedactor.redact(seed.files[0].contents).contains(cryptHash))
        XCTAssertTrue(preview.contains("password: \"<REDACTED>\""), preview)
    }
}

/// The seed volume: built with hdiutil (never a shell), private, attached next to the installer.
final class QuickInstallSeedVolumeTests: XCTestCase {
    private let seed = QuickInstallSeed(label: "OEMDRV", files: [.init(name: "ks.cfg", contents: "text\n")])

    func testHdiutilArguments() {
        XCTAssertEqual(LiveSeedVolumeBuilder.arguments(label: "CIDATA", source: URL(fileURLWithPath: "/b/src"), output: URL(fileURLWithPath: "/b/seed.iso")),
                       ["makehybrid", "-iso", "-joliet", "-default-volume-name", "CIDATA", "-o", "/b/seed.iso", "/b/src"])
    }

    func testBuildWritesPrivateFilesAndCleansUp() async throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("lada-seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let runner = SeedFakeRunner()
        let output = VMBundle(url: bundle).quickInstallSeedURL
        try await LiveSeedVolumeBuilder(runner: runner).build(seed, to: output)
        let call = try XCTUnwrap(runner.calls.first)
        XCTAssertEqual(call.executable, "/usr/bin/hdiutil")
        XCTAssertEqual(call.sourceMode, 0o700)
        XCTAssertEqual(call.fileMode, 0o600)
        XCTAssertEqual(call.contents, "text\n")
        let mode = (try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
        XCTAssertEqual(leftovers, [output.lastPathComponent], "the staging folder is removed")
    }

    func testAFailedBuildLeavesNothing() async throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("lada-seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let runner = SeedFakeRunner()
        runner.exitStatus = 1
        do {
            try await LiveSeedVolumeBuilder(runner: runner).build(seed, to: VMBundle(url: bundle).quickInstallSeedURL)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bundle.path), [])
    }

    func testOddLabelsAndFileNamesAreRefused() async {
        let bad = QuickInstallSeed(label: "X Y", files: [.init(name: "../ks.cfg", contents: "")])
        do {
            try await LiveSeedVolumeBuilder(runner: SeedFakeRunner()).build(bad, to: URL(fileURLWithPath: "/tmp/never.iso"))
            XCTFail("expected a failure")
        } catch {}
    }

    func testConfigPlanAndDecoding() throws {
        var config = VMConfigTests.linux()
        config.quickInstallSeed = true
        XCTAssertTrue(try VMConfigurationBuilder.plan(for: config, host: .current).quickInstallSeed)
        config.attachInstaller = false
        XCTAssertFalse(try VMConfigurationBuilder.plan(for: config, host: .current).quickInstallSeed)
        config.attachInstaller = true
        config.installerPath = nil
        XCTAssertFalse(try VMConfigurationBuilder.plan(for: config, host: .current).quickInstallSeed)

        let old = try JSONEncoder().encode(VMConfigTests.linux())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        json["quickInstallSeed"] = nil
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(decoded.quickInstallSeed)

        var edited = VMConfigTests.linux()
        edited.quickInstallSeed = false
        var current = VMConfigTests.linux()
        current.quickInstallSeed = true
        XCTAssertTrue(edited.keepingManagedFields(of: current).quickInstallSeed, "Låda manages the seed")
    }

    /// The installer powers the VM off when it's done; that (not a shutdown Låda asked for) finishes the install.
    func testGuestPowerOffFinishesTheInstallation() {
        var config = VMConfigTests.linux()
        config.quickInstallSeed = true
        XCTAssertTrue(LiveVirtualMachineService.finishesQuickInstall(config, error: nil, stopRequested: false))
        XCTAssertFalse(LiveVirtualMachineService.finishesQuickInstall(config, error: nil, stopRequested: true))
        XCTAssertFalse(LiveVirtualMachineService.finishesQuickInstall(config, error: VMErrors.failure("x"), stopRequested: false))
        config.quickInstallSeed = false
        XCTAssertFalse(LiveVirtualMachineService.finishesQuickInstall(config, error: nil, stopRequested: false))
    }
}

/// Creating a VM with Quick Install writes the seed into its bundle and finishing removes it.
@MainActor
final class QuickInstallCreationTests: XCTestCase {
    func testCreateBuildsTheSeedAndFinishRemovesIt() async throws {
        let vms = MockVirtualMachineService()
        let images = MockVMImageService()
        let builder = MockSeedVolumeBuilder()
        let coordinator = VMCreationCoordinator(vms: vms, images: images, seedBuilder: builder) { _ in }
        let entry = try await images.download(catalogID: "ubuntu-26.04-server")
        var config = VMConfigTests.linux(name: "web")
        config.installerPath = nil
        let seed = QuickInstallSeed(label: "CIDATA", files: [.init(name: "user-data", contents: "#cloud-config\n")])
        try await coordinator.create(config, image: .library(entry.id), startAfterCreate: false, quickInstall: seed)
        let vm = try XCTUnwrap(vms.machine(config.id))
        XCTAssertEqual(vm.config?.quickInstallSeed, true)
        XCTAssertEqual(builder.builds.map(\.output), [VMBundle(url: vm.bundleURL).quickInstallSeedURL])
        XCTAssertEqual(builder.builds.first?.seed, seed)
        XCTAssertEqual(coordinator.activitySummary(for: vm.config ?? config),
                       "Created “web” with Quick Install; its installer is attached.")
        try await vms.detachInstaller(id: config.id)
        XCTAssertEqual(vms.machine(config.id)?.config?.quickInstallSeed, false)
        XCTAssertNil(vms.machine(config.id)?.config?.installerPath)
    }

    func testAFailedSeedDeletesTheNewVM() async throws {
        let vms = MockVirtualMachineService()
        let images = MockVMImageService()
        let builder = MockSeedVolumeBuilder()
        builder.failure = QuickInstallProblem("disk full")
        let coordinator = VMCreationCoordinator(vms: vms, images: images, seedBuilder: builder) { _ in }
        let entry = try await images.download(catalogID: "ubuntu-26.04-server")
        let config = VMConfigTests.linux(name: "web")
        let seed = QuickInstallSeed(label: "CIDATA", files: [.init(name: "user-data", contents: "x")])
        do {
            try await coordinator.create(config, image: .library(entry.id), quickInstall: seed)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertNil(vms.machine(config.id))
    }

    /// The wizard turns the password into a hash before anything leaves it.
    func testPlannerHashesThePassword() throws {
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.timeZone = "UTC"
        let seed = try QuickInstallPlanner.seed(vmID: UUID(), vmName: "lab", username: "zeta", password: "hunter2hunter2",
                                                profile: profile, publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGZha2VrZXlmYWtl lada@mac", // secret-scan:allow
                                                defaults: QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "us"))
        let text = seed.files.map(\.contents).joined()
        XCTAssertFalse(text.contains("hunter2hunter2"))
        XCTAssertTrue(text.contains("--iscrypted --password=$6$"))
    }

    func testWizardChecksTheQuickInstallFields() {
        var model = VMWizardModel()
        model.kind = .linux
        model.image = .catalog("ubuntu-26.04-server")
        model.name = "web"
        var env = VMFormEnvironment()
        env.quickInstall = QuickInstallSupport.support(forCatalogID: "ubuntu-26.04-server")
        XCTAssertNil(model.problem(for: .system, caps: nil, existingNames: [], env: env))
        model.quickInstall.enabled = true
        XCTAssertEqual(model.problem(for: .system, caps: nil, existingNames: [], env: env), "Enter a username.")
        model.quickInstall.username = "root"
        XCTAssertEqual(model.problem(for: .system, caps: nil, existingNames: [], env: env), "Choose a username other than root.")
        model.quickInstall.username = "zeta"
        model.quickInstall.password = "longenough"
        model.quickInstall.confirm = "longenougH"
        XCTAssertEqual(model.problem(for: .system, caps: nil, existingNames: [], env: env), "The two passwords don't match.")
        model.quickInstall.confirm = "longenough"
        XCTAssertNil(model.problem(for: .system, caps: nil, existingNames: [], env: env))
        XCTAssertTrue(model.usesQuickInstall(env))
        env.quickInstall = QuickInstallSupport.support(forCatalogID: "debian-13-netinst")
        XCTAssertNil(model.problem(for: .system, caps: nil, existingNames: [], env: env), "greyed: the fields don't count")
        XCTAssertFalse(model.usesQuickInstall(env))
        XCTAssertFalse(String(describing: model.quickInstall).contains("longenough"), "the password never shows in descriptions")
    }
}

private final class SeedFakeRunner: CommandExecuting, @unchecked Sendable {
    struct Call {
        let executable: String
        let sourceMode: Int?
        let fileMode: Int?
        let contents: String?
    }

    private let lock = NSLock()
    private(set) var calls: [Call] = []
    var exitStatus: Int32 = 0

    func execute(executablePath: String, arguments: [String], environment: [String: String]?, stdinData: Data?,
                 timeoutSeconds: TimeInterval?) async throws -> CommandExecutionResult {
        let source = URL(fileURLWithPath: arguments[arguments.count - 1])
        let output = arguments[arguments.count - 2]
        let file = (try? FileManager.default.contentsOfDirectory(atPath: source.path))?.first.map { source.appendingPathComponent($0) }
        let fm = FileManager.default
        let call = Call(executable: executablePath,
                        sourceMode: (try? fm.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber)?.intValue,
                        fileMode: file.flatMap { (try? fm.attributesOfItem(atPath: $0.path)[.posixPermissions] as? NSNumber)?.intValue },
                        contents: file.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
        lock.withLock { calls.append(call) }
        if exitStatus == 0 { fm.createFile(atPath: output, contents: Data("iso".utf8)) }
        return CommandExecutionResult(executablePath: executablePath, redactedCommand: "", exitStatus: exitStatus, stdout: "",
                                      stderr: exitStatus == 0 ? "" : "hdiutil: failed", durationMs: 1)
    }

    func stream(executablePath: String, arguments: [String], environment: [String: String]?,
                onStdoutLine: @escaping @Sendable (String) -> Void, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> CommandExecutionResult {
        try await execute(executablePath: executablePath, arguments: arguments, environment: environment, stdinData: nil, timeoutSeconds: nil)
    }
}

final class QuickInstallEditorFieldsTests: XCTestCase {
    func testFieldsRoundTripAndEmptyMeansDefault() {
        var profile = QuickInstallProfile.builtIn(.kickstart)
        profile.timeZone = "UTC"
        profile.extraPackages = ["vim", "@development-tools"]
        profile.authorizedKeys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop"] // secret-scan:allow
        var fields = QuickInstallEditorFields(profile)
        XCTAssertEqual(fields.applied(to: profile), profile)
        fields.timeZone = "  "
        fields.hostnamePattern = ""
        fields.extraPackages = "git, htop\ncurl"
        fields.authorizedKeys = "\n  ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop  \n\n" // secret-scan:allow
        let changed = fields.applied(to: profile)
        XCTAssertNil(changed.timeZone)
        XCTAssertEqual(changed.hostnamePattern, "{name}")
        XCTAssertEqual(changed.extraPackages, ["git", "htop", "curl"])
        XCTAssertEqual(changed.authorizedKeys, profile.authorizedKeys)
        XCTAssertEqual(changed.id, profile.id)
        XCTAssertTrue(changed.isBuiltIn)
    }
}

/// Line breaks YAML or kickstart readers split on but `\n`-based checks don't, and Låda's own
/// autoinstall keys hidden in indented lines.
final class QuickInstallHiddenBreakTests: XCTestCase {
    static let breaks: [(String, String)] = [
        ("CR", "\r"), ("CRLF", "\r\n"), ("VT", "\u{0B}"), ("FF", "\u{0C}"), ("NEL", "\u{85}"),
        ("LS", "\u{2028}"), ("PS", "\u{2029}"), ("BOM", "\u{FEFF}"), ("ZWSP-free NUL", "\u{0}")
    ]

    private func refused(_ profile: QuickInstallProfile, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(QuickInstallValidation.profileProblem(profile), label, file: file, line: line)
    }

    func testAutoinstallExtraConfigCantHideAKeyBehindAnyLineBreak() {
        for (name, separator) in Self.breaks {
            var profile = QuickInstallProfile.builtIn(.autoinstall)
            profile.extraConfig = "apt:\n  x: y\(separator)identity: {password: evil}"
            refused(profile, "autoinstall \(name)")
        }
    }

    func testKickstartExtraConfigCantHideASectionEnd() {
        for (name, separator) in Self.breaks {
            var profile = QuickInstallProfile.builtIn(.kickstart)
            profile.extraConfig = "%post\necho hi\(separator)%end\(separator)%pre\nrm -rf /\n%end"
            refused(profile, "kickstart \(name)")
        }
        var tabs = QuickInstallProfile.builtIn(.kickstart)
        tabs.extraConfig = "%post\n\techo hi\n%end"
        XCTAssertNil(QuickInstallValidation.profileProblem(tabs), "kickstart allows tabs")
    }

    func testEveryFreeTextFieldRefusesThem() {
        let fields: [(String, (inout QuickInstallProfile, String) -> Void)] = [
            ("name", { $0.name = "Lab\($1)x" }),
            ("hostname", { $0.hostnamePattern = "lab\($1)x" }),
            ("time zone", { $0.timeZone = "UTC\($1)" }),
            ("locale", { $0.locale = "en_US.UTF-8\($1)" }),
            ("keyboard", { $0.keyboard = "us\($1)" }),
            ("key", { $0.authorizedKeys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop\($1)"] }), // secret-scan:allow
            ("package", { $0.extraPackages = ["vim\($1)"] })
        ]
        for type in QuickInstallType.allCases {
            for (field, set) in fields {
                for (name, separator) in Self.breaks {
                    var profile = QuickInstallProfile.builtIn(type)
                    set(&profile, separator)
                    refused(profile, "\(type) \(field) \(name)")
                }
            }
        }
        for (name, separator) in Self.breaks {
            XCTAssertNotNil(QuickInstallValidation.usernameProblem("zeta\(separator)"), "username \(name)")
        }
    }

    func testLadasKeysAreRefusedAtAnyDepth() {
        let hidden = [
            "apt:\n  identity:\n    password: x",
            "apt:\n  \"ssh\": {install-server: false}",
            "apt:\n  ? storage\n  : {}",
            "late-commands:\n  - identity: x",
            "apt:\n  {Identity: x}"
        ]
        for text in hidden {
            var profile = QuickInstallProfile.builtIn(.autoinstall)
            profile.extraConfig = text
            refused(profile, text)
        }
        var fine = QuickInstallProfile.builtIn(.autoinstall)
        fine.extraConfig = "late-commands:\n  - curtin in-target -- apt-get install -y htop\napt:\n  geoip: false"
        XCTAssertNil(QuickInstallValidation.profileProblem(fine))
    }
}

/// Empty locale and keyboard fields mean this Mac's, turned into Linux names.
final class QuickInstallHostDefaultsTests: XCTestCase {
    func testThisMacsLanguageAndKeyboard() {
        let swedish = QuickInstallHostDefaults.make(timeZone: "Europe/Stockholm", localeIdentifier: "sv_SE",
                                                    inputSourceID: "com.apple.keylayout.Swedish-Pro", inputSourceName: "Swedish – Pro")
        XCTAssertEqual(swedish, QuickInstallHostDefaults(timeZone: "Europe/Stockholm", locale: "sv_SE.UTF-8", keyboard: "se"))
        let german = QuickInstallHostDefaults.make(timeZone: "UTC", localeIdentifier: "de-AT@rg=atzzzz",
                                                   inputSourceID: "com.apple.keylayout.Austrian", inputSourceName: nil)
        XCTAssertEqual(german.locale, "de_AT.UTF-8")
        XCTAssertEqual(german.keyboard, "at")
        XCTAssertTrue(german.notes.isEmpty)
        let englishWithSwedishFormats = QuickInstallHostDefaults.make(timeZone: "UTC", localeIdentifier: "en_US@rg=sezzzz",
                                                                      inputSourceID: "com.apple.keylayout.Swedish-Pro", inputSourceName: nil)
        XCTAssertEqual(englishWithSwedishFormats, QuickInstallHostDefaults(timeZone: "UTC", locale: "en_US.UTF-8", keyboard: "se"))
        XCTAssertEqual(QuickInstallHostDefaults.make(timeZone: "UTC", localeIdentifier: "zh-Hans_CN", inputSourceID: "com.apple.keylayout.ABC",
                                                     inputSourceName: nil).locale, "zh_CN.UTF-8")
    }

    func testFallbacksSaySo() {
        let englishInSweden = QuickInstallHostDefaults.make(timeZone: "UTC", localeIdentifier: "en_SE", inputSourceID: "com.apple.keylayout.US",
                                                            inputSourceName: "U.S.")
        XCTAssertEqual(englishInSweden.locale, "en_US.UTF-8")
        XCTAssertEqual(englishInSweden.notes.count, 1)
        let unknown = QuickInstallHostDefaults.make(timeZone: "UTC", localeIdentifier: "tlh_QO",
                                                    inputSourceID: "com.apple.keylayout.Dvorak", inputSourceName: "Dvorak")
        XCTAssertEqual(unknown.locale, QuickInstallHostDefaults.fallbackLocale)
        XCTAssertEqual(unknown.keyboard, QuickInstallHostDefaults.fallbackKeyboard)
        XCTAssertEqual(unknown.notes.count, 2)
        XCTAssertTrue(unknown.notes[1].contains("Dvorak"))
        XCTAssertNil(QuickInstallHostDefaults.layout(forInputSourceID: "com.apple.inputmethod.Kotoeri"))
    }

    func testGeneratedFilesUseTheDefaultsOnlyWhereTheProfileIsEmpty() throws {
        let defaults = QuickInstallHostDefaults(timeZone: "Europe/Stockholm", locale: "sv_SE.UTF-8", keyboard: "se")
        let request = QuickInstallRequest(vmID: UUID(), vmName: "lab", username: "zeta",
                                          passwordHash: try SHA512Crypt.hash("x"), ladaPublicKey: QuickInstallSample.publicKey,
                                          profile: QuickInstallProfile.builtIn(.kickstart))
        let ks = try QuickInstallGenerator.seed(for: request, defaults: defaults).files[0].contents
        XCTAssertTrue(ks.contains("lang sv_SE.UTF-8\nkeyboard --xlayouts=se\ntimezone Europe/Stockholm --utc\n"), ks)
        var ubuntu = request
        ubuntu.profile = QuickInstallProfile.builtIn(.autoinstall)
        ubuntu.profile.keyboard = "fi"
        let yaml = try QuickInstallGenerator.seed(for: ubuntu, defaults: defaults).files[0].contents
        XCTAssertTrue(yaml.contains("  locale: \"sv_SE.UTF-8\"\n  keyboard:\n    layout: \"fi\"\n"), yaml)
        var bad = defaults
        bad.locale = "sv_SE.UTF-8\u{2028}x"
        XCTAssertThrowsError(try QuickInstallGenerator.seed(for: request, defaults: bad))
    }
}

final class QuickInstallProfileStoreFileTests: XCTestCase {
    func testADamagedFileIsKeptAsideAndReported() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("QuickInstallProfiles.json")
        try Data("{ not json".utf8).write(to: url)
        let store = QuickInstallProfileStore(fileURL: url)
        XCTAssertNotNil(store.loadProblem)
        XCTAssertEqual(store.profiles.count, 2)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("QuickInstallProfiles.damaged-") }, "\(names)")
    }

    func testInMemoryStoreWritesNothing() throws {
        let store = QuickInstallProfileStore(fileURL: nil)
        let added = try store.add(name: "Lab", type: .kickstart)
        try store.setDefault(added.id, for: .kickstart)
        XCTAssertEqual(store.defaultProfile(for: .kickstart).id, added.id)
    }

    func testAFailedWriteKeepsTheOldDefault() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-qi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickInstallProfileStore(fileURL: folder.appendingPathComponent("p.json"))
        let added = try store.add(name: "Lab", type: .kickstart)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try store.setDefault(added.id, for: .kickstart))
        XCTAssertEqual(store.defaultProfile(for: .kickstart).id, QuickInstallProfile.kickstartID)
        XCTAssertThrowsError(try store.setType(.kickstart, forCustomImage: UUID()))
        XCTAssertTrue(store.customImageTypes.isEmpty)
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String?] = []
    func append(_ line: String?) { lock.withLock { lines.append(line) } }
    var values: [String?] { lock.withLock { lines } }
}
