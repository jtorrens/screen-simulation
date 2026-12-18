import Foundation
import ScreenSimulationPresentation
import StudioColor
import StudioMedia
import Testing
@testable import ScreenSimulationNative

private func sceneAuthoring(
    environmentResource: PhysicalSettingsExchange.EnvironmentResource = .init(
        kind: .procedural, fileName: nil, absolutePath: nil, inputTransformID: nil
    ),
    referenceResource: PhysicalSettingsExchange.ReferenceResource = .init(
        kind: .none, fileName: nil, absolutePath: nil, inputTransformID: nil,
        alphaMode: nil, signalColorModel: nil, signalMatrix: nil,
        signalRange: nil, placementID: nil, corners: []
    ),
    referencePlateID: String = "vfx-checker",
    environmentCalibration: EnvironmentAssetCalibration? = nil,
    overrides: [SceneControlOverride] = [],
    activeModel: SceneSimulationModel = .physical,
    vfxContinuity: VfxContinuityAuthoringState = .init()
) throws -> SceneAuthoringDocument {
    let input = try #require(StudioColorInputTransform.catalog.first {
        $0.id == "srgb-encoded-rec709"
    })
    let output = try #require(StudioColorOutputTransform.catalog.first {
        $0.id == "aces2-srgb-sdr-100"
    })
    let device = try #require(try RustDeviceCatalog.builtIns().first)
    let selection = try RustTestAuthoringCoordinator.defaultSelection(
        inputTransformID: input.id, deviceID: device.id, frameRate: .fps24
    )
    let coverGlass = try #require(try RustCoverGlassCatalog.builtIns().first)
    return .init(
        activeModel: activeModel,
        vfxContinuity: vfxContinuity,
        profiles: .init(
            deviceID: device.id,
            coverGlassID: coverGlass.id,
            captureID: selection.capturePresetID,
            lensID: selection.lensPresetID,
            environmentID: selection.environmentSourceID,
            deliveryID: selection.deliveryPresetID,
            recordingID: selection.recordingProfileID
        ),
        overrides: overrides,
        modelOverrides: .init(screen: nil, stages: []),
        context: .init(
            sourceInputTransformID: input.id,
            sourceAlphaMode: StudioAlphaMode.ignore.rawValue,
            sourceColorModel: StudioSignalColorModel.rgb.rawValue,
            sourceYUVMatrix: StudioSignalMatrix.bt709.rawValue,
            sourceSignalRange: StudioSignalRange.full.rawValue,
            sourcePlacementID: "fit",
            previewOutputTransformID: output.id,
            previewPhaseID: "recording-codec",
            referencePlateID: referencePlateID,
            environmentResource: environmentResource,
            referenceResource: referenceResource
        ),
        environmentCalibration: environmentCalibration
    )
}

@Test func sceneRoundTripPreservesBothModelStatesAndTheExplicitSelection() throws {
    let presentation = SceneSimulationModelPresentation.current
    #expect(presentation.options.map(\.id) == [.physical, .vfxContinuity])
    #expect(presentation.relativeLevelID == "vfx-relative-panel-level")
    #expect(presentation.relativeLevelRange == 0 ... 4)
    #expect(presentation.relativeLevelDefault == 1)
    #expect(presentation.emissionPresenceID == "vfx-emission-presence")
    #expect(presentation.emissionPresenceRange == 0 ... 4)
    #expect(presentation.emissionPresenceDefault == 1)
    #expect(presentation.chromaticFringeID == "vfx-chromatic-fringe")
    #expect(presentation.chromaticFringeRange == 0 ... 4)
    #expect(presentation.chromaticFringeDefault == 1)
    let authoring = try sceneAuthoring(
        activeModel: .vfxContinuity,
        vfxContinuity: .init(
            relativePanelLevel: 1.75,
            emissionPresence: 1.5,
            chromaticFringe: 0.75
        )
    )
    let encoded = try JSONEncoder().encode(authoring)
    let decoded = try JSONDecoder().decode(SceneAuthoringDocument.self, from: encoded)

    #expect(decoded.activeModel == .vfxContinuity)
    #expect(decoded.vfxContinuity.relativePanelLevel == 1.75)
    #expect(decoded.vfxContinuity.emissionPresence == 1.5)
    #expect(decoded.vfxContinuity.chromaticFringe == 0.75)
    #expect(decoded.overrides == authoring.overrides)
    #expect(decoded.profiles == authoring.profiles)
    #expect(decoded.context == authoring.context)
}

private func scalarControl(
    _ id: String,
    in presentation: TestPagePresentation?
) -> Double? {
    let controls = (presentation?.previewControls ?? []) + (presentation?.phases ?? []).flatMap {
        $0.sections.flatMap(\.controls)
    }
    guard let descriptor = controls.first(where: { $0.id == id }),
          case let .scalar(control) = descriptor else { return nil }
    return control.value
}

private func sceneCapture() throws -> SavedSceneCapture {
    .init(
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern, patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
            viewerIsFitted: true, authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition
        ),
        thumbnailPNG: Data([1, 2, 3]), generatedEnvironmentEXR: nil
    )
}

private func autosaveCapture(
    durationFrames: Int? = nil,
    currentFrame: Int = 0,
    viewerZoom: Double = 1,
    viewerPanX: Double = 0,
    viewerPanY: Double = 0,
    viewerIsFitted: Bool = true,
    thumbnailPNG: Data = Data([1, 2, 3]),
    animation: SceneAnimationDocument? = nil
) throws -> SavedSceneCapture {
    .init(
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern, patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: currentFrame, durationFrames: durationFrames,
            viewerZoom: viewerZoom, viewerPanX: viewerPanX, viewerPanY: viewerPanY,
            viewerIsFitted: viewerIsFitted, authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition, animation: animation ?? .init()
        ),
        thumbnailPNG: thumbnailPNG, generatedEnvironmentEXR: nil
    )
}

@MainActor
@Test func sceneTreeMovementAllocatesMonotonicOrdinalsAndSortsByName() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-tree-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = SceneLibraryController(store: try SceneLibraryStore(directoryURL: root))
    let zeta = try controller.add(capture: sceneCapture(), name: "Zeta")
    let alpha = try controller.add(capture: sceneCapture(), name: "Alpha")
    let production = try controller.createProduction(name: "Producción", seasonSlug: "S01")
    let episode = try controller.createEpisode(in: production.id, name: "Episodio")
    let shot = try controller.createShot(in: episode.id, name: "Plano")

    try controller.moveScene(zeta.id, to: shot.id)
    try controller.moveScene(alpha.id, to: shot.id)
    try controller.moveScene(alpha.id, to: shot.id)
    var stored = try #require(controller.document.productions.first?.episodes.first?.shots.first)
    #expect(stored.scenes.map(\.ordinal) == [1, 2])
    #expect(controller.sortedScenes(stored.scenes.map(\.sceneID)).map(\.name) == ["Plano_001", "Plano_002"])
    #expect(throws: SceneLibraryError.self) {
        try controller.rename(zeta, to: "No permitido")
    }

    try controller.moveScene(zeta.id, to: nil)
    let freeScene = try #require(controller.scene(id: zeta.id))
    try controller.rename(freeScene, to: "Libre")
    try controller.moveScene(zeta.id, to: shot.id)
    try controller.renameShot(shot.id, to: "Plano B")
    stored = try #require(controller.document.productions.first?.episodes.first?.shots.first)
    #expect(stored.scenes.first(where: { $0.sceneID == zeta.id })?.ordinal == 3)
    #expect(stored.nextSceneOrdinal == 4)
    #expect(controller.scene(id: alpha.id)?.name == "Plano B_002")
    #expect(controller.scene(id: zeta.id)?.name == "Plano B_003")
    #expect(try SceneLibraryStore(directoryURL: root).load() == controller.document)
}

@MainActor
@Test func creatingSceneInsideShotIsOnePersistedDerivedPlacement() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-direct-shot-scene-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let production = try controller.createProduction(name: "Producción")
    let episode = try controller.createEpisode(in: production.id, name: "Episodio")
    let shot = try controller.createShot(in: episode.id, name: "PLANO_010")

    let created = try controller.add(capture: sceneCapture(), toShotID: shot.id)
    let stored = try store.load()
    let storedShot = try #require(stored.productions.first?.episodes.first?.shots.first)
    #expect(created.name == "PLANO_010_001")
    #expect(stored.unclassifiedSceneIDs.isEmpty)
    #expect(storedShot.scenes == [.init(sceneID: created.id, ordinal: 1)])
    #expect(storedShot.nextSceneOrdinal == 2)
}

@MainActor
@Test func episodeAndShotTreePresentationIsAlphabeticalWithoutRewritingStorage() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-tree-alphabetical-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let production = try controller.createProduction(name: "Producción")
    let zetaEpisode = try controller.createEpisode(in: production.id, name: "Zeta")
    _ = try controller.createEpisode(in: production.id, name: "Beta")
    _ = try controller.createEpisode(in: production.id, name: "Alpha")
    _ = try controller.createShot(in: zetaEpisode.id, name: "Plano 20")
    _ = try controller.createShot(in: zetaEpisode.id, name: "Plano 3")
    _ = try controller.createShot(in: zetaEpisode.id, name: "Plano 01")

    let storedEpisodeNames = try #require(
        controller.document.productions.first?.episodes.map(\.name)
    )
    let storedShotNames = try #require(
        controller.document.productions.first?.episodes.first?.shots.map(\.name)
    )
    #expect(storedEpisodeNames == ["Zeta", "Beta", "Alpha"])
    #expect(storedShotNames == ["Plano 20", "Plano 3", "Plano 01"])
    #expect(
        controller.sortedEpisodes(controller.document.productions[0].episodes).map(\.name)
            == ["Alpha", "Beta", "Zeta"]
    )
    #expect(
        controller.sortedShots(controller.document.productions[0].episodes[0].shots).map(\.name)
            == ["Plano 01", "Plano 3", "Plano 20"]
    )

    let reopened = SceneLibraryController(store: try SceneLibraryStore(directoryURL: root))
    #expect(reopened.document.productions[0].episodes.map(\.name) == storedEpisodeNames)
    #expect(reopened.document.productions[0].episodes[0].shots.map(\.name) == storedShotNames)
}

@MainActor
@Test func duplicatingManagedShotCopiesEverySceneAndMakesTheCopyFree() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-duplicate-shot-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let scenesRoot = root.appendingPathComponent("scenes")
    let environmentRoot = root.appendingPathComponent("environments")
    let productionRoot = root.appendingPathComponent("production")
    try FileManager.default.createDirectory(at: productionRoot, withIntermediateDirectories: true)
    let store = try SceneLibraryStore(
        directoryURL: scenesRoot, environmentLibraryRoot: environmentRoot
    )
    let controller = SceneLibraryController(store: store)
    let productionID = UUID().uuidString
    let episodeID = UUID().uuidString
    let shotID = UUID().uuidString
    let projection = ShotManagerProductionProjection(
        productionId: productionID, productionSlug: "PROD", seasonSlug: "S01",
        episodes: [.init(id: episodeID, order: 1, slug: "EP01", pathSegments: ["EP01"])],
        workstreams: [.init(name: "CG", folders: [
            .init(name: "renders", suffix: "_beauty"),
            .init(name: "comps", suffix: "_comp"),
        ])],
        shots: [.init(id: shotID, episodeId: episodeID, canonicalName: "SH010")]
    )
    let association = ShotManagerProductionAssociation(
        productionId: productionID, productionRootPath: productionRoot.path,
        productionSlug: "PROD", seasonSlug: "S01",
        destinations: [
            .init(
                role: "render", workstreamName: "CG", folderName: "renders",
                folderSuffix: "_beauty"
            ),
            .init(
                role: "comps", workstreamName: "CG", folderName: "comps",
                folderSuffix: "_comp"
            ),
        ]
    )
    let production = try controller.createAssociatedProduction(
        name: "PROD", association: association, projection: projection
    )
    let episode = try controller.createEpisode(in: production.id, name: "Episode")
    try controller.associateEpisode(episode.id, with: projection.episodes[0])
    let shot = try controller.createShot(in: episode.id, name: "Shot")
    try controller.associateShot(shot.id, with: projection.shots[0])
    let first = try controller.add(capture: sceneCapture(), toShotID: shot.id)
    let environmentData = Data([8, 6, 7, 5, 3, 0, 9])
    let secondCapture = try sceneCapture()
    let second = try controller.add(
        capture: .init(
            snapshot: secondCapture.snapshot,
            thumbnailPNG: Data([4, 5, 6]),
            generatedEnvironmentEXR: environmentData
        ),
        toShotID: shot.id
    )
    let sourceShot = try #require(
        controller.document.productions.first?.episodes.first?.shots.first
    )
    let sourceScenes = [
        try #require(controller.scene(id: first.id)),
        try #require(controller.scene(id: second.id)),
    ]

    let duplicate = try controller.duplicateShot(shot.id)

    #expect(duplicate.id != sourceShot.id)
    #expect(duplicate.name == "SH010 copia")
    #expect(duplicate.associationState == .free)
    #expect(duplicate.externalReference == nil)
    #expect(duplicate.nextSceneOrdinal == sourceShot.nextSceneOrdinal)
    #expect(duplicate.scenes.map(\.ordinal) == sourceShot.scenes.map(\.ordinal))
    #expect(Set(duplicate.scenes.map(\.sceneID)).isDisjoint(with: sourceShot.scenes.map(\.sceneID)))

    let duplicatedScenes = try duplicate.scenes.map { placement in
        try #require(controller.scene(id: placement.sceneID))
    }
    #expect(duplicatedScenes.map(\.name) == ["SH010 copia_001", "SH010 copia_002"])
    #expect(duplicatedScenes[0].snapshot == sourceScenes[0].snapshot)
    #expect(try Data(contentsOf: store.thumbnailURL(for: duplicatedScenes[0])) == Data([1, 2, 3]))
    #expect(try Data(contentsOf: store.thumbnailURL(for: duplicatedScenes[1])) == Data([4, 5, 6]))
    #expect(try store.autosaves(for: duplicatedScenes[0].id).count == 1)
    #expect(try store.autosaves(for: duplicatedScenes[1].id).count == 1)

    let sourceAsset = try #require(sourceScenes[1].snapshot.generatedEnvironment)
    let duplicateAsset = try #require(duplicatedScenes[1].snapshot.generatedEnvironment)
    #expect(duplicateAsset.fileName != sourceAsset.fileName)
    #expect(duplicateAsset.sha256 == sourceAsset.sha256)
    let copiedEnvironment = try #require(try EnvironmentAssetLibrary.asset(
        sha256: duplicateAsset.sha256,
        originalFileName: duplicateAsset.fileName,
        libraryRoot: environmentRoot
    ))
    #expect(try Data(contentsOf: copiedEnvironment.url) == environmentData)
    let sourceEnvironment = try #require(try EnvironmentAssetLibrary.asset(
        sha256: sourceAsset.sha256,
        originalFileName: sourceAsset.fileName,
        libraryRoot: environmentRoot
    ))
    #expect(
        try duplicatedScenes[1].snapshot.replacingGeneratedEnvironment(
            sourceAsset, absolutePath: sourceEnvironment.url.path
        ) == sourceScenes[1].snapshot
    )

    let persisted = try store.load()
    let persistedShots = try #require(persisted.productions.first?.episodes.first?.shots)
    #expect(persistedShots == [sourceShot, duplicate])
    #expect(controller.scene(id: first.id) == sourceScenes[0])
    #expect(controller.scene(id: second.id) == sourceScenes[1])
}

@MainActor
@Test func associatedRenderUsesPersistedValuesWithoutReadingProductionJSON() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-shot-manager-offline-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let libraryRoot = root.appendingPathComponent("library")
    let productionRoot = root.appendingPathComponent("production")
    try FileManager.default.createDirectory(at: productionRoot, withIntermediateDirectories: true)
    let productionID = UUID().uuidString
    let episodeID = UUID().uuidString
    let shotID = UUID().uuidString
    let projection = ShotManagerProductionProjection(
        productionId: productionID, productionSlug: "PROD", seasonSlug: "S01",
        episodes: [
            .init(
                id: episodeID, order: 7, slug: "EP07",
                pathSegments: ["Shows", "Season-A", "Episode-Seven"]
            ),
        ],
        workstreams: [
            .init(name: "CG", folders: [
                .init(name: "renders", suffix: "_beauty"),
                .init(name: "comps", suffix: "_comp"),
            ]),
        ],
        shots: [.init(id: shotID, episodeId: episodeID, canonicalName: "SH010")]
    )
    let association = ShotManagerProductionAssociation(
        productionId: productionID, productionRootPath: productionRoot.path,
        productionSlug: "PROD", seasonSlug: "S01",
        destinations: [
            .init(
                role: "render", workstreamName: "CG", folderName: "renders",
                folderSuffix: "_beauty"
            ),
            .init(
                role: "comps", workstreamName: "CG", folderName: "comps",
                folderSuffix: "_comp"
            ),
        ]
    )
    let controller = SceneLibraryController(store: try SceneLibraryStore(directoryURL: libraryRoot))
    let scene = try controller.add(capture: sceneCapture(), name: "Prueba")
    let production = try controller.createAssociatedProduction(
        name: "PROD", association: association, projection: projection
    )
    let episode = try controller.createEpisode(in: production.id, name: "EP")
    try controller.associateEpisode(episode.id, with: projection.episodes[0])
    #expect(controller.document.productions[0].episodes[0].name == "EP07")
    #expect(throws: SceneLibraryError.self) {
        try controller.renameEpisode(episode.id, to: "No permitido")
    }
    let shot = try controller.createShot(in: episode.id, name: "SH")
    try controller.moveScene(scene.id, to: shot.id)
    #expect(controller.scene(id: scene.id)?.name == "SH_001")
    try controller.associateShot(shot.id, with: projection.shots[0])
    #expect(controller.document.productions[0].episodes[0].shots[0].name == "SH010")
    #expect(controller.scene(id: scene.id)?.name == "SH010_001")
    #expect(throws: SceneLibraryError.self) {
        try controller.renameShot(shot.id, to: "No permitido")
    }

    let target = try #require(try controller.associatedRenderTarget(for: scene.id))
    #expect(target.outputBaseName == "SH010_beauty_001")
    #expect(target.directoryPath.hasSuffix("/Shows/Season-A/Episode-Seven/CG/renders"))
    #expect(FileManager.default.fileExists(atPath: target.directoryPath))
    #expect(!FileManager.default.fileExists(atPath: productionRoot.appendingPathComponent("production.json").path))

    let refreshedProjection = ShotManagerProductionProjection(
        productionId: productionID, productionSlug: "PROD", seasonSlug: "S02",
        episodes: [
            .init(
                id: episodeID, order: 42, slug: "EP-RENAMED",
                pathSegments: ["canonical", "episode-location"]
            ),
        ],
        workstreams: projection.workstreams,
        shots: projection.shots
    )
    let refreshedRead = ShotManagerDocumentRead(
        documentURL: productionRoot.appendingPathComponent("production.json"),
        rootURL: productionRoot,
        projection: refreshedProjection
    )
    let refreshedAssociation = try ShotManagerAssociationService.refreshedAssociation(
        association, from: refreshedRead
    )
    try controller.associateProduction(
        production.id, association: refreshedAssociation,
        projection: refreshedProjection, replacingProduction: false
    )
    let refreshedReference = try #require(
        controller.document.productions[0].episodes[0].externalReference
    )
    #expect(refreshedReference.episodeOrder == 42)
    #expect(refreshedReference.episodeSlug == "EP-RENAMED")
    #expect(refreshedReference.episodePathSegments == ["canonical", "episode-location"])
    let refreshedTarget = try #require(try controller.associatedRenderTarget(for: scene.id))
    #expect(refreshedTarget.directoryPath.hasSuffix("/canonical/episode-location/CG/renders"))

    try controller.makeShotFree(shot.id)
    try controller.renameShot(shot.id, to: "Manual")
    #expect(controller.scene(id: scene.id)?.name == "Manual_001")
}

@Test func productionAssociationPersistsRenderAndCompsDestinationsTogether() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-shot-manager-destinations-\(UUID().uuidString)")
    let productionID = UUID().uuidString
    let read = ShotManagerDocumentRead(
        documentURL: root.appendingPathComponent("production.json"), rootURL: root,
        projection: .init(
            productionId: productionID, productionSlug: "PROD", seasonSlug: "S01",
            episodes: [],
            workstreams: [
                .init(name: "CG", folders: [
                    .init(name: "renders", suffix: "_beauty"),
                    .init(name: "comps", suffix: "_comp"),
                ]),
            ],
            shots: []
        )
    )
    let options = ShotManagerAssociationService.destinationOptions(in: read.projection)
    let association = try ShotManagerAssociationService.makeAssociation(
        from: read, selections: [("render", options[0]), ("comps", options[1])]
    )

    #expect(association.destinations.map(\.role) == ["render", "comps"])
}

@MainActor
@Test func repeatedNewAssociationReconnectsExistingProductionWithoutDuplicate() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-shot-manager-reconnect-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let libraryRoot = root.appendingPathComponent("library")
    let oldProductionRoot = root.appendingPathComponent("old-root")
    let newProductionRoot = root.appendingPathComponent("new-root")
    try FileManager.default.createDirectory(
        at: oldProductionRoot, withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
        at: newProductionRoot, withIntermediateDirectories: true
    )
    let productionID = UUID().uuidString
    let episodeID = UUID().uuidString
    let shotID = UUID().uuidString
    let workstreams = [
        ShotManagerWorkstreamProjection(name: "CG", folders: [
            .init(name: "renders", suffix: "_beauty"),
            .init(name: "comps", suffix: "_comp"),
        ]),
    ]
    let originalProjection = ShotManagerProductionProjection(
        productionId: productionID, productionSlug: "PROD", seasonSlug: "S01",
        episodes: [
            .init(
                id: episodeID, order: 1, slug: "EP01",
                pathSegments: ["episodes", "EP01"]
            ),
        ],
        workstreams: workstreams,
        shots: [.init(id: shotID, episodeId: episodeID, canonicalName: "SH010")]
    )
    let originalRead = ShotManagerDocumentRead(
        documentURL: oldProductionRoot.appendingPathComponent("production.json"),
        rootURL: oldProductionRoot,
        projection: originalProjection
    )
    let options = ShotManagerAssociationService.destinationOptions(in: originalProjection)
    let originalAssociation = try ShotManagerAssociationService.makeAssociation(
        from: originalRead, selections: [("render", options[0]), ("comps", options[1])]
    )
    let controller = SceneLibraryController(
        store: try SceneLibraryStore(directoryURL: libraryRoot)
    )
    let production = try controller.createAssociatedProduction(
        name: "PROD", association: originalAssociation, projection: originalProjection
    )
    let episode = try controller.createEpisode(in: production.id, name: "Episode")
    try controller.associateEpisode(episode.id, with: originalProjection.episodes[0])
    let shot = try controller.createShot(in: episode.id, name: "Shot")
    try controller.associateShot(shot.id, with: originalProjection.shots[0])

    let refreshedProjection = ShotManagerProductionProjection(
        productionId: productionID, productionSlug: "PROD", seasonSlug: "S02",
        episodes: [
            .init(
                id: episodeID, order: 2, slug: "EP02",
                pathSegments: ["episodes", "EP02"]
            ),
        ],
        workstreams: workstreams,
        shots: [.init(id: shotID, episodeId: episodeID, canonicalName: "SH010_RENAMED")]
    )
    let refreshedRead = ShotManagerDocumentRead(
        documentURL: newProductionRoot.appendingPathComponent("production.json"),
        rootURL: newProductionRoot,
        projection: refreshedProjection
    )
    let matches = controller.productionsAssociated(with: productionID)
    let match = try #require(matches.first)
    #expect(matches.map(\.id) == [production.id])
    #expect(throws: SceneLibraryError.self) {
        try controller.createAssociatedProduction(
            name: "Duplicada", association: originalAssociation,
            projection: originalProjection
        )
    }

    let refreshedAssociation = try ShotManagerAssociationService.refreshedAssociation(
        try #require(match.association), from: refreshedRead
    )
    try controller.associateProduction(
        match.id, association: refreshedAssociation,
        projection: refreshedProjection, replacingProduction: false
    )

    let stored = try #require(controller.document.productions.first)
    let storedEpisode = try #require(stored.episodes.first)
    let storedShot = try #require(storedEpisode.shots.first)
    #expect(controller.document.productions.count == 1)
    #expect(stored.id == production.id)
    #expect(stored.association?.productionRootPath == newProductionRoot.path)
    #expect(storedEpisode.id == episode.id)
    #expect(storedEpisode.associationState == .associated)
    #expect(storedEpisode.externalReference?.episodePathSegments == ["episodes", "EP02"])
    #expect(storedShot.id == shot.id)
    #expect(storedShot.associationState == .associated)
    #expect(storedShot.externalReference?.canonicalName == "SH010_RENAMED")
}

@Test func productionProjectionReadsRequiredFieldsWithoutSchemaCoordination() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-shot-manager-projection-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let productionID = UUID().uuidString
    let episodeID = UUID().uuidString
    let unnamedEpisodeID = UUID().uuidString
    let shotID = UUID().uuidString
    let documentURL = root.appendingPathComponent("production.json")
    let document: [String: Any] = [
        "schemaVersion": 9_999,
        "producerOnly": ["ignored": true],
        "productionId": productionID,
        "productionSlug": "PROD",
        "seasonSlug": "S01",
        "episodes": [[
            "id": episodeID,
            "order": 7,
            "slug": "EP07",
            "pathSegments": ["productions", "season-one", "episode-seven"],
            "producerMetadata": "ignored",
        ], [
            "id": unnamedEpisodeID,
            "order": 8,
            "slug": "",
            "pathSegments": ["productions", "season-one", "episode-eight"],
        ]],
        "workstreams": [[
            "name": "CG",
            "folders": [["name": "renders", "suffix": "_beauty"]],
        ]],
        "shots": [[
            "id": shotID,
            "episodeId": episodeID,
            "canonicalName": "SH010",
        ]],
    ]
    try JSONSerialization.data(withJSONObject: document).write(to: documentURL)

    let read = try ShotManagerAssociationService.readProductionJSON(at: documentURL)

    #expect(read.projection.productionId == productionID)
    #expect(read.projection.episodes[1].slug == "")
    #expect(read.projection.episodes[0].pathSegments == [
        "productions", "season-one", "episode-seven",
    ])

    var withoutSchema = document
    withoutSchema.removeValue(forKey: "schemaVersion")
    try JSONSerialization.data(withJSONObject: withoutSchema).write(to: documentURL)
    #expect(
        try ShotManagerAssociationService.readProductionJSON(at: documentURL)
            .projection.episodes[0].pathSegments
        == ["productions", "season-one", "episode-seven"]
    )
}

@Test func productionProjectionRejectsMissingOrUnsafeEpisodePathSegments() throws {
    let productionID = UUID().uuidString
    let episodeID = UUID().uuidString
    let base: [String: Any] = [
        "productionId": productionID,
        "productionSlug": "PROD",
        "seasonSlug": "S01",
        "workstreams": [],
        "shots": [],
    ]
    let invalidPaths: [Any?] = [nil, [String](), ["safe", "..", "escape"]]
    for pathSegments in invalidPaths {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("screen-shot-manager-invalid-path-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var document = base
        var episode: [String: Any] = ["id": episodeID, "order": 1, "slug": "EP01"]
        if let pathSegments { episode["pathSegments"] = pathSegments }
        document["episodes"] = [episode]
        let url = root.appendingPathComponent("production.json")
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        #expect(throws: ShotManagerAssociationError.self) {
            try ShotManagerAssociationService.readProductionJSON(at: url)
        }
    }
}

@MainActor
@Test func treeInspectorEditsAndDeletesOnlyEmptyBranches() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-tree-inspector-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = SceneLibraryController(store: try SceneLibraryStore(directoryURL: root))
    let production = try controller.createProduction(name: "Producción", seasonSlug: "S01")
    let episode = try controller.createEpisode(in: production.id, name: "Episodio")
    let shot = try controller.createShot(in: episode.id, name: "Plano")

    try controller.renameProduction(production.id, to: "  Proyecto  ")
    try controller.setProductionSeason(production.id, to: "  S02  ")
    try controller.renameEpisode(episode.id, to: "  EP  " )
    try controller.renameShot(shot.id, to: "  SH010  ")
    #expect(controller.document.productions[0].name == "Proyecto")
    #expect(controller.document.productions[0].seasonSlug == "S02")
    #expect(controller.document.productions[0].episodes[0].name == "EP")
    #expect(controller.document.productions[0].episodes[0].shots[0].name == "SH010")
    #expect(throws: SceneLibraryError.self) { try controller.deleteEpisode(episode.id) }
    #expect(throws: SceneLibraryError.self) { try controller.deleteProduction(production.id) }

    try controller.deleteShot(shot.id)
    try controller.deleteEpisode(episode.id)
    try controller.deleteProduction(production.id)
    #expect(controller.document.productions.isEmpty)
}

@Test func sceneLibraryPersistsOnlyTheCurrentStrictContract() throws {
    #expect(SceneLibraryDocument.currentSchemaVersion == 32)
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scenes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    #expect(store.documentURL.lastPathComponent == "Scenes.v32.json")
    let id = UUID()
    let motion = try FusionTrackerPoseTrack(
        target: .device, anchorFrame: 3,
        frameRateNumerator: 24, frameRateDenominator: 1,
        samples: [
            .init(frame: 3, position: SIMD3(0, 0, 0), orientation: SIMD4(0, 0, 0, 1)),
            .init(frame: 4, position: SIMD3(0.1, 0, 0), orientation: SIMD4(0, 0, 0, 1)),
        ]
    )
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [],
            missingMedia: nil
        ),
        currentFrame: 3,
        viewerZoom: 1.25,
        viewerPanX: 12,
        viewerPanY: -8,
        viewerIsFitted: false,
        authoring: try sceneAuthoring(),
        fusionTrackerMotion: motion,
        trackingSceneMethod: .fusionTrackerClipboard
    )
    let scene = SavedScene(
        id: id,
        name: "Plano referencia",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: snapshot
    )
    let document = SceneLibraryDocument(scenes: [scene])
    try store.writeThumbnail(Data([1, 2, 3]), for: scene)
    try store.save(document)

    let loaded = try store.load()
    #expect(loaded == document)
    #expect(loaded.scenes.first?.snapshot.fusionTrackerMotion == motion)
    #expect(loaded.scenes.first?.snapshot.trackingSceneMethod == .fusionTrackerClipboard)
}

@MainActor
@Test func sceneRenameIsTrimmedAndPersistsAcrossControllerReload() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-rename-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let scene = try controller.add(
        capture: .init(
            snapshot: .init(
                source: .init(
                    kind: .syntheticPattern,
                    patternRawValue: SyntheticPattern.eyeChart.rawValue,
                    assets: [], missingMedia: nil
                ),
                currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
                viewerIsFitted: true, authoring: try sceneAuthoring(),
                trackingSceneMethod: .fusionComposition
            ),
            thumbnailPNG: Data([1, 2, 3]), generatedEnvironmentEXR: nil
        ),
        name: "Nombre anterior"
    )

    try controller.rename(scene, to: "  Nombre confirmado  ")
    #expect(controller.scene(id: scene.id)?.name == "Nombre confirmado")

    let reopened = SceneLibraryController(
        store: try SceneLibraryStore(directoryURL: root)
    )
    #expect(reopened.scene(id: scene.id)?.name == "Nombre confirmado")
    #expect(throws: SceneLibraryError.self) {
        try reopened.rename(scene, to: "   ")
    }
    #expect(reopened.scene(id: scene.id)?.name == "Nombre confirmado")
}

@MainActor
@Test func duplicatingScenePreservesExplicitThinLensOverride() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-duplicate-lens-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let base = try sceneAuthoring()
    let authoring = SceneAuthoringDocument(
        profiles: base.profiles,
        overrides: base.overrides + [.choice("lens-evaluation-model", "thin-lens")],
        modelOverrides: base.modelOverrides,
        context: base.context,
        environmentCalibration: base.environmentCalibration
    )
    let original = try controller.add(capture: .init(
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern,
                patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
            viewerIsFitted: true, authoring: authoring,
            trackingSceneMethod: .fusionComposition
        ),
        thumbnailPNG: Data([1, 2, 3]),
        generatedEnvironmentEXR: nil
    ))

    let duplicate = try controller.duplicate(original)

    #expect(duplicate.snapshot.authoring == original.snapshot.authoring)
    #expect(duplicate.snapshot.authoring.overrides.contains(
        SceneControlOverride.choice("lens-evaluation-model", "thin-lens")
    ))
}

@MainActor
@Test func savedSceneResolvesCurrentProfileDefaultsButKeepsItsExplicitOverrides() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-profile-resolution-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try GlobalLibraryStore(documentURL: root.appendingPathComponent("library.json"))
    var devices = try RustDeviceCatalog.builtIns()
    let covers = try RustCoverGlassCatalog.builtIns()
    let deviceIndex = try #require(devices.firstIndex {
        $0.maximumWhiteLuminance > $0.minimumWhiteLuminance
    })
    let selectedDevice = devices[deviceIndex]
    let original = try sceneAuthoring()
    let base = SceneAuthoringDocument(
        profiles: .init(
            deviceID: selectedDevice.id,
            coverGlassID: selectedDevice.defaultCoverGlassPresetID,
            captureID: original.profiles.captureID,
            lensID: original.profiles.lensID,
            environmentID: original.profiles.environmentID,
            deliveryID: original.profiles.deliveryID,
            recordingID: original.profiles.recordingID
        ),
        overrides: [], modelOverrides: original.modelOverrides,
        context: original.context, environmentCalibration: nil
    )
    let range = selectedDevice.maximumWhiteLuminance - selectedDevice.minimumWhiteLuminance
    let firstDefault = selectedDevice.minimumWhiteLuminance + range * 0.25
    devices[deviceIndex].whiteLevelNits = firstDefault
    var cameras = try CameraProfileDefinition.builtIns()
    var lenses = try LensProfileDefinition.builtIns()
    var environments = try EnvironmentProfileDefinition.builtIns()
    let cameraIndex = try #require(cameras.firstIndex { $0.id == base.profiles.captureID })
    let lensIndex = try #require(lenses.firstIndex { $0.id == base.profiles.lensID })
    let environmentIndex = try #require(environments.firstIndex {
        $0.id == base.profiles.environmentID
    })
    cameras[cameraIndex].gateWidthMillimeters = 31.2
    lenses[lensIndex].nominalFocalLengthMillimeters = 73
    environments[environmentIndex].environment.ambientRadianceACEScg = [12, 13, 14]
    try store.save(.init(
        devices: devices, coverGlasses: covers,
        cameras: cameras, lenses: lenses, environments: environments
    ))

    func scene(_ authoring: SceneAuthoringDocument) -> SavedScene {
        let id = UUID()
        return .init(
            id: id,
            name: "Perfil actual",
            thumbnailFileName: "\(id.uuidString.lowercased()).png",
            snapshot: .init(
                source: .init(
                    kind: .syntheticPattern,
                    patternRawValue: SyntheticPattern.eyeChart.rawValue,
                    assets: [], missingMedia: nil
                ),
                currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
                viewerIsFitted: true, authoring: authoring,
                trackingSceneMethod: .fusionComposition
            )
        )
    }

    let inheritedWorkspace = WorkspaceModel(globalLibraryStore: store)
    await inheritedWorkspace.openSavedScene(scene(base), undoManager: nil)
    #expect(scalarControl("white-luminance", in: inheritedWorkspace.testPresentation)
        == firstDefault)
    #expect(inheritedWorkspace.selectedCapturePresetID == base.profiles.captureID)
    #expect(inheritedWorkspace.selectedLensPresetID == base.profiles.lensID)
    #expect(inheritedWorkspace.physicalAuthoringState?.sceneLens.sensorWidthMillimeters == 31.2)
    #expect(inheritedWorkspace.physicalAuthoringState?.sceneLens.focalLengthMillimeters == 73)
    #expect(inheritedWorkspace.physicalAuthoringState?.environment.ambientRadianceACEScg
        == [12, 13, 14])
    #expect(try inheritedWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(where: { $0.controlID == "white-luminance" }) == false)
    let undoManager = UndoManager()
    inheritedWorkspace.handleTestIntent(
        .setScalar(controlID: "white-luminance", value: firstDefault),
        undoManager: undoManager
    )
    #expect(try inheritedWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(.scalar("white-luminance", firstDefault)))
    undoManager.undo()
    #expect(try inheritedWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(where: { $0.controlID == "white-luminance" }) == false)
    undoManager.redo()
    #expect(try inheritedWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(.scalar("white-luminance", firstDefault)))
    inheritedWorkspace.handleTestIntent(
        .reset(controlID: "white-luminance"), undoManager: nil
    )
    #expect(try inheritedWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(where: { $0.controlID == "white-luminance" }) == false)

    let authoredValue = selectedDevice.minimumWhiteLuminance + range * 0.5
    let overridden = SceneAuthoringDocument(
        profiles: base.profiles,
        overrides: [.scalar("white-luminance", authoredValue)],
        modelOverrides: base.modelOverrides,
        context: base.context,
        environmentCalibration: base.environmentCalibration
    )
    devices[deviceIndex].whiteLevelNits = selectedDevice.minimumWhiteLuminance + range * 0.75
    cameras[cameraIndex].gateWidthMillimeters = 30.4
    lenses[lensIndex].nominalFocalLengthMillimeters = 81
    environments[environmentIndex].environment.ambientRadianceACEScg = [20, 21, 22]
    try store.save(.init(
        devices: devices, coverGlasses: covers,
        cameras: cameras, lenses: lenses, environments: environments
    ))
    let overriddenWorkspace = WorkspaceModel(globalLibraryStore: store)
    await overriddenWorkspace.openSavedScene(scene(overridden), undoManager: nil)
    #expect(scalarControl("white-luminance", in: overriddenWorkspace.testPresentation)
        == authoredValue)
    #expect(overriddenWorkspace.physicalAuthoringState?.sceneLens.sensorWidthMillimeters == 30.4)
    #expect(overriddenWorkspace.physicalAuthoringState?.sceneLens.focalLengthMillimeters == 81)
    #expect(overriddenWorkspace.physicalAuthoringState?.environment.ambientRadianceACEScg
        == [20, 21, 22])
    #expect(try overriddenWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(.scalar("white-luminance", authoredValue)))
    overriddenWorkspace.handleTestIntent(.reset(controlID: "white-luminance"))
    #expect(scalarControl("white-luminance", in: overriddenWorkspace.testPresentation)
        == devices[deviceIndex].whiteLevelNits)
    #expect(try overriddenWorkspace.captureSavedScene().snapshot.authoring.overrides
        .contains(where: { $0.controlID == "white-luminance" }) == false)
}

@MainActor
@Test func unavailableReferenceOpensSceneWithoutTheReferenceAndWarns() async throws {
    let workspace = WorkspaceModel()
    let baseAuthoring = try sceneAuthoring()

    let invalidReference = FileManager.default.temporaryDirectory
        .appendingPathComponent("unreadable-reference-\(UUID().uuidString).mov")
    try Data("not a movie".utf8).write(to: invalidReference)
    defer { try? FileManager.default.removeItem(at: invalidReference) }

    let context = baseAuthoring.context
    let invalidAuthoring = SceneAuthoringDocument(
        profiles: baseAuthoring.profiles,
        overrides: baseAuthoring.overrides,
        modelOverrides: baseAuthoring.modelOverrides,
        context: .init(
            sourceInputTransformID: context.sourceInputTransformID,
            sourceAlphaMode: context.sourceAlphaMode,
            sourceColorModel: context.sourceColorModel,
            sourceYUVMatrix: context.sourceYUVMatrix,
            sourceSignalRange: context.sourceSignalRange,
            sourcePlacementID: context.sourcePlacementID,
            previewOutputTransformID: context.previewOutputTransformID,
            previewPhaseID: context.previewPhaseID,
            referencePlateID: context.referencePlateID,
            environmentResource: context.environmentResource,
            referenceResource: .init(
                kind: .imageOrVideo,
                fileName: invalidReference.lastPathComponent,
                absolutePath: invalidReference.path,
                inputTransformID: "srgb-encoded-rec709",
                alphaMode: StudioAlphaMode.ignore.rawValue,
                signalColorModel: StudioSignalColorModel.rgb.rawValue,
                signalMatrix: StudioSignalMatrix.bt709.rawValue,
                signalRange: StudioSignalRange.full.rawValue,
                placementID: "fit",
                corners: [
                    .init(x: 0, y: 0), .init(x: 1, y: 0),
                    .init(x: 1, y: 1), .init(x: 0, y: 1),
                ]
            )
        ),
        environmentCalibration: baseAuthoring.environmentCalibration
    )
    let incomingID = UUID()
    let incoming = SavedScene(
        id: incomingID,
        name: "No debe publicarse",
        thumbnailFileName: "\(incomingID.uuidString.lowercased()).png",
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern,
                patternRawValue: SyntheticPattern.animatedCheckerboard.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: 7,
            viewerZoom: 2,
            viewerPanX: 40,
            viewerPanY: -30,
            viewerIsFitted: false,
            authoring: invalidAuthoring,
            trackingSceneMethod: .fusionComposition
        )
    )

    await workspace.openSavedScene(incoming, undoManager: nil)

    let opened = try workspace.captureSavedScene().snapshot
    #expect(workspace.errorMessage?.contains("Referencia descartada") == true)
    #expect(opened.source.patternRawValue == SyntheticPattern.animatedCheckerboard.rawValue)
    #expect(opened.authoring.context.referenceResource.kind == .none)
    #expect(opened.authoring.context.referenceResource.absolutePath == nil)
    #expect(opened.authoring.profiles == incoming.snapshot.authoring.profiles)
}

@MainActor
@Test func missingExternalResourcesOpenAsCleanNewSceneInputs() async throws {
    let base = try sceneAuthoring()
    let missingRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("missing-scene-resources-\(UUID().uuidString)")
    let sourcePath = missingRoot.appendingPathComponent("source.mov").path
    let referencePath = missingRoot.appendingPathComponent("reference.mov").path
    let environmentPath = missingRoot.appendingPathComponent("environment.exr").path
    let authoring = SceneAuthoringDocument(
        profiles: base.profiles,
        overrides: [.choice("environment-source", "environment-image")],
        modelOverrides: base.modelOverrides,
        context: .init(
            sourceInputTransformID: base.context.sourceInputTransformID,
            sourceAlphaMode: base.context.sourceAlphaMode,
            sourceColorModel: base.context.sourceColorModel,
            sourceYUVMatrix: base.context.sourceYUVMatrix,
            sourceSignalRange: base.context.sourceSignalRange,
            sourcePlacementID: base.context.sourcePlacementID,
            previewOutputTransformID: base.context.previewOutputTransformID,
            previewPhaseID: base.context.previewPhaseID,
            referencePlateID: base.context.referencePlateID,
            environmentResource: .init(
                kind: .image,
                fileName: "environment.exr",
                absolutePath: environmentPath,
                inputTransformID: "acescg-linear"
            ),
            referenceResource: .init(
                kind: .imageOrVideo,
                fileName: "reference.mov",
                absolutePath: referencePath,
                inputTransformID: "srgb-encoded-rec709",
                alphaMode: StudioAlphaMode.ignore.rawValue,
                signalColorModel: StudioSignalColorModel.rgb.rawValue,
                signalMatrix: StudioSignalMatrix.bt709.rawValue,
                signalRange: StudioSignalRange.full.rawValue,
                placementID: "fit",
                corners: [
                    .init(x: 0, y: 0), .init(x: 1, y: 0),
                    .init(x: 1, y: 1), .init(x: 0, y: 1),
                ]
            )
        ),
        environmentCalibration: try .init(
            inputTransformID: "acescg-linear",
            sourceUnitRadianceCandelasPerSquareMeter: 1,
            exposureEV: 0
        )
    )
    let id = UUID()
    let scene = SavedScene(
        id: id,
        name: "Recursos ausentes",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: .init(
            source: .init(
                kind: .externalMedia,
                patternRawValue: nil,
                assets: [.init(absolutePath: sourcePath)],
                missingMedia: .init(
                    originalName: "source.mov", width: 1920, height: 1080,
                    frameRateNumerator: 24, frameRateDenominator: 1,
                    frameCount: 100, durationNumerator: 100, durationDenominator: 24
                )
            ),
            currentFrame: 12,
            viewerZoom: 1,
            viewerPanX: 0,
            viewerPanY: 0,
            viewerIsFitted: true,
            authoring: authoring,
            trackingSceneMethod: .fusionComposition
        )
    )
    let workspace = WorkspaceModel()
    workspace.togglePreviewTransformationsLock()
    #expect(!workspace.previewTransformationsLocked)

    await workspace.openSavedScene(scene, undoManager: nil)

    #expect(workspace.previewTransformationsLocked)
    let opened = try workspace.captureSavedScene().snapshot
    #expect(workspace.errorMessage?.contains("Fuente descartada") == true)
    #expect(workspace.errorMessage?.contains("Referencia descartada") == true)
    #expect(workspace.errorMessage?.contains("HDRI descartado") == true)
    #expect(opened.source.kind == .syntheticPattern)
    #expect(opened.source.patternRawValue == SyntheticPattern.animatedCheckerboard.rawValue)
    #expect(opened.source.assets.isEmpty)
    #expect(opened.authoring.context.referenceResource.kind == .none)
    #expect(opened.authoring.context.environmentResource.kind == .procedural)
    #expect(opened.authoring.overrides.contains(where: {
        $0.controlID == "environment-source"
    }) == false)
}

@MainActor
@Test func structurallyInvalidSceneOpenLeavesActiveSceneUnchanged() async throws {
    let workspace = WorkspaceModel()
    let base = try sceneAuthoring()
    func scene(_ authoring: SceneAuthoringDocument, pattern: SyntheticPattern) -> SavedScene {
        let id = UUID()
        return .init(
            id: id,
            name: "Escena \(id)",
            thumbnailFileName: "\(id.uuidString.lowercased()).png",
            snapshot: .init(
                source: .init(
                    kind: .syntheticPattern,
                    patternRawValue: pattern.rawValue,
                    assets: [], missingMedia: nil
                ),
                currentFrame: 0,
                viewerZoom: 1,
                viewerPanX: 0,
                viewerPanY: 0,
                viewerIsFitted: true,
                authoring: authoring,
                trackingSceneMethod: .fusionComposition
            )
        )
    }
    await workspace.openSavedScene(scene(base, pattern: .eyeChart), undoManager: nil)
    let before = try workspace.captureSavedScene().snapshot
    let invalid = SceneAuthoringDocument(
        profiles: .init(
            deviceID: "missing-device",
            coverGlassID: base.profiles.coverGlassID,
            captureID: base.profiles.captureID,
            lensID: base.profiles.lensID,
            environmentID: base.profiles.environmentID,
            deliveryID: base.profiles.deliveryID,
            recordingID: base.profiles.recordingID
        ),
        overrides: base.overrides,
        modelOverrides: base.modelOverrides,
        context: base.context,
        environmentCalibration: base.environmentCalibration
    )

    await workspace.openSavedScene(
        scene(invalid, pattern: .animatedCheckerboard), undoManager: nil
    )

    #expect(workspace.errorMessage?.contains("missing-device") == true)
    #expect(try workspace.captureSavedScene().snapshot == before)
}

@MainActor
@Test func openingScenePublishesItsInitialResolvedViewerFrame() async throws {
    let workspace = WorkspaceModel()
    let id = UUID()
    let saved = SavedScene(
        id: id,
        name: "Publicación inicial",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern,
                patternRawValue: SyntheticPattern.animatedCheckerboard.rawValue,
                assets: [],
                missingMedia: nil
            ),
            currentFrame: 11,
            viewerZoom: 1,
            viewerPanX: 0,
            viewerPanY: 0,
            viewerIsFitted: true,
            authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition
        )
    )

    await workspace.openSavedScene(saved, undoManager: nil)

    #expect(workspace.errorMessage == nil)
    #expect(workspace.metalFrame != nil)
    #expect(workspace.hasPublishedResolvedSceneFrame)
}

@MainActor
@Test func autosaveSurvivesSceneDeletionAndRestoresAsANewScene() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-autosave-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = SceneLibraryController(store: try SceneLibraryStore(directoryURL: root))
    let capture = SavedSceneCapture(
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern, patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
            viewerIsFitted: true,
            authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition
        ),
        thumbnailPNG: Data([1, 2, 3]), generatedEnvironmentEXR: nil
    )
    let scene = try controller.add(capture: capture)
    #expect(try controller.autosaves(for: controller.autosaveHistoryTarget(for: scene)).count == 1)

    try controller.delete(scene)
    let target = try #require(controller.deletedAutosaveHistoryTargets().first {
        $0.sceneID == scene.id
    })
    let revision = try #require(try controller.autosaves(for: target).first)
    let restored = try controller.restoreAutosave(revision)

    #expect(restored.id != scene.id)
    #expect(restored.snapshot == scene.snapshot)
    #expect(controller.document.scenes.contains(where: { $0.id == restored.id }))
}

@MainActor
@Test func autosaveHistoryIgnoresViewerFrameAndThumbnailButPersistsCurrentState() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-autosave-viewer-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let animation = SceneAnimationDocument()
    let scene = try controller.add(capture: autosaveCapture(animation: animation))
    let updated = try autosaveCapture(
        currentFrame: 17, viewerZoom: 2.5, viewerPanX: -31, viewerPanY: 19,
        viewerIsFitted: false, thumbnailPNG: Data([9, 8, 7]), animation: animation
    )

    try controller.update(scene, capture: updated)

    let current = try #require(controller.scene(id: scene.id))
    #expect(current.snapshot == updated.snapshot)
    #expect(try Data(contentsOf: store.thumbnailURL(for: current)) == Data([9, 8, 7]))
    #expect(try store.autosaves(for: scene.id).count == 1)
}

@MainActor
@Test func autosaveHistoryKeepsNewestThreeDistinctStatesAndNewestOccurrence() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-autosave-retention-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let animation = SceneAnimationDocument()
    let scene = try controller.add(capture: autosaveCapture(animation: animation))

    for duration in [10, 20, 30, 10] {
        try controller.update(
            scene, capture: autosaveCapture(durationFrames: duration, animation: animation)
        )
    }

    let revisions = try store.autosaves(for: scene.id)
    #expect(revisions.map(\.snapshot.durationFrames) == [10, 30, 20])
    #expect(Set(revisions.map(\.id)).count == 3)
    let files = try FileManager.default.contentsOfDirectory(
        at: store.autosaveDirectory(for: scene.id),
        includingPropertiesForKeys: nil
    )
    #expect(files.count == 6)
}

@Test func sceneLibraryPreservesMissingMediaTimingAndInterpretationContext() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scenes-missing-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let id = UUID()
    let missing = SavedMissingMediaDescriptor(
        originalName: "plate.mov",
        width: 4096,
        height: 2160,
        frameRateNumerator: 24_000,
        frameRateDenominator: 1_001,
        frameCount: 240,
        durationNumerator: 10_010,
        durationDenominator: 1_000
    )
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .externalMedia,
            patternRawValue: nil,
            assets: [.init(absolutePath: "/Volumes/plates/plate.mov")],
            missingMedia: missing
        ),
        currentFrame: 73,
        viewerZoom: 2,
        viewerPanX: -41,
        viewerPanY: 19,
        viewerIsFitted: false,
        authoring: try sceneAuthoring(),
        trackingSceneMethod: .fusionComposition
    )
    let scene = SavedScene(
        id: id,
        name: "Plano sin media",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: snapshot
    )
    try store.writeThumbnail(Data([1]), for: scene)
    try store.save(.init(scenes: [scene]))

    let restored = try #require(try store.load().scenes.first)
    #expect(restored.snapshot.source.missingMedia == missing)
    #expect(try restored.snapshot.source.missingMedia?.exactFrameRate.framesPerSecond == 24_000.0 / 1_001.0)
    #expect(restored.snapshot.source.missingMedia?.durationNumerator == 10_010)
    #expect(restored.snapshot.source.missingMedia?.durationDenominator == 1_000)
    #expect(restored.snapshot.currentFrame == 73)
}

@Test func sceneLibraryRejectsOldAndUnknownContractsWithoutMutatingThem() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scenes-reject-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let old = Data("{\"schemaVersion\":0,\"scenes\":[]}".utf8)
    try old.write(to: store.documentURL)
    #expect(throws: SceneLibraryError.self) { try store.load() }
    #expect(try Data(contentsOf: store.documentURL) == old)

    let unknown = Data("{\"schemaVersion\":1,\"scenes\":[],\"fallback\":true}".utf8)
    try unknown.write(to: store.documentURL)
    #expect(throws: SceneLibraryError.self) { try store.load() }
    #expect(try Data(contentsOf: store.documentURL) == unknown)
}

@Test func sceneLibraryRejectsUnknownNestedAuthoringInsteadOfIgnoringIt() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scenes-nested-reject-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let id = UUID()
    let scene = SavedScene(
        id: id, name: "Estricto", thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: .init(
            source: .init(
                kind: .syntheticPattern,
                patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
            viewerIsFitted: true, authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition
        )
    )
    var rootObject = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SceneLibraryDocument(scenes: [scene])
        )) as? [String: Any]
    )
    var scenes = try #require(rootObject["scenes"] as? [[String: Any]])
    var snapshot = try #require(scenes[0]["snapshot"] as? [String: Any])
    var authoring = try #require(snapshot["authoring"] as? [String: Any])
    authoring["selection"] = ["legacyDenseSnapshot": true]
    snapshot["authoring"] = authoring
    scenes[0]["snapshot"] = snapshot
    rootObject["scenes"] = scenes
    let bytes = try JSONSerialization.data(withJSONObject: rootObject)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try bytes.write(to: store.documentURL)

    #expect(throws: SceneLibraryError.self) { try store.load() }
    #expect(try Data(contentsOf: store.documentURL) == bytes)
}

@Test func sceneLibraryOwnsImported3DAuthoringAfterTheImporterFileDisappears() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scenes-tracking-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("solve.comp")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("temporary importer input".utf8).write(to: source)
    let store = try SceneLibraryStore(
        directoryURL: root.appendingPathComponent("scenes")
    )
    let id = UUID()
    let authoredScene = TrackingScene(
        cameras: [.init(
            id: "/Camera01", label: "Camera01",
            frameRateNumerator: 24, frameRateDenominator: 1,
            focalLengthMillimeters: 35,
            gateWidthMillimeters: 36, gateHeightMillimeters: 20.25,
            plateWidth: 1920, plateHeight: 1080,
            distortion: .pinhole,
            samples: [
                .init(
                    frame: 0, sourcePosition: .init(0, 0, 1),
                    orientation: .init(0, 0, 0, 1)
                ),
                .init(
                    frame: 1, sourcePosition: .init(0.1, 0, 1),
                    orientation: .init(0, 0, 0, 1)
                ),
            ]
        )],
        pointGroups: [.init(
            id: "/Camera01Trackers", label: "Camera01Trackers",
            points: [.init(id: "point-1", label: "Point 1", sourcePosition: .zero)]
        )],
        meshes: [.init(
            id: "/Plane01", label: "Plane01",
            sourceVertices: [
                .init(-1, -1, 0), .init(1, -1, 0),
                .init(1, 1, 0), .init(-1, 1, 0),
            ],
            faceVertexCounts: [4], faceVertexIndices: [0, 1, 2, 3]
        )]
    )
    let tracking = SavedTrackingScene(
        scene: authoredScene,
        cameraID: "/Camera01", pointGroupID: "/Camera01Trackers",
        visibleMeshIDs: ["/Plane01"], pointsVisible: true,
        geometryVisible: false, cameraEnabled: true,
        calibration: .init(
            unitValue: 1,
            unit: "m",
            metersPerSourceUnit: 0.01
        )
    )
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
        viewerIsFitted: true,
        authoring: try sceneAuthoring(),
        tracking: tracking,
        trackingSceneMethod: .fusionComposition
    )
    let scene = SavedScene(
        id: id, name: "Plano con solve",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: snapshot
    )
    try store.writeThumbnail(Data([1]), for: scene)
    try store.save(.init(scenes: [scene]))
    try FileManager.default.removeItem(at: source)

    let restored = try #require(try store.load().scenes.first)
    #expect(restored.snapshot.tracking == tracking)
    #expect(restored.snapshot.tracking?.scene.cameras.first?.samples.count == 2)
}

@MainActor
@Test func standardizingSceneSolutionTargetsOneStoredSceneAndIsOneUndoableShelfMutation() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-remove-tracking-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try SceneLibraryStore(directoryURL: root)
    let controller = SceneLibraryController(store: store)
    let trackingScene = TrackingScene(
        cameras: [.init(
            id: "/Camera01", label: "Camera01",
            frameRateNumerator: 24, frameRateDenominator: 1,
            focalLengthMillimeters: 35,
            gateWidthMillimeters: 36, gateHeightMillimeters: 20.25,
            plateWidth: 1920, plateHeight: 1080,
            distortion: .pinhole,
            samples: [.init(
                frame: 7, sourcePosition: .init(1, 2, 3),
                orientation: .init(0, 0, 0, 1)
            )]
        )],
        pointGroups: [.init(
            id: "/Trackers", label: "Trackers",
            points: [.init(id: "point-1", label: "Point 1", sourcePosition: .zero)]
        )],
        meshes: []
    )
    let tracking = SavedTrackingScene(
        scene: trackingScene, cameraID: "/Camera01", pointGroupID: "/Trackers",
        visibleMeshIDs: [], pointsVisible: true, geometryVisible: false,
        cameraEnabled: true,
        calibration: .init(unitValue: 1, unit: "m", metersPerSourceUnit: 0.01)
    )
    let motion = try FusionTrackerPoseTrack(
        target: .camera, anchorFrame: 7,
        frameRateNumerator: 24, frameRateDenominator: 1,
        samples: [
            .init(
                frame: 7, position: SIMD3(1, 2, 3),
                orientation: SIMD4(0, 0, 0, 1)
            ),
        ]
    )
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 7, viewerZoom: 1.75, viewerPanX: 12, viewerPanY: -4,
        viewerIsFitted: false,
        authoring: try sceneAuthoring(overrides: [
            .choice("geometry-mode", "free"),
            .scalar("camera-position-z-meters", 3),
            .scalar("screen-position-z-meters", 7),
            .scalar("white-luminance", 120),
        ]),
        tracking: tracking,
        fusionTrackerMotion: motion,
        trackingSceneMethod: .fusionComposition
    )
    let scene = try controller.add(capture: .init(
        snapshot: snapshot, thumbnailPNG: Data([4, 5, 6]),
        generatedEnvironmentEXR: nil
    ))
    let undo = UndoManager()
    let standardized = SavedSceneSnapshot(
        source: snapshot.source,
        currentFrame: snapshot.currentFrame,
        viewerZoom: snapshot.viewerZoom,
        viewerPanX: snapshot.viewerPanX,
        viewerPanY: snapshot.viewerPanY,
        viewerIsFitted: snapshot.viewerIsFitted,
        authoring: try sceneAuthoring(overrides: [
            .choice("geometry-mode", "free"),
            .scalar("camera-position-x-meters", 1),
            .scalar("camera-position-y-meters", 2),
            .scalar("camera-position-z-meters", 3),
            .scalar("screen-position-z-meters", 7),
            .scalar("focal-length-millimeters", 35),
            .scalar("white-luminance", 120),
        ]),
        trackingSceneMethod: .fusionComposition
    )

    let updated = try controller.removeSceneSolution(
        scene, standardizedSnapshot: standardized, undoManager: undo
    )

    #expect(updated.snapshot == standardized)
    #expect(updated.snapshot.tracking == nil)
    #expect(updated.snapshot.fusionTrackerMotion == nil)
    #expect(!updated.snapshot.hasSceneSolution)
    #expect(updated.snapshot.authoring.overrides.contains(.scalar("camera-position-z-meters", 3)))
    #expect(updated.snapshot.authoring.overrides.contains(.scalar("screen-position-z-meters", 7)))
    #expect(updated.snapshot.authoring.overrides.contains(.scalar("focal-length-millimeters", 35)))
    #expect(updated.id == scene.id)
    #expect(updated.name == scene.name)
    #expect(undo.canUndo)
    undo.undo()
    #expect(controller.scene(id: scene.id)?.snapshot == snapshot)
    #expect(undo.canRedo)
    undo.redo()
    #expect(controller.scene(id: scene.id)?.snapshot == standardized)
    #expect(try Data(contentsOf: store.thumbnailURL(for: updated)) == Data([4, 5, 6]))
}

@Test func sceneSolutionStateCoversEveryCalculated3DMethod() throws {
    let base = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
        viewerIsFitted: true,
        authoring: try sceneAuthoring(),
        trackingSceneMethod: .fusionComposition
    )
    #expect(!base.hasSceneSolution)

    let deviceCorners = SavedSceneSnapshot(
        source: base.source, currentFrame: 0, viewerZoom: 1,
        viewerPanX: 0, viewerPanY: 0, viewerIsFitted: true,
        authoring: base.authoring, trackingSceneMethod: .deviceCorners
    )
    #expect(deviceCorners.hasSceneSolution)

    let fusionTracker = SavedSceneSnapshot(
        source: base.source, currentFrame: 0, viewerZoom: 1,
        viewerPanX: 0, viewerPanY: 0, viewerIsFitted: true,
        authoring: base.authoring,
        fusionTrackerMotion: try FusionTrackerPoseTrack(
            target: .device, anchorFrame: 0,
            frameRateNumerator: 24, frameRateDenominator: 1,
            samples: [.init(
                frame: 0, position: .zero,
                orientation: SIMD4(0, 0, 0, 1)
            )]
        ),
        trackingSceneMethod: .fusionTrackerClipboard
    )
    #expect(fusionTracker.hasSceneSolution)
}

@MainActor
@Test func standardizingDeviceCornersBakesTheResolvedFrameAndEnablesManualAnimation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-standardization-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let libraryStore = try GlobalLibraryStore(
        documentURL: root.appendingPathComponent("GlobalLibrary.v17.json")
    )
    let referenceURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("screen-desktop/assets/editorial-text-reference.png")
    let reference = PhysicalSettingsExchange.ReferenceResource(
        kind: .imageOrVideo,
        fileName: referenceURL.lastPathComponent,
        absolutePath: referenceURL.path,
        inputTransformID: "srgb-encoded-rec709",
        alphaMode: StudioAlphaMode.ignore.rawValue,
        signalColorModel: StudioSignalColorModel.rgb.rawValue,
        signalMatrix: StudioSignalMatrix.bt709.rawValue,
        signalRange: StudioSignalRange.full.rawValue,
        placementID: "fit",
        corners: [
            .init(x: 100, y: 100), .init(x: 1820, y: 100),
            .init(x: 1820, y: 980), .init(x: 100, y: 980),
        ]
    )
    let id = UUID()
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 0, viewerZoom: 1.4, viewerPanX: 3, viewerPanY: -2,
        viewerIsFitted: false,
        authoring: try sceneAuthoring(
            referenceResource: reference,
            referencePlateID: "video-reference",
            overrides: [.scalar("white-luminance", 120)]
        ),
        trackingSceneMethod: .deviceCorners,
        animation: .init(transformTracks: [
            .init(trackID: .cameraGeometry, keyframes: [.init(
                timeNumerator: 0, timeDenominator: 1,
                position: [0, 0, 1], quaternion: [0, 0, 0, 1]
            )]),
            .init(trackID: .deviceGeometry, keyframes: [.init(
                timeNumerator: 0, timeDenominator: 1,
                position: [0, 0, 0], quaternion: [0, 0, 0, 1]
            )]),
        ])
    )
    let scene = SavedScene(
        id: id, name: "Device corners",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: snapshot
    )
    let workspace = WorkspaceModel(globalLibraryStore: libraryStore)

    let standardized = try await workspace.standardizedSceneSolutionSnapshot(scene)
    let overrideIDs = Set(standardized.authoring.overrides.map(\.controlID))

    #expect(!standardized.hasSceneSolution)
    #expect(standardized.trackingSceneMethod == .fusionComposition)
    #expect(standardized.currentFrame == 0)
    #expect(standardized.animation.transformTracks.isEmpty)
    #expect(overrideIDs.contains("geometry-mode"))
    #expect(overrideIDs.contains("focal-length-millimeters"))
    #expect(overrideIDs.contains("camera-position-x-meters"))
    #expect(overrideIDs.contains("camera-rotation-z-degrees"))
    #expect(overrideIDs.contains("screen-position-x-meters"))
    #expect(overrideIDs.contains("screen-rotation-z-degrees"))
    #expect(standardized.authoring.overrides.contains(.scalar("white-luminance", 120)))
    #expect(standardized.authoring.context.referenceResource == reference)
}

@MainActor
@Test func unresolvableSceneSolutionCanUseOnlyNewSceneGeometryDefaults() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-solution-default-geometry-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = WorkspaceModel(globalLibraryStore: try GlobalLibraryStore(
        documentURL: root.appendingPathComponent("GlobalLibrary.v17.json")
    ))
    let reference = PhysicalSettingsExchange.ReferenceResource(
        kind: .imageOrVideo,
        fileName: "reference.mov",
        absolutePath: "/tmp/reference.mov",
        inputTransformID: "srgb-encoded-rec709",
        alphaMode: StudioAlphaMode.ignore.rawValue,
        signalColorModel: StudioSignalColorModel.rgb.rawValue,
        signalMatrix: StudioSignalMatrix.bt709.rawValue,
        signalRange: StudioSignalRange.full.rawValue,
        placementID: "fit",
        corners: [
            .init(x: 10, y: 20), .init(x: 30, y: 20),
            .init(x: 30, y: 40), .init(x: 10, y: 40),
        ]
    )
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 12,
        viewerZoom: 1.25,
        viewerPanX: 4,
        viewerPanY: -3,
        viewerIsFitted: false,
        authoring: try sceneAuthoring(
            referenceResource: reference,
            referencePlateID: "video-reference",
            overrides: [
                .choice("geometry-mode", "free"),
                .scalar("camera-position-z-meters", 9),
                .scalar("screen-position-x-meters", 3),
                .scalar("focal-length-millimeters", 85),
                .scalar("white-luminance", 120),
            ]
        ),
        trackingSceneMethod: .deviceCorners,
        animation: .init(transformTracks: [
            .init(trackID: .cameraGeometry, keyframes: [.init(
                timeNumerator: 0, timeDenominator: 1,
                position: [0, 0, 1], quaternion: [0, 0, 0, 1]
            )]),
            .init(trackID: .deviceGeometry, keyframes: [.init(
                timeNumerator: 0, timeDenominator: 1,
                position: [0, 0, 0], quaternion: [0, 0, 0, 1]
            )]),
        ])
    )
    let id = UUID()
    let scene = SavedScene(
        id: id,
        name: "Solución no resoluble",
        thumbnailFileName: "\(id.uuidString.lowercased()).png",
        snapshot: snapshot
    )

    let recovered = try workspace.sceneSolutionSnapshotUsingDefaultGeometry(scene)
    let overrideIDs = Set(recovered.authoring.overrides.map(\.controlID))

    #expect(!recovered.hasSceneSolution)
    #expect(recovered.trackingSceneMethod == .fusionComposition)
    #expect(recovered.animation.transformTracks.isEmpty)
    #expect(!overrideIDs.contains("geometry-mode"))
    #expect(!overrideIDs.contains("camera-position-z-meters"))
    #expect(!overrideIDs.contains("screen-position-x-meters"))
    #expect(recovered.authoring.overrides.contains(.scalar("focal-length-millimeters", 85)))
    #expect(recovered.authoring.overrides.contains(.scalar("white-luminance", 120)))
    #expect(recovered.authoring.profiles == snapshot.authoring.profiles)
    #expect(recovered.authoring.context.referenceResource == reference)
    #expect(recovered.animation.scalarTracks == snapshot.animation.scalarTracks)
    #expect(recovered.currentFrame == snapshot.currentFrame)
    #expect(recovered.viewerZoom == snapshot.viewerZoom)
}

@Test func sourceAssetsPreserveTheirAuthoredAbsolutePath() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-source-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("plate.png")
    try Data([9, 8, 7, 6]).write(to: source)
    let managed = try SourceAssetLibrary.importAsset(from: source)
    #expect(managed.url == source)
    #expect(managed.originalFileName == "plate.png")
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("managed").path))
}

@MainActor
@Test func generatedEnvironmentIsOwnedOverwrittenAndDuplicatedWithItsScene() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-environment-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let environmentRoot = root.appendingPathComponent("assets")
    let store = try SceneLibraryStore(
        directoryURL: root.appendingPathComponent("scenes"),
        environmentLibraryRoot: environmentRoot
    )
    let controller = SceneLibraryController(store: store)
    let snapshot = SavedSceneSnapshot(
        source: .init(
            kind: .syntheticPattern,
            patternRawValue: SyntheticPattern.eyeChart.rawValue,
            assets: [], missingMedia: nil
        ),
        currentFrame: 0, viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
        viewerIsFitted: true, authoring: try sceneAuthoring(),
        trackingSceneMethod: .fusionComposition
    )
    let originalData = Data([1, 2, 3, 4])
    let scene = try controller.add(capture: .init(
        snapshot: snapshot, thumbnailPNG: Data([9]),
        generatedEnvironmentEXR: originalData
    ))
    let originalAsset = try #require(scene.snapshot.generatedEnvironment)
    let originalManaged = try EnvironmentAssetLibrary.asset(
        sha256: originalAsset.sha256, originalFileName: originalAsset.fileName,
        libraryRoot: environmentRoot
    )
    let originalURL = try #require(originalManaged).url

    let replacement = Data([5, 6, 7, 8])
    let replaced = try controller.replaceGeneratedEnvironment(
        sceneID: scene.id, data: replacement
    )
    #expect(replaced.url == originalURL)
    #expect(try Data(contentsOf: originalURL) == replacement)

    let current = try #require(controller.document.scenes.first { $0.id == scene.id })
    let duplicate = try controller.duplicate(current)
    let duplicateAsset = try #require(duplicate.snapshot.generatedEnvironment)
    #expect(duplicateAsset.fileName != replaced.originalFileName)
    #expect(duplicateAsset.sha256 == replaced.sha256)
    let duplicateManaged = try EnvironmentAssetLibrary.asset(
        sha256: duplicateAsset.sha256, originalFileName: duplicateAsset.fileName,
        libraryRoot: environmentRoot
    )
    let duplicateURL = try #require(duplicateManaged).url
    #expect(duplicateURL != originalURL)
    #expect(try Data(contentsOf: duplicateURL) == replacement)

    try controller.delete(current)
    #expect(!FileManager.default.fileExists(atPath: originalURL.path))
    #expect(FileManager.default.fileExists(atPath: duplicateURL.path))
}

@MainActor
@Test func updatingASceneParticipatesInUndoAndRedoAsOneCompleteOperation() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-scene-update-undo-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let environmentRoot = root.appendingPathComponent("assets")
    let store = try SceneLibraryStore(
        directoryURL: root.appendingPathComponent("scenes"),
        environmentLibraryRoot: environmentRoot
    )
    let controller = SceneLibraryController(store: store)
    func snapshot(frame: Int) throws -> SavedSceneSnapshot {
        SavedSceneSnapshot(
            source: .init(
                kind: .syntheticPattern,
                patternRawValue: SyntheticPattern.eyeChart.rawValue,
                assets: [], missingMedia: nil
            ),
            currentFrame: frame,
            viewerZoom: 1, viewerPanX: 0, viewerPanY: 0,
            viewerIsFitted: true,
            authoring: try sceneAuthoring(),
            trackingSceneMethod: .fusionComposition
        )
    }
    let originalEnvironment = Data([1, 2, 3, 4])
    let scene = try controller.add(capture: .init(
        snapshot: try snapshot(frame: 3),
        thumbnailPNG: Data([10]),
        generatedEnvironmentEXR: originalEnvironment
    ))
    let undo = UndoManager()
    let updatedEnvironment = Data([5, 6, 7, 8])
    try controller.update(
        scene,
        capture: .init(
            snapshot: try snapshot(frame: 27),
            thumbnailPNG: Data([20]),
            generatedEnvironmentEXR: updatedEnvironment
        ),
        undoManager: undo
    )

    func currentState() throws -> (SavedScene, Data, Data) {
        let current = try #require(controller.scene(id: scene.id))
        let thumbnail = try Data(contentsOf: store.thumbnailURL(for: current))
        let asset = try #require(current.snapshot.generatedEnvironment)
        let managed = try #require(try EnvironmentAssetLibrary.asset(
            sha256: asset.sha256,
            originalFileName: asset.fileName,
            libraryRoot: environmentRoot
        ))
        return (current, thumbnail, try Data(contentsOf: managed.url))
    }

    var state = try currentState()
    #expect(state.0.snapshot.currentFrame == 27)
    #expect(state.1 == Data([20]))
    #expect(state.2 == updatedEnvironment)
    #expect(undo.canUndo)
    undo.undo()
    state = try currentState()
    #expect(state.0.snapshot.currentFrame == 3)
    #expect(state.1 == Data([10]))
    #expect(state.2 == originalEnvironment)
    #expect(undo.canRedo)
    undo.redo()
    state = try currentState()
    #expect(state.0.snapshot.currentFrame == 27)
    #expect(state.1 == Data([20]))
    #expect(state.2 == updatedEnvironment)
}

@MainActor
@Test func externalMediaInventoryReplacesExactOwnersAndReassociatesDirectoryPrefixes() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-external-media-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let sceneRoot = root.appendingPathComponent("scenes")
    let oldRoot = root.appendingPathComponent("old", isDirectory: true)
    let oldEnvironmentDirectory = oldRoot.appendingPathComponent("lighting", isDirectory: true)
    let newRoot = root.appendingPathComponent("new", isDirectory: true)
    try FileManager.default.createDirectory(
        at: oldEnvironmentDirectory, withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)
    let sourceURL = oldRoot.appendingPathComponent("source.mov")
    let environmentURL = oldEnvironmentDirectory.appendingPathComponent("studio.exr")
    let missingReferenceURL = root.appendingPathComponent("missing/reference.mov")
    let replacementReferenceURL = root.appendingPathComponent("replacement.mov")
    try Data([1]).write(to: sourceURL)
    try Data([2]).write(to: environmentURL)
    try Data([3]).write(to: replacementReferenceURL)

    let reference = PhysicalSettingsExchange.ReferenceResource(
        kind: .imageOrVideo,
        fileName: missingReferenceURL.lastPathComponent,
        absolutePath: missingReferenceURL.path,
        inputTransformID: "srgb-encoded-rec709",
        alphaMode: StudioAlphaMode.ignore.rawValue,
        signalColorModel: StudioSignalColorModel.rgb.rawValue,
        signalMatrix: StudioSignalMatrix.bt709.rawValue,
        signalRange: StudioSignalRange.full.rawValue,
        placementID: "fit",
        corners: [
            .init(x: 0, y: 0), .init(x: 1, y: 0),
            .init(x: 1, y: 1), .init(x: 0, y: 1),
        ]
    )
    let authoring = try sceneAuthoring(
        environmentResource: .init(
            kind: .image,
            fileName: environmentURL.lastPathComponent,
            absolutePath: environmentURL.path,
            inputTransformID: "acescg"
        ),
        referenceResource: reference,
        referencePlateID: "video-reference",
        environmentCalibration: .init(
            inputTransformID: "acescg",
            sourceUnitRadianceCandelasPerSquareMeter: 100,
            exposureEV: 0
        )
    )
    let source = SavedSceneSource(
        kind: .externalMedia,
        patternRawValue: nil,
        assets: [.init(absolutePath: sourceURL.path)],
        missingMedia: .init(
            originalName: sourceURL.lastPathComponent,
            width: 1920,
            height: 1080,
            frameRateNumerator: 24,
            frameRateDenominator: 1,
            frameCount: 1,
            durationNumerator: 1,
            durationDenominator: 24
        )
    )
    let controller = SceneLibraryController(
        store: try SceneLibraryStore(directoryURL: sceneRoot)
    )
    let scene = try controller.add(
        capture: .init(
            snapshot: .init(
                source: source,
                currentFrame: 0,
                viewerZoom: 1,
                viewerPanX: 0,
                viewerPanY: 0,
                viewerIsFitted: true,
                authoring: authoring,
                trackingSceneMethod: .fusionComposition
            ),
            thumbnailPNG: Data([9]),
            generatedEnvironmentEXR: nil
        ),
        name: "Plano externo"
    )

    var usages = controller.externalMediaUsages()
    #expect(usages.count == 3)
    #expect(usages.first(where: { $0.role == .source(index: 0, count: 1) })?.exists == true)
    #expect(usages.first(where: { $0.role == .reference })?.exists == false)
    #expect(usages.first(where: { $0.role == .environment })?.exists == true)

    let referenceUsage = try #require(usages.first { $0.role == .reference })
    let replaced = try controller.replaceExternalMedia(
        referenceUsage,
        with: replacementReferenceURL
    )
    #expect(replaced.snapshot.authoring.context.referenceResource.absolutePath
        == replacementReferenceURL.path)
    #expect(replaced.snapshot.authoring.context.referenceResource.fileName
        == replacementReferenceURL.lastPathComponent)
    #expect(replaced.snapshot.source.assets.first?.absolutePath == sourceURL.path)

    usages = controller.externalMediaUsages()
    let sourceUsage = try #require(usages.first { $0.role == .source(index: 0, count: 1) })
    let changed = try controller.changeExternalMediaSourceDirectory(
        for: sourceUsage,
        to: newRoot
    )
    #expect(changed.map(\.id) == [scene.id])
    let final = try #require(controller.scene(id: scene.id))
    #expect(final.snapshot.source.assets.first?.absolutePath
        == newRoot.appendingPathComponent("source.mov").path)
    #expect(final.snapshot.authoring.context.environmentResource.absolutePath
        == newRoot.appendingPathComponent("lighting/studio.exr").path)
    #expect(final.snapshot.authoring.context.referenceResource.absolutePath
        == replacementReferenceURL.path)
    #expect(controller.externalMediaUsages().filter(\.exists).count == 1)

    #expect(throws: SceneLibraryError.self) {
        try controller.replaceExternalMedia(sourceUsage, with: replacementReferenceURL)
    }
}

@MainActor
@Suite struct SceneLibraryIntegrityTests {
    @Test func duplicateUsesStoredSceneAndDerivesItsShotName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SceneLibraryStore(directoryURL: root)
        let controller = SceneLibraryController(store: store)
        let source = try controller.add(capture: sceneCapture(), name: "Original")
        let production = try controller.createProduction(name: "Production", seasonSlug: "S01")
        let episode = try controller.createEpisode(in: production.id, name: "Episode")
        let shot = try controller.createShot(in: episode.id, name: "SH010")
        try controller.moveScene(source.id, to: shot.id)
        let before = try store.load()
        // The action's retained row is stale; identity must resolve the stored record.
        let duplicate = try controller.duplicate(source)
        #expect(duplicate.name == "SH010_002")
        #expect(duplicate.snapshot == source.snapshot)
        #expect(controller.scene(id: source.id) == before.scenes.first { $0.id == source.id })
        let loaded = try store.load()
        #expect(loaded.productions[0].episodes[0].shots[0].scenes.map(\.ordinal) == [1, 2])
        #expect(loaded.productions[0].episodes[0].shots[0].nextSceneOrdinal == 3)
        #expect(loaded.unclassifiedSceneIDs.isEmpty)
        #expect(try store.autosaves(for: duplicate.id).first?.sceneName == "SH010_002")
    }

    @Test func exhaustedShotRejectsDuplicationWithoutCreatingAnyResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SceneLibraryStore(directoryURL: root.appendingPathComponent("scenes"))
        let controller = SceneLibraryController(store: store)
        let source = try controller.add(capture: sceneCapture())
        let production = try controller.createProduction(name: "Production", seasonSlug: "S01")
        let episode = try controller.createEpisode(in: production.id, name: "Episode")
        let shot = try controller.createShot(in: episode.id, name: "SH010")
        try controller.moveScene(source.id, to: shot.id)
        var document = controller.document
        document.productions[0].episodes[0].shots[0].nextSceneOrdinal = 1000
        try store.save(document)
        let reopened = SceneLibraryController(store: store)
        let before = try treeBytes(root)
        #expect(throws: SceneLibraryError.self) { try reopened.duplicate(source) }
        #expect(reopened.document == document)
        #expect(try treeBytes(root) == before)
    }

    @Test func hierarchyRejectsDuplicateIDsAcrossParents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SceneLibraryStore(directoryURL: root)
        let controller = SceneLibraryController(store: store)
        let first = try controller.createProduction(name: "First", seasonSlug: "S01")
        let second = try controller.createProduction(name: "Second", seasonSlug: "S01")
        let a = try controller.createEpisode(in: first.id, name: "A")
        let b = try controller.createEpisode(in: second.id, name: "B")
        _ = try controller.createShot(in: a.id, name: "Shot A")
        _ = try controller.createShot(in: b.id, name: "Shot B")
        let before = try Data(contentsOf: store.documentURL)
        var invalidEpisodes = controller.document
        invalidEpisodes.productions[1].episodes[0] = invalidEpisodes.productions[0].episodes[0]
        #expect(throws: SceneLibraryError.self) { try store.save(invalidEpisodes) }
        var invalidShots = controller.document
        invalidShots.productions[1].episodes[0].shots[0] = invalidShots.productions[0].episodes[0].shots[0]
        #expect(throws: SceneLibraryError.self) { try store.save(invalidShots) }
        // A malformed current file must also fail on read, not just on save.
        try JSONEncoder().encode(invalidShots).write(to: store.documentURL)
        #expect(throws: SceneLibraryError.self) { try store.load() }
        try before.write(to: store.documentURL)
        #expect(try store.load() == controller.document)
    }

    @Test func missingOrChangedGeneratedEnvironmentRejectsDuplication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("assets")
        let store = try SceneLibraryStore(directoryURL: root.appendingPathComponent("scenes"), environmentLibraryRoot: assets)
        let controller = SceneLibraryController(store: store)
        let capture = try sceneCapture()
        let source = try controller.add(capture: .init(
            snapshot: capture.snapshot, thumbnailPNG: capture.thumbnailPNG,
            generatedEnvironmentEXR: Data([1, 2, 3])
        ))
        let asset = try #require(source.snapshot.generatedEnvironment)
        let managed = try #require(try EnvironmentAssetLibrary.asset(
            sha256: asset.sha256, originalFileName: asset.fileName, libraryRoot: assets
        ))
        try Data([9]).write(to: managed.url)
        let changed = try treeBytes(root)
        #expect(throws: SceneLibraryError.self) { try controller.duplicate(source) }
        #expect(try treeBytes(root) == changed)
        try FileManager.default.removeItem(at: managed.url)
        let missing = try treeBytes(root)
        #expect(throws: SceneLibraryError.self) { try controller.duplicate(source) }
        #expect(try treeBytes(root) == missing)
        #expect(controller.document.scenes == [source])
    }

    @Test(arguments: ["thumbnail", "environment", "index"])
    func failedDeletionRestoresResourcesAndLeavesLibraryReadable(failure: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("assets")
        let directory = root.appendingPathComponent("scenes")
        let store = try SceneLibraryStore(directoryURL: directory, environmentLibraryRoot: assets)
        let controller = SceneLibraryController(store: store)
        let capture = try sceneCapture()
        let source = try controller.add(capture: .init(
            snapshot: capture.snapshot, thumbnailPNG: capture.thumbnailPNG,
            generatedEnvironmentEXR: Data([1, 2, 3])
        ))
        let failingStore = try SceneLibraryStore(
            directoryURL: directory, environmentLibraryRoot: assets,
            removeResource: { url in
                if (failure == "thumbnail" && url.pathExtension == "png")
                    || (failure == "environment" && url.pathExtension == "exr") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try FileManager.default.removeItem(at: url)
            },
            publishDocument: { bytes, url in
                if failure == "index" { throw CocoaError(.fileWriteNoPermission) }
                try bytes.write(to: url, options: .atomic)
            }
        )
        let failingController = SceneLibraryController(store: failingStore)
        let beforeDocument = controller.document
        let beforeScenes = try treeBytes(directory)
        let beforeAssets = try treeBytes(assets)
        #expect(throws: (any Error).self) { try failingController.delete(source) }
        #expect(failingController.document == beforeDocument)
        #expect(try treeBytes(directory) == beforeScenes)
        #expect(try treeBytes(assets) == beforeAssets)
        #expect(try store.load() == beforeDocument)
        #expect(try store.autosaves(for: source.id).count == 2)
    }
}

private func treeBytes(_ root: URL) throws -> [String: Data] {
    let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
    var result: [String: Data] = [:]
    for url in urls {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            for (path, data) in try treeBytes(url) { result[url.lastPathComponent + "/" + path] = data }
        } else {
            result[url.lastPathComponent] = try Data(contentsOf: url)
        }
    }
    return result
}

@Test @MainActor func sceneDurationRoundTripRejectsMissingAndInvalidValues() throws {
    let initial = try sceneCapture().snapshot
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(initial)) as? [String: Any])
    #expect(object["durationFrames"] is NSNull)
    object["durationFrames"] = 240
    let bytes = try JSONSerialization.data(withJSONObject: object)
    let authored = try JSONDecoder().decode(SavedSceneSnapshot.self, from: bytes)
    try authored.validate()
    #expect(authored.durationFrames == 240)
    #expect(try authored.replacingGeneratedEnvironment(nil).durationFrames == 240)
    #expect(try WorkspaceModel.defaultSceneSnapshot(preserving: authored, library: GlobalLibraryDocument()).durationFrames == 240)
    for invalid in [0, -1] {
        object["durationFrames"] = invalid
        let decoded = try JSONDecoder().decode(SavedSceneSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: (any Error).self) { try decoded.validate() }
    }
    object.removeValue(forKey: "durationFrames")
    #expect(!SavedSceneSnapshot.hasStrictTopLevelShape(object))
    let missing = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(SavedSceneSnapshot.self, from: missing)
    }
}

@Test @MainActor func sceneDurationOverridesSavedSourceExtentWithoutChangingCadence() throws {
    let source = SavedSceneSource(kind: .externalMedia, patternRawValue: nil,
        assets: [.init(absolutePath: "/source.mov")],
        missingMedia: .init(originalName: "source.mov", width: 16, height: 16,
            frameRateNumerator: 24_000, frameRateDenominator: 1_001,
            frameCount: 48, durationNumerator: 2_002, durationDenominator: 1_000))
    for duration in [nil, 12, 240] as [Int?] {
        let timeline = try WorkspaceModel.savedRenderTimeline(source: source, tracking: nil,
            fusionTrackerMotion: nil, trackingSceneMethod: .fusionComposition,
            durationFrames: duration)
        #expect(timeline.frameCount == (duration ?? 48))
        #expect(timeline.exactFrameRate == (try ExactFrameRate(numerator: 24_000, denominator: 1_001)))
    }
    let still = try sceneCapture().snapshot.source
    let extendedStill = try WorkspaceModel.savedRenderTimeline(source: still, tracking: nil,
        fusionTrackerMotion: nil, trackingSceneMethod: .fusionComposition, durationFrames: 240)
    #expect(extendedStill.frameCount == 240)
}

@Test @MainActor func sceneDurationEditingPersistsAndUndoesWithoutChangingAnimation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try GlobalLibraryStore(documentURL: root.appendingPathComponent("library.json"))
    let workspace = WorkspaceModel(globalLibraryStore: store)
    let initial = try sceneCapture()
    let id = UUID()
    let scene = SavedScene(id: id, name: "Duration", thumbnailFileName: "\(id.uuidString.lowercased()).png", snapshot: initial.snapshot)
    await workspace.openSavedScene(scene, undoManager: nil)
    try #require(workspace.errorMessage == nil, "Open: \(workspace.errorMessage ?? "")")
    _ = try workspace.captureSavedScene()
    workspace.markActiveScene(scene.id)
    var saved: SavedSceneSnapshot?
    workspace.configureActiveScenePersistence { _, capture in saved = capture.snapshot }
    let initialCount = workspace.frameCount
    let originalAnimation = workspace.sceneAnimation
    let undo = UndoManager()
    workspace.setSceneDurationFrames(120, undoManager: undo)
    #expect(workspace.frameCount == 120)
    #expect(saved?.durationFrames == 120, "Save: \(workspace.errorMessage ?? "")")
    workspace.setSceneDurationFrames(240, undoManager: undo)
    #expect(workspace.outFrame == 239)
    #expect(saved?.durationFrames == 240)
    undo.undo()
    #expect(workspace.frameCount == 120)
    undo.undo()
    #expect(workspace.frameCount == initialCount)
    #expect(workspace.sceneDurationFrames == nil)
    undo.redo()
    undo.redo()
    #expect(workspace.frameCount == 240)
    #expect(workspace.sceneAnimation == originalAnimation)
    workspace.setSceneDurationFrames(0, undoManager: nil)
    #expect(workspace.frameCount == 240)
    #expect(workspace.errorMessage != nil)
    let frozen = try #require(saved)
    let reopened = WorkspaceModel(globalLibraryStore: store)
    await reopened.openSavedScene(.init(id: scene.id, name: scene.name,
        thumbnailFileName: scene.thumbnailFileName, snapshot: frozen), undoManager: nil)
    #expect(reopened.frameCount == 240)
    #expect(reopened.sceneDurationFrames == 240)
    #expect(reopened.sceneAnimation == originalAnimation)
}
