import Metal

nonisolated extension SceneGraphRenderTargetPlan.TextureFormat {
    nonisolated var metalPixelFormat: MTLPixelFormat {
        switch self {
        case .r8:
            .r8Unorm
        case .rg88:
            .rg8Unorm
        case .r16f:
            .r16Float
        case .rg1616f:
            .rg16Float
        case .rgbaBackbuffer:
            .bgra8Unorm
        case .rgba8888:
            .rgba8Unorm
        case .rgba16f:
            .rgba16Float
        }
    }
}
