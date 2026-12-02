import Foundation

/// Builds every per-scene QuickJS owner family in a fresh candidate domain.
/// Any evaluated module that does not become an owner rejects that whole
/// domain; the failed identity is excluded before the complete family is
/// rebuilt. Shared-domain OOM rejects the entire candidate instead of blaming
/// one identity. Only a clean, conservation-checked domain reaches the frame
/// path.
nonisolated struct SceneScriptQuickJSProgramCandidate: @unchecked Sendable {
    let domain: SceneScriptQuickJSDomain?
    let vectorProgram: SceneScriptVectorProgram
    let cursorProgram: SceneScriptCursorProgram
    let scalarProgram: SceneScriptScalarProgram
    let stringProgram: SceneScriptStringProgram
    let vectorPassCompilation: SceneScriptVectorPassCompilation
    let constructionReport: SceneScriptQuickJSProgramConstructionReport

    /// Shared structurally projected source catalog. Final GPU demand is still
    /// supplied by successfully constructed owners in the accepted domain.
    static func plannedOwnerSources(
        authoredDescriptor: SceneRenderDescriptor,
        runtimeDescriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        vectorProjection: SceneScriptVectorCandidateCatalog,
        plannedVectorTargets: Set<SceneDynamicTarget>,
        timelineTargets: Set<SceneDynamicTarget>,
        scalarExcludedTargets: Set<SceneDynamicTarget>,
        stringExcludedTargets: Set<SceneDynamicTarget>,
        excludedStandaloneCursorLayerIDs: Set<Int>,
        dynamicImageRequestsOnly: Bool = false
    ) -> [String] {
        var plannedOwnerSources: [String] = vectorProjection.uniqueCandidates.compactMap {
            guard plannedVectorTargets.contains($0.definition.target) else { return nil }
            if dynamicImageRequestsOnly && $0.definition.valueType == .bool {
                guard $0.requiresStatefulOwner, $0.definition.target.supportsBooleanOwnerImageConstruction
                else { return nil }
            }
            return $0.source
        }
        plannedOwnerSources.append(contentsOf:
            SceneScriptCursorProgram.projectedStandaloneOwnerSources(
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                claimedTargets: Set(plannedVectorTargets.compactMap { target in
                    guard case .layer(_, .visibility) = target else { return nil }
                    return target
                }),
                excludedLayerIDs: excludedStandaloneCursorLayerIDs
            )
        )
        plannedOwnerSources.append(contentsOf:
            SceneScriptScalarProgram.projectedOwnerSources(
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                timelineTargets: timelineTargets,
                excludedTargets: scalarExcludedTargets
            )
        )
        plannedOwnerSources.append(contentsOf:
            SceneScriptStringProgram.projectedOwnerSources(
                descriptor: runtimeDescriptor,
                scriptBindings: scriptBindings,
                excludedTargets: stringExcludedTargets
            )
        )
        return plannedOwnerSources
    }

    static func compile(
        authoredDescriptor: SceneRenderDescriptor,
        runtimeDescriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        vectorProjection: SceneScriptVectorCandidateCatalog,
        routeExcludedTargets: Set<SceneDynamicTarget> = [],
        userPropertyDefinitions: [SceneUserPropertyDefinition],
        timelineTargets: Set<SceneDynamicTarget>,
        namedAnimations: [(target: SceneDynamicTarget, name: String)] = [],
        timelinePlaybackOwners: [SceneDynamicTarget: SceneDynamicTarget] = [:],
        timelineRateLookup: ((SceneDynamicTarget) -> Double?)? = nil,
        scalarExcludedTargets: Set<SceneDynamicTarget>,
        stringExcludedTargets: Set<SceneDynamicTarget>,
        admittedVectorPassTargets: Set<SceneDynamicTarget>,
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default,
        storageSession: SceneScriptLocalStorageSession? = nil,
        cancellationCheck: @escaping @Sendable () throws -> Void = {}
    ) throws -> Self {
        let excludedStandaloneCursorLayerIDs = Set(
            routeExcludedTargets.union(vectorProjection.duplicateTargets).compactMap {
            target -> Int? in
            guard case let .layer(layerID, .visibility) = target else {
                return nil
            }
            return layerID
        })
        let expectedVectorTargets = vectorProjection.nonPassTargets.union(
            admittedVectorPassTargets
        )
        let expectedScalarTargets = SceneScriptScalarProgram.projectedTargets(
            descriptor: authoredDescriptor,
            scriptBindings: scriptBindings,
            timelineTargets: timelineTargets
        ).subtracting(scalarExcludedTargets)
        let expectedStringTargets = SceneScriptStringProgram.projectedTargets(
            descriptor: runtimeDescriptor,
            scriptBindings: scriptBindings,
            excludedTargets: stringExcludedTargets
        )
        let projectedCursorTargets =
            SceneScriptCursorProgram.projectedStandaloneTargets(
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                excludedLayerIDs: excludedStandaloneCursorLayerIDs
            )
        let makeUnavailable: (SceneScriptScalarRuntimeFailure) -> Self = { failure in
            unavailable(
                authoredDescriptor: authoredDescriptor,
                runtimeDescriptor: runtimeDescriptor,
                scriptBindings: scriptBindings,
                vectorProjection: vectorProjection,
                userPropertyDefinitions: userPropertyDefinitions,
                timelineTargets: timelineTargets,
                stringExcludedTargets: stringExcludedTargets,
                expectedVectorTargets: expectedVectorTargets,
                expectedScalarTargets: expectedScalarTargets,
                expectedStringTargets: expectedStringTargets,
                expectedCursorTargets: projectedCursorTargets,
                admittedVectorPassTargets: admittedVectorPassTargets,
                generation: generation,
                budget: budget,
                failure: failure
            )
        }
        let aggregateConstructionWorkLimit = 4_096
        let plannedVectorTargets = vectorProjection.nonPassTargets.union(
            admittedVectorPassTargets.intersection(vectorProjection.passTargets)
        )
        let claimedCursorTargets = Set(plannedVectorTargets.compactMap {
            target -> SceneDynamicTarget? in
            guard case .layer(_, .visibility) = target else { return nil }
            return target
        })
        let expectedOwnerCount = expectedVectorTargets.count
            + expectedScalarTargets.count + expectedStringTargets.count
            + projectedCursorTargets.subtracting(claimedCursorTargets).count
        try cancellationCheck()
        guard expectedOwnerCount <= aggregateConstructionWorkLimit else {
            return makeUnavailable(.budgetExceeded(
                "SceneScript candidate aggregate construction work exceeds 4096"
            ))
        }
        let plannedOwnerSources = Self.plannedOwnerSources(
            authoredDescriptor: authoredDescriptor, runtimeDescriptor: runtimeDescriptor,
            scriptBindings: scriptBindings, vectorProjection: vectorProjection,
            plannedVectorTargets: plannedVectorTargets, timelineTargets: timelineTargets,
            scalarExcludedTargets: scalarExcludedTargets, stringExcludedTargets: stringExcludedTargets,
            excludedStandaloneCursorLayerIDs: excludedStandaloneCursorLayerIDs
        )
        if let failure = budget.candidateSourceFailure(plannedOwnerSources) {
            return makeUnavailable(failure)
        }
        let maximumAttempts = expectedVectorTargets.count
            + expectedScalarTargets.count + expectedStringTargets.count
            + projectedCursorTargets.count + 1
        var rejectedVectorTargets: Set<SceneDynamicTarget> = []
        var rejectedScalarTargets: Set<SceneDynamicTarget> = []
        var rejectedStringTargets: Set<SceneDynamicTarget> = []
        var rejectedCursorTargets: Set<SceneDynamicTarget> = []
        var vectorFailures: [
            SceneDynamicTarget: SceneScriptScalarRuntimeFailure
        ] = [:]
        var vectorPassFailures: [
            SceneDynamicTarget: SceneScriptScalarRuntimeFailure
        ] = [:]
        var scalarFailures: [
            SceneDynamicTarget: SceneScriptScalarRuntimeFailure
        ] = [:]
        var stringFailures: [
            SceneDynamicTarget: SceneScriptScalarRuntimeFailure
        ] = [:]
        var cursorFailures: [
            SceneDynamicTarget: SceneScriptScalarRuntimeFailure
        ] = [:]
        var expectedCursorTargets: Set<SceneDynamicTarget> = []
        let constructionWork = SceneScriptConstructionWorkBudget(
            limit: aggregateConstructionWorkLimit,
            plannedOwnerUpperBound: expectedOwnerCount
        )
        let control = SceneScriptQuickJSCandidateControl(
            cancellationCheck: cancellationCheck
        )

        for _ in 0...maximumAttempts {
            try control.checkBoundary()
            let domain: SceneScriptQuickJSDomain
            do {
                domain = try SceneScriptQuickJSDomain(budget: budget)
                domain.installConstructionBoundaryCheck {
                    try control.checkOwnerBoundary()
                }
                try domain.configureLayerRuntimeFields(authoredDescriptor)
                try domain.configureNamedAnimations(namedAnimations,
                    playbackOwners: timelinePlaybackOwners, rateLookup: timelineRateLookup)
            } catch {
                return makeUnavailable(typedFailure(error))
            }
            let vectorConstruction =
                SceneScriptVectorProgram.compileNonPassCandidate(
                    domain: domain,
                    descriptor: authoredDescriptor,
                    projection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    rejectedTargets: rejectedVectorTargets,
                    generation: generation,
                    budget: budget,
                    constructionWork: constructionWork
                )
            try control.checkBoundary()
            if constructionWork.exceeded {
                return makeUnavailable(constructionWork.failure)
            }
            if let failure = domainFatalFailure(vectorConstruction.failures) {
                return makeUnavailable(failure)
            }
            guard valid(
                vectorConstruction.requestedTargets,
                vectorConstruction.instantiatedTargets,
                vectorConstruction.failures,
                vectorConstruction.deferredTargets
            ) else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript vector candidate ownership mismatch"
                    )
                )
            }
            if !vectorConstruction.failures.isEmpty {
                record(
                    vectorConstruction.failures,
                    family: "vector-nonpass",
                    failures: &vectorFailures,
                    rejected: &rejectedVectorTargets
                )
                if vectorConstruction.requiresDomainReconstruction {
                    // A started owner may have mutated shared JS state; only
                    // that case reconstructs every surviving owner in a clean domain.
                    continue
                }
            }
            guard vectorConstruction.deferredTargets.isEmpty else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript vector candidate deferred without failure"
                    )
                )
            }
            let scalarConstruction = SceneScriptScalarProgram.compileCandidate(
                domain: domain,
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                userPropertyDefinitions: userPropertyDefinitions,
                timelineTargets: timelineTargets,
                excludedTargets: scalarExcludedTargets,
                rejectedTargets: rejectedScalarTargets,
                generation: generation,
                budget: budget,
                constructionWork: constructionWork
            )
            try control.checkBoundary()
            if constructionWork.exceeded {
                return makeUnavailable(constructionWork.failure)
            }
            if let failure = domainFatalFailure(scalarConstruction.failures) {
                return makeUnavailable(failure)
            }
            guard valid(
                scalarConstruction.requestedTargets,
                scalarConstruction.instantiatedTargets,
                scalarConstruction.failures,
                scalarConstruction.deferredTargets
            ) else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript scalar candidate ownership mismatch"
                    )
                )
            }
            if !scalarConstruction.failures.isEmpty {
                record(
                    scalarConstruction.failures,
                    family: "scalar",
                    failures: &scalarFailures,
                    rejected: &rejectedScalarTargets
                )
                if scalarConstruction.requiresDomainReconstruction { continue }
            }
            guard scalarConstruction.deferredTargets.isEmpty else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript scalar candidate deferred without failure"
                    )
                )
            }
            let stringConstruction = SceneScriptStringProgram.compileCandidate(
                domain: domain,
                descriptor: runtimeDescriptor,
                scriptBindings: scriptBindings,
                timelineTargets: timelineTargets,
                excludedTargets: stringExcludedTargets,
                rejectedTargets: rejectedStringTargets,
                userPropertyDefinitions: userPropertyDefinitions,
                generation: generation,
                budget: budget,
                constructionWork: constructionWork
            )
            try control.checkBoundary()
            if constructionWork.exceeded {
                return makeUnavailable(constructionWork.failure)
            }
            if let failure = domainFatalFailure(stringConstruction.failures) {
                return makeUnavailable(failure)
            }
            guard valid(
                stringConstruction.requestedTargets,
                stringConstruction.instantiatedTargets,
                stringConstruction.failures,
                stringConstruction.deferredTargets
            ) else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript string candidate ownership mismatch"
                    )
                )
            }
            if !stringConstruction.failures.isEmpty {
                record(
                    stringConstruction.failures,
                    family: "string",
                    failures: &stringFailures,
                    rejected: &rejectedStringTargets
                )
                if stringConstruction.requiresDomainReconstruction { continue }
            }
            guard stringConstruction.deferredTargets.isEmpty else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript string candidate deferred without failure"
                    )
                )
            }
            let requestedPassTargets = admittedVectorPassTargets.subtracting(
                rejectedVectorTargets
            )
            let passConstruction = vectorConstruction.program
                .instantiatePassOwners(
                    projection: vectorProjection,
                    admittedTargets: requestedPassTargets,
                    budget: budget,
                    constructionWork: constructionWork
                )
            try control.checkBoundary()
            if constructionWork.exceeded {
                return makeUnavailable(constructionWork.failure)
            }
            if let failure = domainFatalFailure(passConstruction.failures) {
                return makeUnavailable(failure)
            }
            guard valid(
                passConstruction.requestedTargets,
                passConstruction.instantiatedTargets,
                passConstruction.failures,
                passConstruction.deferredTargets
            ) else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript vector pass ownership mismatch"
                    )
                )
            }
            if !passConstruction.failures.isEmpty {
                vectorPassFailures.merge(
                    passConstruction.failures,
                    uniquingKeysWith: { first, _ in first }
                )
                record(
                    passConstruction.failures,
                    family: "vector-pass",
                    failures: &vectorFailures,
                    rejected: &rejectedVectorTargets
                )
                if passConstruction.requiresDomainReconstruction { continue }
            }
            guard passConstruction.deferredTargets.isEmpty else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript vector pass deferred without failure"
                    )
                )
            }
            // Borrow callbacks only after every value owner (including pass
            // parameters) exists, so events and updates share one VM instance.
            let cursorConstruction = SceneScriptCursorProgram.compileCandidate(
                domain: domain,
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                borrowedOwners: vectorConstruction.program.cursorOwnerRegistrations
                    + scalarConstruction.program.cursorOwnerRegistrations
                    + stringConstruction.program.cursorOwnerRegistrations,
                // A planned vector visibility target has a single owner even
                // when construction rejects it. Do not retry the same authored
                // binding under a cursor owner after that rejection.
                claimedTargets: vectorConstruction.program.inputTargets.union(
                    plannedVectorTargets.filter { target in
                        if case .layer(_, .visibility) = target { return true }
                        return false
                    }
                ),
                rejectedTargets: rejectedCursorTargets,
                excludedStandaloneLayerIDs: excludedStandaloneCursorLayerIDs,
                generation: generation,
                budget: budget,
                constructionWork: constructionWork
            )
            try control.checkBoundary()
            if constructionWork.exceeded {
                return makeUnavailable(constructionWork.failure)
            }
            if let failure = domainFatalFailure(cursorConstruction.failures) {
                return makeUnavailable(failure)
            }
            expectedCursorTargets.formUnion(
                cursorConstruction.requestedTargets
            )
            guard valid(
                cursorConstruction.requestedTargets,
                cursorConstruction.instantiatedTargets,
                cursorConstruction.failures,
                cursorConstruction.deferredTargets
            ) else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript cursor candidate ownership mismatch"
                    )
                )
            }
            if !cursorConstruction.failures.isEmpty {
                record(
                    cursorConstruction.failures,
                    family: "cursor",
                    failures: &cursorFailures,
                    rejected: &rejectedCursorTargets
                )
                if cursorConstruction.requiresDomainReconstruction { continue }
            }
            guard cursorConstruction.deferredTargets.isEmpty else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript cursor candidate deferred without failure"
                    )
                )
            }
            let report = SceneScriptQuickJSProgramConstructionReport(
                expectedVectorTargets: expectedVectorTargets,
                instantiatedVectorTargets:
                    Set(vectorConstruction.program.definitions.map(\.target)),
                vectorFailures: vectorFailures,
                expectedScalarTargets: expectedScalarTargets,
                instantiatedScalarTargets: scalarConstruction.instantiatedTargets,
                scalarFailures: scalarFailures,
                expectedStringTargets: expectedStringTargets,
                instantiatedStringTargets: stringConstruction.instantiatedTargets,
                stringFailures: stringFailures,
                expectedCursorTargets: expectedCursorTargets,
                instantiatedCursorTargets: cursorConstruction.instantiatedTargets,
                cursorFailures: cursorFailures
            )
            guard report.isComplete else {
                return unavailable(
                    authoredDescriptor: authoredDescriptor,
                    runtimeDescriptor: runtimeDescriptor,
                    scriptBindings: scriptBindings,
                    vectorProjection: vectorProjection,
                    userPropertyDefinitions: userPropertyDefinitions,
                    timelineTargets: timelineTargets,
                    stringExcludedTargets: stringExcludedTargets,
                    expectedVectorTargets: expectedVectorTargets,
                    expectedScalarTargets: expectedScalarTargets,
                    expectedStringTargets: expectedStringTargets,
                    expectedCursorTargets: projectedCursorTargets,
                    admittedVectorPassTargets: admittedVectorPassTargets,
                    generation: generation,
                    budget: budget,
                    failure: .invalidArgument(
                        "SceneScript candidate publication mismatch"
                    )
                )
            }
            domain.clearConstructionBoundaryCheck()
            if let storageSession,
               !report.instantiatedVectorTargets.isEmpty || !report.instantiatedScalarTargets.isEmpty
                || !report.instantiatedStringTargets.isEmpty || !report.instantiatedCursorTargets.isEmpty {
                storageSession.prepare()
                do {
                    try domain.configureStorage(storageSession)
                } catch {
#if DEBUG
                NSLog(
                        "MWX SceneScript VM: localStorage provider unavailable failure=%@ fallback=owner-local",
                        String(describing: error)
                    )
#endif
                }
            }
            return .init(
                domain: domain,
                vectorProgram: vectorConstruction.program,
                cursorProgram: cursorConstruction.program,
                scalarProgram: scalarConstruction.program,
                stringProgram: stringConstruction.program,
                vectorPassCompilation: .init(
                    requestedTargets: admittedVectorPassTargets,
                    instantiatedTargets: passConstruction.instantiatedTargets,
                    failures: vectorPassFailures
                ),
                constructionReport: report
            )
        }
        return unavailable(
            authoredDescriptor: authoredDescriptor,
            runtimeDescriptor: runtimeDescriptor,
            scriptBindings: scriptBindings,
            vectorProjection: vectorProjection,
            userPropertyDefinitions: userPropertyDefinitions,
            timelineTargets: timelineTargets,
            stringExcludedTargets: stringExcludedTargets,
            expectedVectorTargets: expectedVectorTargets,
            expectedScalarTargets: expectedScalarTargets,
            expectedStringTargets: expectedStringTargets,
            expectedCursorTargets: projectedCursorTargets,
            admittedVectorPassTargets: admittedVectorPassTargets,
            generation: generation,
            budget: budget,
            failure: .invalidArgument("SceneScript candidate retry exhausted")
        )
    }

    private static func unavailable(
        authoredDescriptor: SceneRenderDescriptor,
        runtimeDescriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        vectorProjection: SceneScriptVectorCandidateCatalog,
        userPropertyDefinitions: [SceneUserPropertyDefinition],
        timelineTargets: Set<SceneDynamicTarget>,
        stringExcludedTargets: Set<SceneDynamicTarget>,
        expectedVectorTargets: Set<SceneDynamicTarget>,
        expectedScalarTargets: Set<SceneDynamicTarget>,
        expectedStringTargets: Set<SceneDynamicTarget>,
        expectedCursorTargets: Set<SceneDynamicTarget>,
        admittedVectorPassTargets: Set<SceneDynamicTarget>,
        generation: UInt64,
        budget: SceneScriptScalarBudget,
        failure: SceneScriptScalarRuntimeFailure
    ) -> Self {
#if DEBUG
    NSLog(
            "MWX SceneScript VM: ownerDomain=failed failure=%@ code=%@ fallback=current-frame-lower-priority",
            String(describing: failure), failure.code
        )
#endif
        let vectorProgram = SceneScriptVectorProgram.compileNonPass(
            domain: nil,
            descriptor: authoredDescriptor,
            projection: vectorProjection,
            userPropertyDefinitions: userPropertyDefinitions,
            generation: generation,
            budget: budget
        )
        let vectorFailures = Dictionary(uniqueKeysWithValues:
            expectedVectorTargets.map { ($0, failure) }
        )
        let scalarFailures = Dictionary(uniqueKeysWithValues:
            expectedScalarTargets.map { ($0, failure) }
        )
        let stringFailures = Dictionary(uniqueKeysWithValues:
            expectedStringTargets.map { ($0, failure) }
        )
        let cursorFailures = Dictionary(uniqueKeysWithValues:
            expectedCursorTargets.map { ($0, failure) }
        )
        let report = SceneScriptQuickJSProgramConstructionReport(
            expectedVectorTargets: expectedVectorTargets,
            instantiatedVectorTargets: [],
            vectorFailures: vectorFailures,
            expectedScalarTargets: expectedScalarTargets,
            instantiatedScalarTargets: [],
            scalarFailures: scalarFailures,
            expectedStringTargets: expectedStringTargets,
            instantiatedStringTargets: [],
            stringFailures: stringFailures,
            expectedCursorTargets: expectedCursorTargets,
            instantiatedCursorTargets: [],
            cursorFailures: cursorFailures
        )
        return .init(
            domain: nil,
            vectorProgram: vectorProgram,
            cursorProgram: SceneScriptCursorProgram.compile(
                domain: nil,
                descriptor: authoredDescriptor,
                scriptBindings: scriptBindings,
                generation: generation,
                budget: budget
            ),
            scalarProgram: .unavailable(generation: generation),
            stringProgram: SceneScriptStringProgram.compile(
                domain: nil,
                descriptor: runtimeDescriptor,
                scriptBindings: scriptBindings,
                timelineTargets: timelineTargets,
                excludedTargets: stringExcludedTargets,
                userPropertyDefinitions: userPropertyDefinitions,
                generation: generation,
                budget: budget
            ),
            vectorPassCompilation: .init(
                requestedTargets: admittedVectorPassTargets,
                instantiatedTargets: [],
                failures: Dictionary(uniqueKeysWithValues:
                    admittedVectorPassTargets.map { ($0, failure) }
                )
            ),
            constructionReport: report
        )
    }

    private static func valid<Identity: Hashable>(
        _ requested: Set<Identity>,
        _ instantiated: Set<Identity>,
        _ failures: [Identity: SceneScriptScalarRuntimeFailure],
        _ deferred: Set<Identity>
    ) -> Bool {
        let failed = Set(failures.keys)
        return instantiated.isDisjoint(with: failed)
            && instantiated.isDisjoint(with: deferred)
            && failed.isDisjoint(with: deferred)
            && instantiated.union(failed).union(deferred) == requested
    }

    private static func typedFailure(_ error: Error) ->
        SceneScriptScalarRuntimeFailure {
        (error as? SceneScriptScalarRuntimeFailure)
            ?? .invalidArgument(String(describing: error))
    }

    private static func domainFatalFailure<Identity: Hashable>(
        _ failures: [Identity: SceneScriptScalarRuntimeFailure]
    ) -> SceneScriptScalarRuntimeFailure? {
        failures.values.first {
            if case .memoryExceeded = $0 { return true }
            return false
        }
    }

    private static func record<Identity: Hashable>(
        _ additions: [Identity: SceneScriptScalarRuntimeFailure],
        family: String,
        failures: inout [Identity: SceneScriptScalarRuntimeFailure],
        rejected: inout Set<Identity>
    ) {
        for (identity, failure) in additions {
#if DEBUG
        NSLog(
                "MWX SceneScript VM: family=%@ ownerConstruction=failed identity=%@ failure=%@ code=%@ fallback=current-frame-lower-priority",
                family,
                String(describing: identity),
                String(describing: failure),
                failure.code
            )
#endif
        }
        failures.merge(additions, uniquingKeysWith: { first, _ in first })
        rejected.formUnion(additions.keys)
    }
}
