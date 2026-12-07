import XCTest
@testable import Lada

final class ReclaimPlanTests: XCTestCase {
    private func container(_ id: String, image: String, state: ContainerState, mounts: [MountAttachment] = [],
                           networks: [String] = ["default"]) -> ContainerModel {
        ContainerModel(
            id: id, imageReference: image, state: state, configuration: ContainerConfigurationModel(mounts: mounts),
            networks: networks.map { ContainerNetworkAttachment(network: $0, hostname: "h", ipv4Address: "192.168.64.2/24", ipv4Gateway: "192.168.64.1") },
            rawInspectJSON: "{}"
        )
    }

    private func image(_ ref: String, digest: String) -> ImageModel {
        ImageModel(fullReference: ref, digest: digest)
    }

    func testExcludesInUseImagesAndKeepsUnused() {
        let plan = ReclaimPlan.make(
            containers: [container("web", image: "nginx:latest", state: .running)],
            images: [image("docker.io/library/nginx:latest", digest: "sha256:aaa"), image("docker.io/library/redis:7", digest: "sha256:bbb")],
            volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertEqual(plan.images.map(\.fullReference), ["docker.io/library/redis:7"])
    }

    func testStoppedContainerStillHoldsItsImage() {
        let plan = ReclaimPlan.make(
            containers: [container("old", image: "redis:7", state: .stopped)],
            images: [image("docker.io/library/redis:7", digest: "sha256:bbb")],
            volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertTrue(plan.images.isEmpty)
        XCTAssertEqual(plan.stoppedContainers.map(\.id), ["old"])
    }

    func testWithoutAllUnusedOnlyDanglingImagesAreListed() {
        let plan = ReclaimPlan.make(
            containers: [],
            images: [image("docker.io/library/redis:7", digest: "sha256:bbb"), image("<none>:<none>", digest: "sha256:ccc")],
            volumes: [], networks: [], includeAllUnusedImages: false)
        XCTAssertEqual(plan.images.map(\.digest), ["sha256:ccc"])
        let all = ReclaimPlan.make(
            containers: [], images: [image("docker.io/library/redis:7", digest: "sha256:bbb"), image("<none>:<none>", digest: "sha256:ccc")],
            volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertEqual(all.images.count, 2)
    }

    func testExcludesReferencedVolumes() {
        let mount = MountAttachment(kind: .volume, source: "pgdata", destination: "/var/lib/postgresql", volumeName: "pgdata")
        let plan = ReclaimPlan.make(
            containers: [container("db", image: "postgres:17", state: .running, mounts: [mount])],
            images: [], volumes: [VolumeModel(id: "pgdata"), VolumeModel(id: "scratch")], networks: [], includeAllUnusedImages: false)
        XCTAssertEqual(plan.volumes.map(\.name), ["scratch"])
        XCTAssertFalse(plan.volumeInfoIncomplete)
    }

    func testVolumeReferencedBySourceOnlyCountsAsReferenced() {
        let mount = MountAttachment(kind: .volume, source: "pgdata", destination: "/data")
        let plan = ReclaimPlan.make(
            containers: [container("db", image: "postgres:17", state: .stopped, mounts: [mount])],
            images: [], volumes: [VolumeModel(id: "pgdata")], networks: [], includeAllUnusedImages: false)
        XCTAssertTrue(plan.volumes.isEmpty)
    }

    func testUnknownMountInfoTreatsVolumesAsInUse() {
        let blind = ContainerModel(id: "x", imageReference: "a:1", state: .running)   // no inspect data, no mounts
        let plan = ReclaimPlan.make(containers: [blind], images: [], volumes: [VolumeModel(id: "scratch")],
                                    networks: [], includeAllUnusedImages: false)
        XCTAssertTrue(plan.volumes.isEmpty)
        XCTAssertTrue(plan.volumeInfoIncomplete)
    }

    func testNetworksSkipDefaultBuiltinAndAttachedOnes() {
        let plan = ReclaimPlan.make(
            containers: [container("web", image: "a:1", state: .running, networks: ["default", "front"])],
            images: [], volumes: [],
            networks: [NetworkModel(id: "default", ipv4Subnet: "192.168.64.0/24"),
                       NetworkModel(id: "front", ipv4Subnet: "192.168.65.0/24"),
                       NetworkModel(id: "spare", ipv4Subnet: "192.168.66.0/24")],
            includeAllUnusedImages: false)
        XCTAssertEqual(plan.networks.map(\.name), ["spare"])
    }

    func testDefaultNetworkIsNeverListedEvenIfNotBuiltinFlagged() {
        let plan = ReclaimPlan.make(containers: [], images: [], volumes: [],
                                    networks: [NetworkModel(id: "default", ipv4Subnet: "192.168.64.0/24", isBuiltin: false)],
                                    includeAllUnusedImages: false)
        XCTAssertTrue(plan.networks.isEmpty)
        XCTAssertTrue(plan.isEmpty)
    }

    func testRunningContainersAreNeverListed() {
        let plan = ReclaimPlan.make(
            containers: [container("a", image: "a:1", state: .running), container("b", image: "a:1", state: .exited)],
            images: [], volumes: [], networks: [], includeAllUnusedImages: false)
        XCTAssertEqual(plan.stoppedContainers.map(\.id), ["b"])
    }
}

final class ReclaimStepTests: XCTestCase {
    func testStepsRunInSafeOrderWithStoppedContainersLast() {
        XCTAssertEqual(ReclaimStep.allCases, [.images, .volumes, .networks, .containers])
    }

    func testCommandsAreDeletesNeverPrunes() {
        XCTAssertEqual(ReclaimStep.images.arguments(targets: ["a:1"]), ["image", "delete", "a:1"])
        XCTAssertEqual(ReclaimStep.containers.arguments(targets: ["c"]), ["delete", "c"])
        XCTAssertEqual(ReclaimStep.volumes.arguments(targets: ["v"]), ["volume", "delete", "v"])
        XCTAssertEqual(ReclaimStep.networks.arguments(targets: ["n"]), ["network", "delete", "n"])
        for step in ReclaimStep.allCases { XCTAssertFalse(step.arguments(targets: ["x"]).contains("prune")) }
    }

    func testRuntimeManagedContainersAreNeverInThePlanButStillHoldTheirImage() {
        let builder = ContainerModel(
            id: "buildkit", imageReference: "ghcr.io/apple/container-builder-shim/builder:0.7", state: .stopped,
            configuration: ContainerConfigurationModel(labels: ["com.apple.container.plugin": "builder"]), rawInspectJSON: "{}")
        let machine = ContainerModel(
            id: "devbox", imageReference: "ubuntu:24.04", state: .stopped,
            configuration: ContainerConfigurationModel(labels: ["com.apple.container.resource.role": "machine"]), rawInspectJSON: "{}")
        let plan = ReclaimPlan.make(
            containers: [builder, machine],
            images: [ImageModel(fullReference: "ghcr.io/apple/container-builder-shim/builder:0.7", digest: "sha256:b1"),
                     ImageModel(fullReference: "docker.io/library/ubuntu:24.04", digest: "sha256:u1")],
            volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertTrue(plan.stoppedContainers.isEmpty)
        XCTAssertTrue(plan.images.isEmpty)
        XCTAssertTrue(plan.items(for: Set(ReclaimStep.allCases)).isEmpty)
    }

    func testRecheckSkipsItemsThatAreNoLongerUnusedAndNeverAddsNew() {
        let a = ContainerModel(id: "a", imageReference: "x:1", state: .stopped, rawInspectJSON: "{}")
        let b = ContainerModel(id: "b", imageReference: "x:1", state: .stopped, rawInspectJSON: "{}")
        let shown = ReclaimPlan.make(containers: [a, b], images: [], volumes: [], networks: [], includeAllUnusedImages: false)
        let confirmed = shown.items(for: [.containers])
        XCTAssertEqual(confirmed.map(\.target), ["a", "b"])
        // "b" was started meanwhile, "c" stopped meanwhile.
        let nowB = ContainerModel(id: "b", imageReference: "x:1", state: .running, rawInspectJSON: "{}")
        let c = ContainerModel(id: "c", imageReference: "x:1", state: .stopped, rawInspectJSON: "{}")
        let fresh = ReclaimPlan.make(containers: [a, nowB, c], images: [], volumes: [], networks: [], includeAllUnusedImages: false)
        let split = ReclaimPlan.recheck(confirmed: confirmed, fresh: fresh)
        XCTAssertEqual(split.delete.map(\.target), ["a"])
        XCTAssertEqual(split.skipped.map(\.target), ["b"])
        XCTAssertFalse(split.delete.contains { $0.target == "c" })
    }
}

final class CommandPaletteTests: XCTestCase {
    private func inputs() -> UniversalSearch.Inputs {
        var i = UniversalSearch.Inputs()
        i.containers = [
            ContainerModel(id: "nginx-ingress", imageReference: "docker.io/library/nginx:latest", state: .running),
            ContainerModel(id: "postgres-dev", imageReference: "docker.io/library/postgres:17", state: .stopped)
        ]
        return i
    }

    private func titles(_ query: String, selected: String? = nil, recent: [String] = []) -> [String] {
        CommandPalette.items(query: query, inputs: inputs(), context: PaletteContext(selectedContainerID: selected, recentActionIDs: recent)).map(\.title)
    }

    func testFuzzyQueryFindsStopNginx() {
        XCTAssertTrue(titles("stp ng").contains("Stop nginx-ingress"))
    }

    func testFuzzyDoesNotMatchUnrelated() {
        XCTAssertFalse(titles("stp ng").contains("Start postgres-dev"))
    }

    func testStateDecidesWhichContainerActionsExist() {
        let all = titles("nginx")
        XCTAssertTrue(all.contains("Restart nginx-ingress"))
        XCTAssertTrue(all.contains("Open terminal in nginx-ingress"))
        XCTAssertFalse(all.contains("Start nginx-ingress"))
        XCTAssertTrue(titles("postgres").contains("Start postgres-dev"))
        XCTAssertFalse(titles("postgres").contains("Stop postgres-dev"))
    }

    func testPrefixRanksAboveWordPrefixAboveSubstring() {
        XCTAssertEqual(CommandPalette.matchRank(query: "new", title: "New container"), 0)
        XCTAssertEqual(CommandPalette.matchRank(query: "cont", title: "New container"), 1)
        XCTAssertEqual(CommandPalette.matchRank(query: "ontai", title: "New container"), 2)
        XCTAssertEqual(CommandPalette.matchRank(query: "ncr", title: "New container"), 3)
        XCTAssertNil(CommandPalette.matchRank(query: "xyz", title: "New container"))
    }

    func testSelectedContainerActionsComeFirstAmongEquals() {
        let list = titles("re", selected: "nginx-ingress")
        let restartNginx = list.firstIndex(of: "Restart nginx-ingress")
        let reclaim = list.firstIndex(of: "Reclaim space…")
        XCTAssertNotNil(restartNginx)
        XCTAssertNotNil(reclaim)
        XCTAssertLessThan(restartNginx!, reclaim!)
    }

    func testEmptyQueryListsRecentActionsInOrder() {
        let recent = [PaletteAction.reclaimSpace.id, PaletteAction.stop("nginx-ingress").id]
        XCTAssertEqual(titles("", recent: recent), ["Reclaim space…", "Stop nginx-ingress"])
    }

    func testEmptyQueryWithoutHistorySuggestsCommonActions() {
        let list = titles("", selected: "nginx-ingress")
        XCTAssertEqual(list.first, "Stop nginx-ingress")
        XCTAssertTrue(list.contains("New container…"))
        XCTAssertTrue(list.contains("Reclaim space…"))
    }

    func testRecentActionsForGoneContainersAreDropped() {
        XCTAssertEqual(titles("", recent: [PaletteAction.stop("deleted").id, PaletteAction.settings.id]), ["Settings"])
    }

    func testNavigationResultsAreIncluded() {
        let items = CommandPalette.items(query: "postgres", inputs: inputs(), context: PaletteContext())
        XCTAssertTrue(items.contains { if case .navigation(let r) = $0 { return r.kind == .container } else { return false } })
    }

    func testBulkActionsOnlyWhenTheyApply() {
        XCTAssertTrue(titles("all").contains("Stop all running containers"))
        XCTAssertTrue(titles("all").contains("Start all stopped containers"))
        var none = UniversalSearch.Inputs()
        none.containers = [ContainerModel(id: "a", imageReference: "a:1", state: .running)]
        let list = CommandPalette.items(query: "all", inputs: none, context: PaletteContext()).map(\.title)
        XCTAssertFalse(list.contains("Start all stopped containers"))
    }

    func testMalformedActionIDsDoNotCrash() {
        XCTAssertNil(PaletteAction(id: ""))
        XCTAssertNil(PaletteAction(id: "nope"))
    }

    func testActionIdentifiersRoundTrip() {
        for action in [PaletteAction.newContainer, .pullImage, .reclaimSpace, .startAll, .stopAll, .buildImage, .newStack, .settings,
                       .start("a"), .stop("a"), .restart("a"), .openTerminal("a")] {
            XCTAssertEqual(PaletteAction(id: action.id), action)
        }
    }
}

final class ReclaimInfrastructureImageTests: XCTestCase {
    private let vminit = ImageModel(fullReference: "ghcr.io/apple/containerization/vminit:0.34.0", digest: "sha256:v1")
    private let builder = ImageModel(fullReference: "ghcr.io/apple/container-builder-shim/builder:0.13.1", digest: "sha256:b1")
    private let other = ImageModel(fullReference: "docker.io/library/redis:7", digest: "sha256:r1")

    func testInfrastructureImagesAreNeverListedByKnownRepository() {
        let plan = ReclaimPlan.make(containers: [], images: [vminit, builder, other], volumes: [], networks: [],
                                    includeAllUnusedImages: true)
        XCTAssertEqual(plan.images.map(\.fullReference), ["docker.io/library/redis:7"])
    }

    func testAnyTagOfAnInfrastructureRepositoryIsProtected() {
        let newer = ImageModel(fullReference: "ghcr.io/apple/containerization/vminit:9.9.9", digest: "sha256:v2")
        let kernel = ImageModel(fullReference: "ghcr.io/apple/containerization/kernel:1", digest: "sha256:k1")
        let plan = ReclaimPlan.make(containers: [], images: [newer, kernel], volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertTrue(plan.images.isEmpty)
    }

    func testConfiguredBuilderAndInitImagesAreProtectedWhateverTheirRepository() {
        let custom = ImageModel(fullReference: "registry.example.com/team/builder:2", digest: "sha256:c1")
        let plan = ReclaimPlan.make(containers: [], images: [custom, other], volumes: [], networks: [],
                                    includeAllUnusedImages: true,
                                    protectedImageReferences: ["registry.example.com/team/builder:1"])
        XCTAssertEqual(plan.images.map(\.fullReference), ["docker.io/library/redis:7"])
    }

    func testImagesAreDeletedByReferenceNeverDigest() {
        let untagged = ImageModel(fullReference: "docker.io/library/old:<none>", tag: "<none>", digest: "sha256:d1")
        let plan = ReclaimPlan.make(containers: [], images: [untagged, other], volumes: [], networks: [], includeAllUnusedImages: true)
        XCTAssertEqual(plan.items(for: [.images]).map(\.target), ["docker.io/library/old:<none>", "docker.io/library/redis:7"])
    }
}

final class PaletteConfirmationTests: XCTestCase {
    func testOnlyBulkActionsNeedConfirmation() {
        XCTAssertTrue(PaletteAction.stopAll.needsConfirmation)
        XCTAssertTrue(PaletteAction.startAll.needsConfirmation)
        for action in [PaletteAction.settings, .reclaimSpace, .newContainer, .stop("a"), .start("a"), .restart("a")] {
            XCTAssertFalse(action.needsConfirmation)
        }
    }

    @MainActor
    func testUnconfirmedBulkActionDoesNothing() async {
        let mock = MockContainerRuntimeService()
        let state = AppState(injectedService: mock)
        state.containers = mock.simulatedContainers
        state.perform(.stopAll)   // not confirmed: nothing may run
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(mock.recordedOperations.contains { $0.hasPrefix("stopContainer") })
    }
}

@MainActor
final class ReclaimSpaceRunTests: XCTestCase {
    func testRunDeletesOnlyConfirmedUnusedItemsAndKeepsInfrastructure() async {
        let mock = MockContainerRuntimeService()
        let old = ContainerModel(id: "old", imageReference: "docker.io/library/redis:7", state: .stopped, rawInspectJSON: "{}")
        let props = mock.simulatedProperties
        mock.simulatedContainers = [old]
        mock.simulatedImages = [
            ImageModel(fullReference: "docker.io/library/redis:7", digest: "sha256:r1"),
            ImageModel(fullReference: "docker.io/library/orphan:1", digest: "sha256:o1"),
            ImageModel(fullReference: props.build.image, digest: "sha256:b1"),
            ImageModel(fullReference: props.vminit.image, digest: "sha256:v1")
        ]
        mock.simulatedVolumes = []
        mock.simulatedNetworks = []
        let state = AppState(injectedService: mock)
        let managed = (try? await mock.listRuntimeManagedContainers()) ?? []
        XCTAssertEqual(managed.first?.imageReference, props.build.image)
        state.containers = mock.simulatedContainers
        state.images = mock.simulatedImages
        state.systemProperties = props
        let plan = state.reclaimPlan(includeAllUnusedImages: true, runtimeManaged: managed)
        XCTAssertEqual(plan.images.map(\.fullReference), ["docker.io/library/orphan:1"])
        XCTAssertEqual(plan.stoppedContainers.map(\.id), ["old"])

        let outcome = await state.reclaimSpace(confirmed: plan.items(for: Set(ReclaimStep.allCases)), allUnusedImages: true)
        XCTAssertEqual(outcome.removed.map(\.target), ["docker.io/library/orphan:1", "old"])
        XCTAssertTrue(outcome.skipped.isEmpty)
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertNotNil(outcome.before)
        XCTAssertNotNil(outcome.after)
        XCTAssertTrue(mock.simulatedContainers.isEmpty)
        XCTAssertEqual(mock.simulatedImages.count, 3)
    }

    func testItemsConfirmedButNoLongerUnusedAreSkipped() async {
        let mock = MockContainerRuntimeService()
        let old = ContainerModel(id: "old", imageReference: "docker.io/library/redis:7", state: .stopped, rawInspectJSON: "{}")
        mock.simulatedContainers = [old]
        mock.simulatedImages = []
        mock.simulatedVolumes = []
        mock.simulatedNetworks = []
        let state = AppState(injectedService: mock)
        state.containers = [old]
        let confirmed = state.reclaimPlan(includeAllUnusedImages: false).items(for: [.containers])
        XCTAssertEqual(confirmed.map(\.target), ["old"])
        // The container was started after the preview.
        mock.simulatedContainers = [ContainerModel(id: "old", imageReference: "docker.io/library/redis:7", state: .running, rawInspectJSON: "{}")]
        let outcome = await state.reclaimSpace(confirmed: confirmed, allUnusedImages: false)
        XCTAssertTrue(outcome.removed.isEmpty)
        XCTAssertEqual(outcome.skipped.map(\.target), ["old"])
        XCTAssertEqual(mock.simulatedContainers.count, 1)
    }
}
