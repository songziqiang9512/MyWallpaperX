import simd

/// Projects MDAT bone-local attachment transforms through the exact animated
/// bone worlds used by skinning. Puppet model coordinates use the opposite Y
/// axis from Scene layer coordinates, so the same basis conjugation as the
/// static bind-frame reader is applied after composition.
nonisolated enum ScenePuppetAttachmentPoseProjection {
    nonisolated struct Prepared {
        // A renderer owns this projection for the whole prepared mesh.
        // Bone worlds remain frame inputs; author-local transforms do not.
        nonisolated private struct Binding {
            let boneIndex: Int
            let name: String
            let localFrame: simd_float4x4
        }
        private let rows: [Binding]
        let hasAttachments: Bool

        init(_ attachments: [SceneMdlPuppetAttachment]) {
            hasAttachments = !attachments.isEmpty
            rows = attachments.compactMap { attachment in
                guard attachment.isNamedBinding else { return nil }
                return Binding(
                    boneIndex: attachment.boneIndex,
                    name: attachment.name,
                    localFrame: ScenePuppetAttachmentPoseProjection.matrix(
                        columnMajor: attachment.modelLocalFrameColumnMajor
                    )
                )
            }
        }

        func frames(boneWorldMatrices: [simd_float4x4]) -> [String: simd_float4x4]? {
            guard !rows.isEmpty else { return [:] }
            var result: [String: simd_float4x4] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                guard boneWorldMatrices.indices.contains(row.boneIndex) else { return nil }
                let frame = ScenePuppetAttachmentPoseProjection.sceneFrame(
                    fromModelFrame: boneWorldMatrices[row.boneIndex] * row.localFrame
                )
                guard ScenePuppetAttachmentPoseProjection.isFinite(frame) else { return nil }
                result[row.name] = frame
            }
            return result
        }
    }

    private nonisolated static func matrix(
        columnMajor values: [Float]
    ) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4(values[0], values[1], values[2], values[3]),
            SIMD4(values[4], values[5], values[6], values[7]),
            SIMD4(values[8], values[9], values[10], values[11]),
            SIMD4(values[12], values[13], values[14], values[15])
        ))
    }

    private nonisolated static func sceneFrame(
        fromModelFrame modelFrame: simd_float4x4
    ) -> simd_float4x4 {
        let yAxis = simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1))
        return yAxis * modelFrame * yAxis
    }

    private nonisolated static func isFinite(_ matrix: simd_float4x4) -> Bool {
        finite(matrix.columns.0) && finite(matrix.columns.1)
            && finite(matrix.columns.2) && finite(matrix.columns.3)
    }

    private static func finite(_ v: SIMD4<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
    }
}
