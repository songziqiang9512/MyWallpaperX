import Foundation

/// 把编译好的 Timeline 接到每帧的动态值求值上。
///
/// 求值发生在 host 层而不是 `SceneEvaluationTransaction` 内部：Timeline 只依赖
/// 绝对 scene time，对所有 surface 同值，算一次即可；transaction 仍按 surface 独立提交。
nonisolated enum SceneTimelineRuntime {
    /// Timeline target 必须出现在 definitions 里，否则 `SceneDynamicSnapshotResolver`
    /// 会判 `unknownTarget` 丢弃。
    ///
    /// 同一 target 两边都声明时只保留 property 那份：definition 只提供值类型和作者基值，
    /// 两边本就同源，重复反而会触发 resolver 的 `duplicateDefinition` 把该 target 整个
    /// 丢掉。真正的取值优先级由 `SceneDynamicSource` 决定（timeline 高于 userProperty）。
    nonisolated static func mergedDefinitions(
        propertyDefinitions: [SceneDynamicTargetDefinition],
        timelineProgram: SceneTimelineProgram
    ) -> [SceneDynamicTargetDefinition] {
        guard !timelineProgram.bindings.isEmpty else { return propertyDefinitions }
        let existing = Set(propertyDefinitions.map(\.target))
        return propertyDefinitions + timelineProgram.bindings.compactMap { binding in
            existing.contains(binding.target) ? nil : binding.definition
        }
    }

    /// 求出该 scene time 下全部 Timeline 的值。
    nonisolated static func values(
        program: SceneTimelineProgram,
        sceneTime: Double
    ) -> [SceneDynamicTarget: SceneDynamicValue] {
        program.bindings.reduce(into: [:]) { values, binding in
            guard let value = value(of: binding, sceneTime: sceneTime) else { return }
            values[binding.target] = value
        }
    }

    /// lane 值按 target 的声明类型装箱。编译期已保证 lane 数与类型一致，这里只兜底。
    private nonisolated static func value(
        of binding: SceneTimelineBinding,
        sceneTime: Double
    ) -> SceneDynamicValue? {
        if binding.animation.lanes.isEmpty { return binding.definition.authoredValue }
        let frame = SceneTimelineEvaluator.framePosition(of: binding.animation, sceneTime: sceneTime)
        return value(of: binding, atFrame: frame)
    }

    nonisolated static func value(
        of binding: SceneTimelineBinding,
        elapsedFrames: Double
    ) -> SceneDynamicValue? {
        if binding.animation.lanes.isEmpty { return binding.definition.authoredValue }
        let frame = SceneTimelineEvaluator.framePosition(of: binding.animation, elapsedFrames: elapsedFrames)
        return value(of: binding, atFrame: frame)
    }

    private nonisolated static func value(
        of binding: SceneTimelineBinding,
        atFrame frame: Double
    ) -> SceneDynamicValue? {
        let lanes = SceneTimelineEvaluator.sampledLanes(of: binding.animation, atFrame: frame)
        let value: SceneDynamicValue
        switch (binding.definition.valueType, lanes.count) {
        case (.scalar, 1): value = .scalar(lanes[0])
        case (.vector2, 2): value = .vector2(lanes[0], lanes[1])
        case (.vector3, 3): value = .vector3(lanes[0], lanes[1], lanes[2])
        case (.vector4, 4): value = .vector4(lanes[0], lanes[1], lanes[2], lanes[3])
        default: return nil
        }
        guard value.isFinite else { return nil }
        guard binding.composition == .additive else { return value }

        let sum: SceneDynamicValue
        switch (binding.definition.authoredValue, value) {
        case let (.scalar(a), .scalar(x)): sum = .scalar(a + x)
        case let (.vector2(a, b), .vector2(x, y)): sum = .vector2(a + x, b + y)
        case let (.vector3(a, b, c), .vector3(x, y, z)): sum = .vector3(a + x, b + y, c + z)
        case let (.vector4(a, b, c, d), .vector4(x, y, z, w)):
            sum = .vector4(a + x, b + y, c + z, d + w)
        default: return nil
        }
        return sum.isFinite ? sum : nil
    }
}
