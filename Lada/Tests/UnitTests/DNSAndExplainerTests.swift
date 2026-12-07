import XCTest
@testable import Lada

/// Local DNS domains (`container system dns`), the default domain in `config.toml` and the
/// failure explainer's rule table.
@MainActor
final class DNSAndExplainerTests: XCTestCase {
    // MARK: DNS domain names

    func testDNSDomainNameValidation() {
        for ok in ["test", "lada.local", "dev-1", "a.b.c"] {
            XCTAssertTrue(ValidationUtils.isValidDNSDomainName(ok), ok)
        }
        for bad in ["Test", "a b", ".x", "x;rm", "", "x.", "-x", "x-", "a..b", "x'y", "$(id)", String(repeating: "a", count: 64)] {
            XCTAssertFalse(ValidationUtils.isValidDNSDomainName(bad), bad)
        }
    }

    func testDNSDomainArgumentsRejectInvalidNames() {
        XCTAssertEqual(DNSDomainCommand.createArguments("test"), ["system", "dns", "create", "test"])
        XCTAssertEqual(DNSDomainCommand.deleteArguments("lada.local"), ["system", "dns", "delete", "lada.local"])
        for bad in ["Test", "a b", ".x", "x;rm"] {
            XCTAssertNil(DNSDomainCommand.createArguments(bad), bad)
            XCTAssertNil(DNSDomainCommand.deleteArguments(bad), bad)
        }
    }

    // MARK: Privileged script

    func testShellWordsJoinQuotesEverySpecialWord() {
        XCTAssertEqual(ShellWords.join(["a", "b c", "it's", "~", "$x"]), #"a 'b c' 'it'\''s' '~' '$x'"#)
        XCTAssertEqual(ShellWords.split(ShellWords.join(["x;rm -rf ~", "$(id)", "a'b"])), ["x;rm -rf ~", "$(id)", "a'b"])
    }

    func testPrivilegedScriptQuotesArguments() {
        let script = PrivilegedCommandScript.content(executable: "/usr/local/bin/container", arguments: ["system", "dns", "create", "test"])
        XCTAssertTrue(script.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(script.contains("sudo /usr/local/bin/container system dns create test\n"), script)

        let hostile = PrivilegedCommandScript.content(executable: "/opt/x y/container", arguments: ["system", "dns", "create", "x'; rm -rf ~; '"])
        XCTAssertTrue(hostile.contains(#"sudo '/opt/x y/container' system dns create 'x'\''; rm -rf ~; '\'''"#), hostile)
        // The only line that runs sudo is the quoted command itself.
        let sudoLines = hostile.components(separatedBy: "\n").filter { $0.contains("sudo ") }
        XCTAssertEqual(sudoLines.count, 1)
        XCTAssertEqual(ShellWords.split(String(sudoLines[0].dropFirst("sudo ".count))), ["/opt/x y/container", "system", "dns", "create", "x'; rm -rf ~; '"])
    }

    func testPrivilegedScriptFileIsPrivate() throws {
        let url = try PrivilegedCommandScript.make(executable: URL(fileURLWithPath: "/usr/local/bin/container"), arguments: ["system", "dns", "create", "test"])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "command")
        let fileMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        XCTAssertEqual(fileMode & 0o777, 0o700)
        let dirMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int)
        XCTAssertEqual(dirMode & 0o777, 0o700)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("sudo /usr/local/bin/container system dns create test\n"))
    }

    // MARK: config.toml

    func testConfigPathFollowsUpstream() {
        XCTAssertEqual(ContainerConfigFile.userConfigURL(environment: [:], homeDirectory: "/Users/x").path, "/Users/x/.config/container/config.toml")
        XCTAssertEqual(ContainerConfigFile.userConfigURL(environment: ["XDG_CONFIG_HOME": "/tmp/cfg"], homeDirectory: "/Users/x").path, "/tmp/cfg/container/config.toml")
        XCTAssertEqual(ContainerConfigFile.userConfigURL(environment: ["XDG_CONFIG_HOME": ""], homeDirectory: "/Users/x").path, "/Users/x/.config/container/config.toml")
    }

    func testSetDNSDomainAddsToEmptyFile() {
        XCTAssertEqual(ContainerConfigFile.setDNSDomain("test", in: ""), "[dns]\ndomain = \"test\"\n")
        XCTAssertEqual(ContainerConfigFile.setDNSDomain(nil, in: ""), "")
    }

    private let sample = """
    # my settings
    [container]
    cpus = 4

    [kernel]
    binaryPath = "opt/kata/vmlinux"   # pinned
    url = "https://example.invalid/k.tar.zst"

    """

    func testSetDNSDomainAppendsSectionAndKeepsOtherLines() {
        let out = ContainerConfigFile.setDNSDomain("test", in: sample)
        XCTAssertTrue(out.hasPrefix(sample), "every existing line stays byte-identical")
        XCTAssertTrue(out.hasSuffix("[dns]\ndomain = \"test\"\n"))
        // No trailing newline in the original: the new section still starts on its own line.
        XCTAssertEqual(ContainerConfigFile.setDNSDomain("test", in: "[container]\ncpus = 4"), "[container]\ncpus = 4\n\n[dns]\ndomain = \"test\"\n")
    }

    func testSetDNSDomainReplacesAndRemovesTheKeyOnly() {
        let withDNS = """
        [dns]
        # local names
        domain = "old"   # comment
        [container.dns]
        domain = "inner"
        [kernel]
        binaryPath = "k"

        """
        let replaced = ContainerConfigFile.setDNSDomain("lada.local", in: withDNS)
        XCTAssertEqual(replaced, """
        [dns]
        # local names
        domain = "lada.local"
        [container.dns]
        domain = "inner"
        [kernel]
        binaryPath = "k"

        """)
        let removed = ContainerConfigFile.setDNSDomain(nil, in: withDNS)
        XCTAssertEqual(removed, """
        [dns]
        # local names
        [container.dns]
        domain = "inner"
        [kernel]
        binaryPath = "k"

        """)
    }

    func testSetDNSDomainInsertsIntoExistingSectionWithoutKey() {
        let input = "[dns]\n\n[kernel]\nbinaryPath = \"k\"\n"
        XCTAssertEqual(ContainerConfigFile.setDNSDomain("test", in: input), "[dns]\ndomain = \"test\"\n\n[kernel]\nbinaryPath = \"k\"\n")
    }

    // Review fix: layouts Låda doesn't edit safely are refused, never given a second [dns] table.

    func testUnsafeDNSLayoutsAreRefused() {
        let unsafe = [
            "dns.domain = \"old\"\n[kernel]\nbinaryPath = \"k\"\n",
            "dns = { domain = \"old\" }\n",
            "  dns  =  { }\n",
            "\"dns\".domain = \"old\"\n",
            "[\"dns\"]\ndomain = \"old\"\n",
            "['dns']\ndomain = \"old\"\n",
            "[ dns ]\ndomain = \"a\"\n[dns]\ndomain = \"b\"\n",
            "[kernel]\nnote = \"\"\"\n[dns]\n\"\"\"\n",
            "[dns]\rdomain = \"x\"\r",
        ]
        for toml in unsafe {
            XCTAssertNotNil(ContainerConfigFile.unsupportedDNSLayout(in: toml), toml.debugDescription)
            XCTAssertNil(ContainerConfigFile.editingDNSDomain("test", in: toml), toml.debugDescription)
        }
        for safe in ["", "[dns]\ndomain = \"x\"\n", "[container]\ncpus = 4\n", "[container.dns]\ndomain = \"inner\"\n", "[kernel]\ndns.x = 1\n", "[ dns ]  # local\n"] {
            XCTAssertNil(ContainerConfigFile.unsupportedDNSLayout(in: safe), safe.debugDescription)
        }
    }

    func testCRLFFilesKeepTheirLineEndings() throws {
        let crlf = "[kernel]\r\nbinaryPath = \"k\"\r\n"
        XCTAssertEqual(ContainerConfigFile.editingDNSDomain("test", in: crlf), "[kernel]\r\nbinaryPath = \"k\"\r\n\r\n[dns]\r\ndomain = \"test\"\r\n")
        let withDNS = "[dns]\r\ndomain = \"old\"\r\n[kernel]\r\nbinaryPath = \"k\"\r\n"
        XCTAssertEqual(ContainerConfigFile.editingDNSDomain("new", in: withDNS), "[dns]\r\ndomain = \"new\"\r\n[kernel]\r\nbinaryPath = \"k\"\r\n")
        XCTAssertEqual(ContainerConfigFile.editingDNSDomain(nil, in: withDNS), "[dns]\r\n[kernel]\r\nbinaryPath = \"k\"\r\n")
        XCTAssertEqual(ContainerConfigFile.setDNSDomain("test", in: "[dns]\r\n"), "[dns]\r\ndomain = \"test\"\r\n")
    }

    func testRefusedLayoutIsNotWrittenAndShowsTheSnippet() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.toml")
        let original = "dns.domain = \"old\"\n"
        try original.write(to: url, atomically: true, encoding: .utf8)
        let state = makeState(MockContainerRuntimeService())
        state.containerConfigURL = url
        XCTAssertFalse(state.setDefaultDNSDomain("test"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
        XCTAssertTrue(state.activeError?.suggestedRemediation.contains("[dns]\ndomain = \"test\"") ?? false)
        XCTAssertFalse(state.dnsDefaultNeedsRestart)
    }

    func testWriteFollowsSymlinkAndKeepsPermissions() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("lada-cfg-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("dotfiles"), withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("dotfiles/config.toml")
        try "[kernel]\nbinaryPath = \"k\"\n".write(to: target, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let link = dir.appendingPathComponent("config.toml")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let state = makeState(MockContainerRuntimeService())
        state.containerConfigURL = link
        XCTAssertTrue(state.setDefaultDNSDomain("test"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path, "the link stays a link")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "[kernel]\nbinaryPath = \"k\"\n\n[dns]\ndomain = \"test\"\n")
        let mode = try XCTUnwrap(fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o777, 0o600)
    }

    func testClearDefaultRemediationSaysRemoveTheKey() {
        XCTAssertEqual(ContainerConfigFile.manualInstruction(domain: nil), "Remove the line domain = \"…\" from the [dns] table.")
        XCTAssertEqual(ContainerConfigFile.manualInstruction(domain: "test"), "Add this to the file:\n[dns]\ndomain = \"test\"")
    }

    func testSnippetShowsTheKey() {
        XCTAssertEqual(ContainerConfigFile.snippet(domain: "test"), "[dns]\ndomain = \"test\"")
    }

    // MARK: Failure explainer

    private func cliError(_ stderr: String, command: [String] = ["run"]) -> LadaError {
        LadaError.classifyCLIError(command: command, exitStatus: 1, stderr: stderr, stdout: "")
    }

    func testExplainsMissingDefaultDNSDomain() throws {
        let err = cliError(#"Error: invalidArgument: "alias \"db\" must be a fully qualified name with at least 2 labels, such as \"api.example.test\". Configure a default DNS domain to have the domain added to a name that has none""#)
        let explanation = try XCTUnwrap(FailureExplainer.explain(err))
        XCTAssertTrue(explanation.fixes.contains(.createDNSDomain("test")))
        XCTAssertTrue(explanation.cause.lowercased().contains("dns domain"))

        let plain = try XCTUnwrap(FailureExplainer.explain(cliError("Error: no default DNS domain is configured")))
        XCTAssertTrue(plain.fixes.contains(.createDNSDomain("test")))
    }

    func testExplainsDomainNotFound() throws {
        let explanation = try XCTUnwrap(FailureExplainer.explain(cliError(#"Error: notFound: "domain lada.local not found""#, command: ["system", "dns", "delete", "lada.local"])))
        XCTAssertEqual(explanation.fixes.first, .createDNSDomain("lada.local"))
    }

    func testExplainsAPIServerDown() throws {
        for message in ["Error: XPC connection error: Connection invalid", "Error: container-apiserver is not running"] {
            let explanation = try XCTUnwrap(FailureExplainer.explain(cliError(message, command: ["list"])), message)
            XCTAssertEqual(explanation.fixes, [.startRuntime], message)
        }
    }

    func testExplainsBuilderNotRunning() throws {
        let explanation = try XCTUnwrap(FailureExplainer.explain(cliError("Error: builder is not running", command: ["build", "."])))
        XCTAssertEqual(explanation.fixes, [.startBuilder])
    }

    func testExplainsMissingImage() throws {
        let explanation = try XCTUnwrap(FailureExplainer.explain(cliError("Error: image not found: lada-nonexistent-xyz:latest", command: ["image", "inspect", "lada-nonexistent-xyz:latest"])))
        XCTAssertEqual(explanation.fixes, [.pullImage("lada-nonexistent-xyz:latest")])
    }

    func testExplainsPortInUse() throws {
        for message in ["Error: failed to bind 0.0.0.0:8080: address already in use", "Error: listen tcp :5432: bind: Address already in use", "Error: port 3000: address already in use"] {
            let explanation = try XCTUnwrap(FailureExplainer.explain(cliError(message)), message)
            let port = message.contains("8080") ? 8080 : (message.contains("5432") ? 5432 : 3000)
            XCTAssertEqual(explanation.fixes, [.chooseOtherPort(port)], message)
        }
    }

    func testConnectionRefusedOutsideTheRuntimeIsNotARuntimeProblem() {
        let pull = FailureExplainer.explain(cliError("Error: dial tcp 10.0.0.5:443: connect: connection refused", command: ["image", "pull", "x"]))
        XCTAssertFalse(pull?.fixes.contains(.startRuntime) ?? false)
        let api = FailureExplainer.explain(cliError("Error: failed to connect to container-apiserver: connection refused", command: ["list"]))
        XCTAssertEqual(api?.fixes, [.startRuntime])
    }

    func testUnknownFailureHasNoExplanation() {
        XCTAssertNil(FailureExplainer.explain(cliError("Error: something nobody has seen before")))
    }

    func testExplainerNeverOffersPullForAHostileReference() throws {
        let explanation = FailureExplainer.explain(cliError("Error: image not found: --help"))
        XCTAssertFalse(explanation?.fixes.contains { if case .pullImage = $0 { return true } else { return false } } ?? false)
    }

    func testFixActionTitles() {
        XCTAssertEqual(FixAction.createDNSDomain("test").title, "Create DNS Domain 'test'…")
        XCTAssertEqual(FixAction.startRuntime.title, "Start Container System")
        XCTAssertEqual(FixAction.chooseOtherPort(8080).title, "Find a Free Port")
    }

    // MARK: Stacks

    func testStackNeedsDNSDomainOnlyWithoutDefault() {
        let parsed = ComposeParser.parse(yaml: """
        services:
          db:
            image: postgres:16
          web:
            image: nginx:latest
        """)
        XCTAssertTrue(ComposeParser.stackNeedsDNSDomain(parsed, defaultDNSDomain: nil))
        XCTAssertTrue(ComposeParser.stackNeedsDNSDomain(parsed, defaultDNSDomain: ""))
        XCTAssertFalse(ComposeParser.stackNeedsDNSDomain(parsed, defaultDNSDomain: "test"))
        let single = ComposeParser.parse(yaml: "services:\n  web:\n    image: nginx:latest\n")
        XCTAssertFalse(ComposeParser.stackNeedsDNSDomain(single, defaultDNSDomain: nil), "one service has no peer to reach")
    }

    func testAliasNoteNoLongerMentionsPropertySet() {
        let parsed = ComposeParser.parse(yaml: "services:\n  db:\n    image: postgres:16\n")
        let svc = parsed.services[0]
        let notes = ComposeParser.serviceDNSAliases(for: svc, defaultDNSDomain: nil, claimedNames: []).notes
        XCTAssertFalse(notes.joined().contains("property set"))
        XCTAssertTrue(notes.joined().contains("DNS Domains"))
    }

    // MARK: AppState flows

    private func makeState(_ mock: MockContainerRuntimeService) -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        return AppState(preferences: preferences, injectedService: mock)
    }

    func testInvalidDNSNameNeverWritesAScript() async {
        let mock = MockContainerRuntimeService()
        let state = makeState(mock)
        var launched: [URL] = []
        state.privilegedScriptLauncher = { launched.append($0) }
        let ok = await state.createDNSDomain(named: "Bad Name", pollInterval: 0.01, timeout: 0.05)
        XCTAssertFalse(ok)
        XCTAssertTrue(launched.isEmpty)
        XCTAssertNotNil(state.activeError)
    }

    func testCreateDNSDomainLaunchesScriptAndPollsUntilListed() async throws {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = []
        let state = makeState(mock)
        var launched: [URL] = []
        var script = ""
        state.privilegedScriptLauncher = { url in
            launched.append(url)
            script = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            mock.simulatedDNSDomains = ["lada.local"] // the user typed the password in Terminal
        }
        let ok = await state.createDNSDomain(named: "lada.local", pollInterval: 0.01, timeout: 1)
        XCTAssertTrue(ok)
        XCTAssertEqual(state.dnsDomains, ["lada.local"])
        XCTAssertTrue(script.contains("system dns create lada.local\n"), script)
        let folder = try XCTUnwrap(launched.first).deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the private script folder is removed afterwards")
    }

    func testCreateDNSDomainTimesOutWithAPlainMessage() async {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = []
        let state = makeState(mock)
        state.privilegedScriptLauncher = { _ in }
        let ok = await state.createDNSDomain(named: "test", pollInterval: 0.01, timeout: 0.05)
        XCTAssertFalse(ok)
        XCTAssertTrue(state.activityEvents.contains { $0.title.contains("test") && $0.outcome == .warning })
    }

    func testDeleteDNSDomainPollsUntilGone() async {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = ["test"]
        let state = makeState(mock)
        state.privilegedScriptLauncher = { _ in
            mock.simulatedDNSDomains = []
        }
        let ok = await state.deleteDNSDomain(named: "test", pollInterval: 0.01, timeout: 1)
        XCTAssertTrue(ok)
        XCTAssertEqual(state.dnsDomains, [])
    }

    func testMakeDefaultWritesOnlyTheDNSKeyAndOffersRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("container/config.toml")
        let state = makeState(MockContainerRuntimeService())
        state.containerConfigURL = url
        XCTAssertTrue(state.setDefaultDNSDomain("test"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[dns]\ndomain = \"test\"\n")
        XCTAssertTrue(state.dnsDefaultNeedsRestart)

        try "[kernel]\nbinaryPath = \"k\"\n\n[dns]\ndomain = \"test\"\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(state.setDefaultDNSDomain(nil))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[kernel]\nbinaryPath = \"k\"\n\n[dns]\n")
        XCTAssertFalse(state.setDefaultDNSDomain("Bad Name"))
    }

    func testCreateOfAnExistingDomainNeverLaunchesTerminal() async {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = ["test"]
        let state = makeState(mock)
        var launched = 0
        state.privilegedScriptLauncher = { _ in launched += 1 }
        let ok = await state.createDNSDomain(named: "test", pollInterval: 0.01, timeout: 0.05)
        XCTAssertTrue(ok)
        XCTAssertEqual(launched, 0)
    }

    func testOnlyOneDNSChangeAtATime() async {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = []
        let state = makeState(mock)
        var launched = 0
        state.privilegedScriptLauncher = { _ in launched += 1 }
        async let first = state.createDNSDomain(named: "one", pollInterval: 0.02, timeout: 0.2)
        await Task.yield()
        let second = await state.createDNSDomain(named: "two", pollInterval: 0.02, timeout: 0.2)
        _ = await first
        XCTAssertFalse(second)
        XCTAssertEqual(launched, 1)
        XCTAssertNil(state.dnsChangeInFlight)
    }

    func testCancelledPollingStops() async {
        let mock = MockContainerRuntimeService()
        mock.simulatedDNSDomains = []
        let state = makeState(mock)
        state.privilegedScriptLauncher = { _ in }
        let start = Date()
        let task = Task { await state.createDNSDomain(named: "test", pollInterval: 0.05, timeout: 5) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let ok = await task.value
        XCTAssertFalse(ok)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testFixActionsRunTheRightOperations() async {
        let mock = MockContainerRuntimeService()
        let state = makeState(mock)
        await state.perform(.startBuilder)
        XCTAssertTrue(mock.recordedOperations.contains { $0.hasPrefix("startBuilder") })
        await state.perform(.pullImage("alpine:3.20"))
        XCTAssertTrue(mock.recordedOperations.contains { $0.contains("pullImage") })
        await state.perform(.createDNSDomain("test"))
        XCTAssertEqual(state.dnsDomainCreateDraft, "test")
        await state.perform(.openSettings)
        XCTAssertEqual(state.selectedSection, .settings)
    }
}
