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
        store.setDefault(copy.id, for: .autoinstall)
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
        store.setType(.autoinstall, forCustomImage: id)
        XCTAssertEqual(QuickInstallProfileStore(fileURL: url).customImageTypes[id], .autoinstall)
        store.setType(nil, forCustomImage: id)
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
        let seed = try QuickInstallGenerator.seed(for: request(profile), defaultTimeZone: "UTC")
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
        let seed = try QuickInstallGenerator.seed(for: request(profile), defaultTimeZone: "Europe/Stockholm")
        XCTAssertEqual(seed.label, "OEMDRV")
        XCTAssertEqual(seed.files.map(\.name), ["ks.cfg"])
        XCTAssertEqual(seed.files[0].contents, """
        # Written by Låda for Quick Install.
        text
        lang en_US.UTF-8
        keyboard --vckeymap=us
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
        let text = try QuickInstallGenerator.seed(for: request(profile), defaultTimeZone: "UTC").files[0].contents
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
            XCTAssertThrowsError(try QuickInstallGenerator.seed(for: request(profile), defaultTimeZone: "UTC"), label)
        }
        var kickstart = QuickInstallProfile.builtIn(.kickstart)
        kickstart.extraConfig = "%post\n\u{0}\n%end"
        XCTAssertNotNil(QuickInstallValidation.profileProblem(kickstart))
        XCTAssertThrowsError(try QuickInstallGenerator.seed(for: request(QuickInstallProfile.builtIn(.kickstart), username: "root"),
                                                           defaultTimeZone: "UTC"))
    }

    func testPreviewHidesThePasswordHash() throws {
        let seed = try QuickInstallGenerator.seed(for: request(QuickInstallProfile.builtIn(.autoinstall)), defaultTimeZone: "UTC")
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
                                                timeZone: "UTC")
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
