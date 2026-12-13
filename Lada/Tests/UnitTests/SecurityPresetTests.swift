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

    func testLabNetworkIsCreatedInternalWhenMissing() {
        let plan = VulnerableLab.networkPlan(existing: [], networksSupported: true)
        XCTAssertEqual(plan.name, "lada-lab")
        XCTAssertEqual(plan.create?.isInternal, true)
        XCTAssertTrue(plan.create?.buildCLIArguments().contains("--internal") == true)
        XCTAssertNil(plan.note)
    }

    func testExistingInternalLabNetworkIsReused() {
        let existing = NetworkModel(id: "lada-lab", mode: "hostOnly", plugin: "container-network-vmnet",
                                    ipv4Subnet: "192.168.128.0/24", ipv4Gateway: "192.168.128.1",
                                    ipv6Subnet: nil, creationDate: Date(), labels: [:], isBuiltin: false)
        let plan = VulnerableLab.networkPlan(existing: [existing], networksSupported: true)
        XCTAssertEqual(plan.name, "lada-lab")
        XCTAssertNil(plan.create)
        XCTAssertNil(plan.note)
    }

    func testAnOpenLabNetworkOrAnOldMacIsSaidPlainly() {
        let open = NetworkModel(id: "lada-lab", mode: "nat", plugin: "container-network-vmnet",
                                ipv4Subnet: "192.168.129.0/24", ipv4Gateway: "192.168.129.1",
                                ipv6Subnet: nil, creationDate: Date(), labels: [:], isBuiltin: false)
        let reused = VulnerableLab.networkPlan(existing: [open], networksSupported: true)
        XCTAssertEqual(reused.name, "lada-lab")
        XCTAssertNil(reused.create)
        XCTAssertTrue(reused.note?.contains("isn't internal") == true, reused.note ?? "")
        let old = VulnerableLab.networkPlan(existing: [], networksSupported: false)
        XCTAssertEqual(old.name, "default")
        XCTAssertNil(old.create)
        XCTAssertTrue(old.note?.contains("macOS 26") == true, old.note ?? "")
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
    }

    func testInternalStacksFallBackOnOldMacsWithAWarning() {
        var stack = ParsedComposeStack(projectName: "vuln-lab", declaredNetworks: ["default"])
        stack.internalNetworks = ["default"]
        let fallback = ComposeParser.stackNetwork(for: stack, networksSupported: false, runningMemberNetworks: [])
        XCTAssertEqual(fallback.name, "default")
        XCTAssertTrue(fallback.note?.contains("internal") == true, fallback.note ?? "")
        let own = ComposeParser.stackNetwork(for: stack, networksSupported: true, runningMemberNetworks: [])
        XCTAssertEqual(own.name, "vuln-lab_default")
        XCTAssertEqual(stack.networkCreateRequest(name: own.name).isInternal, true)
        XCTAssertEqual(ParsedComposeStack(projectName: "p").networkCreateRequest(name: "p_default").isInternal, false)
    }
}
