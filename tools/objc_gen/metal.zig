//! What `zig build generate` wraps from Metal, and the corner of
//! QuartzCore that shows Metal on screen. The result is
//! `src/metal/generated.zig`.
//!
//! Most of Metal is protocols, not classes: a device, a command queue, a
//! texture are each "some object conforming to `MTLDevice`". Each listed
//! protocol gets a wrapper struct just like a class does, and
//! `id<MTLDevice>` anywhere becomes `Device`.

pub const framework = "Metal";
pub const imports = [_][]const u8{ "Metal/Metal.h", "QuartzCore/QuartzCore.h" };
pub const prefixes = [_][]const u8{ "MTL", "CA" };
/// The frameworks whose `extern` constants and C functions are generated.
pub const frameworks = [_][]const u8{ "Metal", "QuartzCore" };

pub const classes = [_][]const u8{
    // Describing work.
    "MTLRenderPassDescriptor",
    "MTLRenderPassAttachmentDescriptor",
    "MTLRenderPassColorAttachmentDescriptor",
    "MTLRenderPassColorAttachmentDescriptorArray",
    "MTLRenderPassDepthAttachmentDescriptor",
    "MTLRenderPassStencilAttachmentDescriptor",
    "MTLRenderPipelineDescriptor",
    "MTLRenderPipelineColorAttachmentDescriptor",
    "MTLRenderPipelineColorAttachmentDescriptorArray",
    "MTLComputePipelineDescriptor",
    "MTLVertexDescriptor",
    "MTLVertexAttributeDescriptor",
    "MTLVertexAttributeDescriptorArray",
    "MTLVertexBufferLayoutDescriptor",
    "MTLVertexBufferLayoutDescriptorArray",
    "MTLDepthStencilDescriptor",
    "MTLStencilDescriptor",
    "MTLSamplerDescriptor",
    "MTLTextureDescriptor",
    "MTLCompileOptions",
    // Showing it.
    "CALayer",
    "CAMetalLayer",
    "CADisplayLink",
};

pub const protocols = [_][]const u8{
    "MTLDevice",
    "MTLCommandQueue",
    "MTLCommandBuffer",
    "MTLCommandEncoder",
    "MTLRenderCommandEncoder",
    "MTLComputeCommandEncoder",
    "MTLBlitCommandEncoder",
    "MTLResource",
    "MTLBuffer",
    "MTLTexture",
    "MTLLibrary",
    "MTLFunction",
    "MTLRenderPipelineState",
    "MTLComputePipelineState",
    "MTLDepthStencilState",
    "MTLSamplerState",
    "MTLDrawable",
    "CAMetalDrawable",
};

pub const structs = [_][]const u8{
    "MTLClearColor",
    "MTLViewport",
    "MTLScissorRect",
    "MTLOrigin",
    "MTLSize",
    "MTLRegion",
    "MTLSizeAndAlign",
    "MTLResourceID",
    "MTLTextureSwizzleChannels",
    "MTLAccelerationStructureSizes",
    "CATransform3D",
    "CAFrameRateRange",
};

/// Protocols whose methods go to every listed class that adopts them. Listed, not taken whole,
/// because some are of no use here (`NSCoding`) and some are huge (`NSAccessibility`). List only
/// ones whose methods are required: an optional one may not be there to call.
pub const adopted = [_][]const u8{
    "CAMediaTiming",
};

pub const enums = [_][]const u8{
    "MTLPixelFormat",
    "MTLLoadAction",
    "MTLStoreAction",
    "MTLStoreActionOptions",
    "MTLPrimitiveType",
    "MTLIndexType",
    "MTLVertexFormat",
    "MTLVertexStepFunction",
    "MTLResourceOptions",
    "MTLStorageMode",
    "MTLCPUCacheMode",
    "MTLHazardTrackingMode",
    "MTLPurgeableState",
    "MTLTextureType",
    "MTLTextureUsage",
    "MTLTextureCompressionType",
    "MTLTextureSwizzle",
    "MTLCompareFunction",
    "MTLStencilOperation",
    "MTLCullMode",
    "MTLWinding",
    "MTLTriangleFillMode",
    "MTLDepthClipMode",
    "MTLBlendFactor",
    "MTLBlendOperation",
    "MTLColorWriteMask",
    "MTLPrimitiveTopologyClass",
    "MTLSamplerMinMagFilter",
    "MTLSamplerMipFilter",
    "MTLSamplerAddressMode",
    "MTLSamplerBorderColor",
    "MTLCommandBufferStatus",
    "MTLCommandBufferErrorOption",
    "MTLDispatchType",
    "MTLFunctionType",
    "MTLLanguageVersion",
    "MTLLibraryType",
    "MTLLibraryOptimizationLevel",
    "MTLCompileSymbolVisibility",
    "MTLMathMode",
    "MTLMathFloatingPointFunctions",
    "MTLGPUFamily",
    "MTLDeviceLocation",
    "MTLReadWriteTextureTier",
    "MTLArgumentBuffersTier",
    "MTLSparsePageSize",
    "MTLSparseTextureRegionAlignmentMode",
    "MTLCounterSamplingPoint",
    "MTLMultisampleDepthResolveFilter",
    "MTLMultisampleStencilResolveFilter",
    "MTLVisibilityResultMode",
    "MTLRenderStages",
    "MTLBarrierScope",
    "MTLResourceUsage",
    "MTLBlitOption",
    "MTLShaderValidation",
    "MTLPipelineOption",
    "MTLIOCompressionMethod",
    "MTLForwardProgressUsage",
    "MTLVisibilityResultType",
    "MTLTessellationPartitionMode",
    "MTLTessellationFactorStepFunction",
    "MTLTessellationFactorFormat",
    "MTLTessellationControlPointIndexType",
    "MTLSamplerReductionMode",
    "MTLFloatingPointConversionRoundingMode",
    "MTLContentionRelief",
    "MTLTextureSparseTier",
    "MTLBufferSparseTier",
    "MTLTensorPlaneType",
    "MTLStages",
    "MTLPatchType",
    "MTLFunctionOptions",
    "MTLFeatureSet",
    "MTL4CounterHeapType",
    "CAEdgeAntialiasingMask",
    "CACornerMask",
    "CAAutoresizingMask",
};

/// Typedefs of integers whose values are `static` constants, not an enum, such as
/// `NSModalResponse`. Each is generated as an enum of those constants.
pub const integers = [_][]const u8{};

/// Typedefs of `NSString *` whose values are constants, such as `NSAccessibilityRole`: the typedef,
/// and what each constant's name has before and after its own part. Each is generated as a type of
/// its own, with a function for each constant.
pub const strings = [_][3][]const u8{};

/// Classes that another manifest generates, and how to spell their wrappers in this one's file.
pub const external = [_][2][]const u8{};

/// Categories of listed classes whose own names no prefix covers, which clang has to be asked for.
pub const categories = [_][]const u8{};
