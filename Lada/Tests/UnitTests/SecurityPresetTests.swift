import XCTest
@testable import Lada

/// The Security category of the Image Library and the security stack templates.
final class SecurityPresetTests: XCTestCase {
    private var security: [DockerHubRepositoryItem] {
        DockerHubService.curatedCatalog.filter { $0.category == .security }
    }

    private func item(_ slug: String) throws -> DockerHubRepositoryItem {
        try XCTUnwrap(DockerHubService.curatedCatalog.first { $0.slug == slug }, slug)
    }

    func testSecurityCategoryListsTheVerifiedImages() {
        XCTAssertEqual(DockerHubCategory.security.rawValue, "Security")
        XCTAssertEqual(Set(security.map(\.slug)), [
            "zaproxy/zap-stable", "bkimminich/juice-shop", "mpepping/cyberchef", "aquasec/trivy",
            "mitmproxy/mitmproxy", "kalilinux/kali-rolling", "instrumentisto/nmap", "projectdiscovery/nuclei",
            "zricethezav/gitleaks", "zeek/zeek", "jasonish/suricata", "vaultwarden/server"
        ])
    }

    /// Every tag offered was checked for an arm64 build on Docker Hub; the recommended one is a
    /// pinned version, except where the publisher only has a rolling tag.
    func testSecurityImagesAreArm64AndPinned() {
        for item in security {
            XCTAssertTrue(item.architectures.contains("arm64"), item.slug)
            XCTAssertFalse(item.isOfficial, item.slug)
            if item.slug != "kalilinux/kali-rolling" {
                XCTAssertNotEqual(item.availableTags.first, "latest", item.slug)
            }
            for port in item.recommendedPorts {
                XCTAssertEqual(port.hostAddress, "127.0.0.1", "\(item.slug) publishes beyond this Mac")
            }
        }
    }

    func testToolboxImagesStayUpForTheTerminal() throws {
        for slug in ["instrumentisto/nmap", "projectdiscovery/nuclei", "zricethezav/gitleaks", "zeek/zeek", "jasonish/suricata"] {
            let request = try item(slug).buildDeployRequest(selectedTag: try item(slug).availableTags[0])
            XCTAssertEqual(request.entrypointOverride, "sleep", slug)
            XCTAssertEqual(request.commandArguments, ["infinity"], slug)
            let args = request.buildCLIArguments()
            XCTAssertFalse(args.contains("-i"), slug)
            XCTAssertEqual(args[args.index(after: try XCTUnwrap(args.firstIndex(of: "--entrypoint")))], "sleep", slug)
        }
    }

    func testKaliRunsAsAShellImage() throws {
        XCTAssertTrue(ContainerCreateRequest.isShellBaseImage("kalilinux/kali-rolling:latest"))
        let args = try item("kalilinux/kali-rolling").buildDeployRequest(selectedTag: "latest").buildCLIArguments()
        XCTAssertTrue(args.contains("-t"))
        XCTAssertFalse(args.contains("-i"))
    }

    func testServicesGetTheirCommandsAndMemory() throws {
        let zap = try item("zaproxy/zap-stable").buildDeployRequest(selectedTag: "2.17.1", defaultMemoryMB: 1024)
        XCTAssertEqual(zap.commandArguments, ["zap-webswing.sh"])
        XCTAssertEqual(zap.memoryMB, 2048, "ZAP's desktop needs more than the default")
        XCTAssertEqual(try item("zaproxy/zap-stable").buildDeployRequest(selectedTag: "2.17.1", defaultMemoryMB: 4096).memoryMB, 4096)
        let mitm = try item("mitmproxy/mitmproxy").buildDeployRequest(selectedTag: "12.3.1")
        XCTAssertEqual(mitm.commandArguments, ["mitmweb", "--web-host", "0.0.0.0"])
        // The web UI's login token is printed to the logs only when Python doesn't buffer them.
        XCTAssertTrue(mitm.environmentVariables.contains { $0.key == "PYTHONUNBUFFERED" && $0.value == "1" })
        XCTAssertEqual(try item("aquasec/trivy").buildDeployRequest(selectedTag: "0.77.0").commandArguments,
                       ["server", "--listen", "0.0.0.0:4954"])
    }

    /// The Trivy server answers scans only with a token generated per deploy (checked live:
    /// 401 without `Trivy-Token`, 200 with it).
    func testTrivyServerRequiresAGeneratedToken() throws {
        let a = try item("aquasec/trivy").buildDeployRequest(selectedTag: "0.77.0")
        let b = try item("aquasec/trivy").buildDeployRequest(selectedTag: "0.77.0")
        let token = try XCTUnwrap(a.environmentVariables.first { $0.key == "TRIVY_TOKEN" })
        XCTAssertTrue(token.isSecret)
        XCTAssertNotEqual(token.value, b.environmentVariables.first { $0.key == "TRIVY_TOKEN" }?.value)
        let stack = ComposeParser.parse(yaml: try template("security-scanners").instantiate())
        let env = try XCTUnwrap(stack.services.first { $0.serviceName == "trivy" }).environment
        XCTAssertEqual(env.first { $0.key == "TRIVY_TOKEN" }?.value.count ?? 0 > 12, true)
    }

    // MARK: Vulnerable labs

    func testOnlyJuiceShopIsALabAndItDeploysOnTheInternalNetwork() throws {
        XCTAssertEqual(security.filter(\.isVulnerableLab).map(\.slug), ["bkimminich/juice-shop"])
        let juice = try item("bkimminich/juice-shop")
        XCTAssertEqual(juice.buildDeployRequest(selectedTag: "v20.5.0").networkName, VulnerableLab.networkName)
        XCTAssertEqual(try item("mpepping/cyberchef").buildDeployRequest(selectedTag: "v11.7.0").networkName, "default")
        XCTAssertEqual(ImageLibraryCardModel(item: juice, pulledReferences: []).badge, .vulnerableLab)
        XCTAssertEqual(ImageLibraryCardModel.Badge.vulnerableLab.title, "Intentionally vulnerable")
        XCTAssertTrue(juice.description.contains("Intentionally vulnerable"), juice.description)
        XCTAssertTrue(juice.description.contains("internal network"), juice.description)
    }

    private func network(_ id: String, mode: String) -> NetworkModel {
        NetworkModel(id: id, mode: mode, plugin: "container-network-vmnet", ipv4Subnet: "192.168.128.0/24",
                     ipv4Gateway: "192.168.128.1", ipv6Subnet: nil, creationDate: Date(), labels: [:], isBuiltin: false)
    }

    func testLabNetworkIsCreatedInternalWhenMissing() throws {
        guard case .create(let request) = VulnerableLab.networkPlan(existing: [network("default", mode: "nat")], networksSupported: true) else {
            return XCTFail("expected a create")
        }
        XCTAssertEqual(request.name, "lada-lab")
        XCTAssertTrue(request.isInternal)
        XCTAssertTrue(request.buildCLIArguments().contains("--internal"))
    }

    func testExistingInternalLabNetworkIsReused() {
        XCTAssertEqual(VulnerableLab.networkPlan(existing: [network("lada-lab", mode: "hostOnly")], networksSupported: true),
                       .use("lada-lab"))
    }

    /// Labs fail closed: no internal network means no lab, never the open 'default' network.
    func testLabIsRefusedWhenNoInternalNetworkCanBeEnsured() {
        guard case .refuse(let open) = VulnerableLab.networkPlan(existing: [network("lada-lab", mode: "nat")], networksSupported: true) else {
            return XCTFail("an open lada-lab must not be used")
        }
        XCTAssertTrue(open.contains("isn't internal"), open)
        guard case .refuse(let old) = VulnerableLab.networkPlan(existing: [], networksSupported: false) else {
            return XCTFail("no networks before macOS 26")
        }
        XCTAssertTrue(old.contains("macOS 26"), old)
        guard case .refuse(let unknown) = VulnerableLab.networkPlan(existing: nil, networksSupported: true) else {
            return XCTFail("an unreadable network list must refuse")
        }
        XCTAssertTrue(unknown.contains("couldn't list"), unknown)
    }

    /// The Create sheet refuses a lab on any network that isn't internal, including one picked by hand.
    func testCreateSheetRefusesALabOnAnOpenNetwork() {
        let networks = [network("default", mode: "nat"), network("lada-lab", mode: "hostOnly"), network("web", mode: "nat")]
        XCTAssertNil(VulnerableLab.networkProblem(networkName: "lada-lab", networks: networks))
        XCTAssertTrue(VulnerableLab.networkProblem(networkName: "default", networks: networks)?.contains("isn't internal") == true)
        XCTAssertTrue(VulnerableLab.networkProblem(networkName: "web", networks: networks)?.contains("isn't internal") == true)
        XCTAssertTrue(VulnerableLab.networkProblem(networkName: "lada-lab", networks: [])?.contains("doesn't exist") == true)
    }

    @MainActor
    private func makeState(_ mock: MockContainerRuntimeService) async -> AppState {
        let preferences = AppPreferences()
        preferences.hasCompletedFirstLaunchSetup = true
        let state = AppState(preferences: preferences, injectedService: mock)
        await state.refreshAll(isUserInitiated: false)
        return state
    }

    /// The cached list may be stale: Låda asks the runtime before planning, so an internal
    /// `lada-lab` created elsewhere is reused instead of failing to create it again.
    @MainActor
    func testLabNetworkPlanUsesTheRuntimesCurrentList() async throws {
        let mock = MockContainerRuntimeService()
        let state = await makeState(mock)
        try await mock.createNetwork(request: NetworkCreateRequest(name: "lada-lab", isInternal: true))
        XCTAssertFalse(state.networks.contains { $0.id == "lada-lab" }, "the cache is stale on purpose")
        let result = await state.prepareVulnerableLabNetwork()
        XCTAssertEqual(result.name, "lada-lab")
        XCTAssertNil(result.problem)
        XCTAssertEqual(mock.recordedOperations.filter { $0.hasPrefix("createNetwork:") }, ["createNetwork:lada-lab"], "created once, by the test")
    }

    @MainActor
    func testLabNetworkCreateFailureIsAProblemNotAFallback() async {
        let mock = MockContainerRuntimeService()
        mock.failingOperations = ["createNetwork:lada-lab"]
        let state = await makeState(mock)
        let result = await state.prepareVulnerableLabNetwork()
        XCTAssertEqual(result.name, "lada-lab")
        XCTAssertTrue(result.problem?.contains("couldn't create") == true, result.problem ?? "")
    }

    @MainActor
    func testOpenLabNetworkIsAProblem() async throws {
        let mock = MockContainerRuntimeService()
        try await mock.createNetwork(request: NetworkCreateRequest(name: "lada-lab"))
        let state = await makeState(mock)
        let result = await state.prepareVulnerableLabNetwork()
        XCTAssertNotEqual(result.name, "default")
        XCTAssertTrue(result.problem?.contains("isn't internal") == true, result.problem ?? "")
    }

    // MARK: Stack templates

    private func template(_ id: String) throws -> ComposeStackTemplate {
        try XCTUnwrap(ComposeStackTemplate.allTemplates.first { $0.id == id }, id)
    }

    func testSecurityTemplatesExist() throws {
        for id in ["vulnerable-web-lab", "security-scanners", "network-forensics"] {
            XCTAssertNoThrow(try template(id))
        }
    }

    /// Labs say what they are, run on an internal network and publish only to this Mac.
    func testVulnerableLabTemplatesAreInternalAndLocal() throws {
        let labs = ComposeStackTemplate.allTemplates.filter(\.isVulnerableLab)
        XCTAssertEqual(labs.map(\.id), ["vulnerable-web-lab"])
        for lab in labs {
            XCTAssertTrue(lab.subtitle.contains("Intentionally vulnerable"), lab.subtitle)
            let parsed = ComposeParser.parse(yaml: lab.instantiate())
            XCTAssertTrue(parsed.usesInternalNetwork, lab.id)
            for svc in parsed.services {
                for port in svc.publishedPorts {
                    XCTAssertEqual(port.hostAddress, "127.0.0.1", "\(lab.id)/\(svc.serviceName)")
                }
            }
            XCTAssertEqual(StackLibraryCardModel(template: lab).badge, "Intentionally vulnerable")
        }
        XCTAssertNil(StackLibraryCardModel(template: try template("security-scanners")).badge)
    }

    /// A named volume is a disk image that only one running container can attach (container 1.7.1:
    /// "The storage device attachment is invalid"), so no template shares one between services.
    func testNoTemplateSharesANamedVolume() {
        for template in ComposeStackTemplate.allTemplates {
            var owner: [String: String] = [:]
            for svc in ComposeParser.parse(yaml: template.instantiate()).services {
                for mount in svc.volumes where mount.kind == .volume {
                    if let other = owner[mount.source] {
                        XCTFail("\(template.id): '\(mount.source)' is mounted by \(other) and \(svc.serviceName)")
                    }
                    owner[mount.source] = svc.serviceName
                }
            }
        }
    }

    func testInternalNetworkIsReadFromTheComposeFile() {
        let yaml = """
        services:
          app:
            image: nginx:1.29
        networks:
          default:
            internal: true
        """
        XCTAssertTrue(ComposeParser.parse(yaml: yaml).usesInternalNetwork)
        let open = yaml.replacingOccurrences(of: "internal: true", with: "driver: bridge")
        XCTAssertFalse(ComposeParser.parse(yaml: open).usesInternalNetwork)
        XCTAssertFalse(ComposeParser.parse(yaml: "services:\n  app:\n    image: nginx:1.29\n").usesInternalNetwork)
        // Every declared network must be internal: one open network keeps the stack open.
        let mixed = yaml + "\n  lab:\n    internal: false\n"
        XCTAssertFalse(ComposeParser.parse(yaml: mixed).usesInternalNetwork)
        // Only the network's own `internal:` key counts, not one nested deeper.
        let nested = yaml.replacingOccurrences(of: "    internal: true", with: "    driver_opts:\n      internal: true")
        XCTAssertFalse(ComposeParser.parse(yaml: nested).usesInternalNetwork)
    }

    /// An internal stack never starts on a network that isn't internal.
    func testInternalStackProblems() {
        var stack = ParsedComposeStack(projectName: "vuln-lab", declaredNetworks: ["default"])
        stack.internalNetworks = ["default"]
        XCTAssertNil(ComposeParser.internalNetworkProblem(for: stack, networkName: "vuln-lab_default", networks: []))
        XCTAssertNil(ComposeParser.internalNetworkProblem(for: stack, networkName: "vuln-lab_default",
                                                          networks: [network("vuln-lab_default", mode: "hostOnly")]))
        XCTAssertNotNil(ComposeParser.internalNetworkProblem(for: stack, networkName: "default", networks: []))
        XCTAssertNotNil(ComposeParser.internalNetworkProblem(for: stack, networkName: "vuln-lab_default",
                                                             networks: [network("vuln-lab_default", mode: "nat")]))
        XCTAssertNotNil(ComposeParser.internalNetworkProblem(for: stack, networkName: "vuln-lab_default", networks: nil))
        let open = ParsedComposeStack(projectName: "p")
        XCTAssertNil(ComposeParser.internalNetworkProblem(for: open, networkName: "default", networks: nil))
    }

    private let labYAML = """
    name: lab
    services:
      target:
        image: docker.io/bkimminich/juice-shop:v20.5.0
    networks:
      default:
        internal: true
    """

    @MainActor
    func testInternalStackRefusesAnOpenExistingNetwork() async throws {
        let mock = MockContainerRuntimeService()
        try await mock.createNetwork(request: NetworkCreateRequest(name: "lab_default"))
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.yamlText = labYAML
        await work.start(appState: state)
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
        XCTAssertTrue(work.consoleLines.contains { $0.contains("isn't internal") }, "\(work.consoleLines)")
    }

    @MainActor
    func testInternalStackRefusesWhenItsNetworkCantBeCreated() async {
        let mock = MockContainerRuntimeService()
        mock.failingOperations = ["createNetwork:lab_default"]
        let state = await makeState(mock)
        let work = StackWorkspace()
        work.yamlText = labYAML
        await work.start(appState: state)
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("createOrRunContainer:") }, "\(work.consoleLines)")
        XCTAssertFalse(work.consoleLines.contains { $0.contains("uses the 'default' network instead") }, "\(work.consoleLines)")
    }

    func testInternalStacksFallBackOnOldMacsWithAWarning() {
        var stack = ParsedComposeStack(projectName: "vuln-lab", declaredNetworks: ["default"])
        stack.internalNetworks = ["default"]
        let fallback = ComposeParser.stackNetwork(for: stack, networksSupported: false, runningMemberNetworks: [])
        XCTAssertEqual(fallback.name, "default")
        XCTAssertNotNil(ComposeParser.internalNetworkProblem(for: stack, networkName: fallback.name, networks: []))
        let own = ComposeParser.stackNetwork(for: stack, networksSupported: true, runningMemberNetworks: [])
        XCTAssertEqual(own.name, "vuln-lab_default")
        XCTAssertEqual(stack.networkCreateRequest(name: own.name).isInternal, true)
        XCTAssertEqual(ParsedComposeStack(projectName: "p").networkCreateRequest(name: "p_default").isInternal, false)
    }
}
