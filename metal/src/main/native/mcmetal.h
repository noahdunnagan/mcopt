// Shared between mcmetal.m (the backend), mcterrain.m (terrain culling) and mcprobe.m (the debug visibility probe).
#import <Metal/Metal.h>

@protocol CAMetalDrawable;

// The drawable's copy/present pass, encoded in its own Metal 4 command buffer (the frame's own command buffer still
// uses the classic encoder in this stage of the port). The frame's command buffer signals the shared event and the MTL4
// queue waits on it, so the copy reads the finished frame; signalDrawable then hands the drawable over and present shows it.
typedef struct {
	id<MTL4CommandQueue> queue;
	id<MTL4CommandAllocator> alloc;
	id<MTL4ArgumentTable> table;
	MTL4RenderPassDescriptor *pass;  // kept: the drawable's texture changes per frame, everything else doesn't
	MTL4CommitOptions *options;  // one, reused: the feedback handler is added per commit (a commit consumes them)
	id<MTLSharedEvent> event;
	id<MTLResidencySet> residency;
	id<MTLTexture> residentSrc;  // the last copy source added to the residency set
	uint64_t value;
	int enabled;
} Present4;

// The frame's completion as Java sees it (the long handle mc_enc_commit returns): the frame's own command buffer and, when
// the Metal 4 present path encoded one, the copy/present command buffer after it. Waiting on the handle waits on both, so
// the game reuses the frame texture and the drawable only after the copy has read them (the bug vsync-off exposed).
// An object (not a struct: Java owns the handle and calls mc_release on it in MetalEncoder.retire).
@interface MCFrameDone : NSObject {
@public
	dispatch_group_t group;
	double start, end;
}
@end

typedef struct {
	id<MTLDevice> device;
	id<MTLCommandQueue> queue;
	Present4 present4;
	id<MTLLibrary> builtins;
	id<MTLRenderPipelineState> present;  // flips the frame into the drawable (same row order as GL/Vulkan)
	id<MTLSamplerState> presentSampler;
	NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *clearPipelines;  // keyed by attachment formats
	id<MTLDepthStencilState> depthWrite, depthKeep;
	id<MTLBuffer> fanIndices;  // {0, k+1, k+2} per triangle: Metal has no fans, so they're drawn as indexed triangle lists
} Ctx;

#define MAX_COLORS 8

typedef struct {
	Ctx *ctx;
	id<MTLCommandBuffer> cmd;
	id<MTLBlitCommandEncoder> blit;
	// Stays open after mc_render_end: if the next pass draws to the same attachments without clearing, it continues in this
	// encoder, which on a tile GPU saves a full store + load of every attachment. Anything else encoded ends it first.
	id<MTLRenderCommandEncoder> render;
	id<MTLTexture> colors[MAX_COLORS];  // attachments of `render`, compared by identity only
	id<MTLTexture> depth;
	int colorCount;
	int width, height;  // of `render`'s viewport
	// Attachments whose contents died while `render` was open (the game cleared them): bit i = color i, bit 8 = depth.
	// Their store actions are decided at endEncoding, so dead ones are never written back to memory.
	unsigned dead;
	id<MTLBuffer> indexBuffer;
	MTLIndexType indexType;
	int indexSize;
	MTLPrimitiveType primitive;
	id<MTLCounterSampleBuffer> samples;  // set only while profiling: 4 timestamps per render encoder (vertex start/end, fragment start/end)
	int sampleCount;
	id sampleEnc[512];  // the encoder log (-Dmcopt.own.int.encLog): each profiled group's encoder (retained until mc_profile_labels)
	char sampleKind[512];
	char sampleInfo[512][48];  // render groups: target size, load and store actions
	int renderGroup;
	// Terrain culling only: a command buffer committed right before the frame's `cmd` (neither is enqueued earlier, so the
	// queue runs pre first), so work recorded into it mid-frame (geometry uploads, culling) still runs on the GPU before
	// anything in `cmd`. Opened by the frame's first use (mc_pre), so a frame without any has no second command buffer.
	// Nothing else orders them, on purpose: every buffer of pre's that `cmd` uses is bound or declared with useResource, so
	// hazard tracking orders those accesses, and a queue reports completions in order, so cmd's completion (what fences and
	// frame pacing wait on) implies pre's. An event between them would also wait for all older work on the queue, i.e. the
	// previous frame, and frames would stop overlapping.
	id<MTLCommandBuffer> pre;
	id<MTLBlitCommandEncoder> preBlit;
	id<MTLComputeCommandEncoder> preCompute;
	unsigned renderSerial;  // bumped for every render encoder opened (the native shading pipeline tells encoders apart by it)
	// opt-in (-Dmcopt.cpu.pass): mc_render_begin's pass descriptor, kept and reset instead of made per pass; the color
	// attachments it may still name (cpuPassColors), and whether profiling put a sample buffer on it.
	MTLRenderPassDescriptor *cpuPassDesc;
	int cpuPassColors, cpuPassSampled;
	// opt-in (-Dmcopt.cpu.cmdAhead): the next frame's command buffer, made on a background queue right after a commit;
	// cmd() takes it (waiting for it if it isn't made yet) instead of making one on the render thread.
	id<MTLCommandBuffer> cpuNext;
	dispatch_semaphore_t cpuNextReady;
	int cpuNextPending;
	// (mc_tl_restart) the open render encoder's depth was cleared at open (to tlDepthClearValue), and
	// whether anything in it wrote depth since (a pipeline whose depth state writes, an in-place depth clear)
	int tlDepthCleared, tlDepthWritten;
	float tlDepthClearValue;
	// Metal 4: mc_present stashes the drawable and its source here; mc_enc_commit encodes and submits the copy pass after
	// committing the frame's command buffer (which signals the event the copy waits on).
	id<CAMetalDrawable> presentDrawable;
	id<MTLTexture> presentSrc;
	double presentEncodedAt;
	int presentPending;
} Enc;

id<MTLCommandBuffer> mc_pre(Enc *enc);
id<MTLComputeCommandEncoder> mc_pre_compute(Enc *enc);
// A compute encoder on command buffer c; while a submit is profiled (-Dmcopt.metal.trace) its start and end are sampled into the
// "vertex" slots of a group of 4, so it shows in the per-encoder GPU profile as an encoder with no fragment stage.
id<MTLComputeCommandEncoder> mc_profiled_compute(Enc *enc, id<MTLCommandBuffer> c, MTLDispatchType type);
id<MTLBlitCommandEncoder> mc_profiled_blit(Enc *enc, id<MTLCommandBuffer> c);
// The profile group of the last compute encoder mc_profiled_compute made (-1: not profiled).
int mc_last_compute_group(void);
void mc_pre_end_encoders(Enc *enc);
id<MTLComputeCommandEncoder> mc_render_suspend(Enc *enc);
id<MTLBlitCommandEncoder> mc_blit(Enc *enc);  // the frame's blit encoder, ending any open render encoder (shaderpack runtime)
void mc_set_rp_log(int on);
id<MTLCommandBuffer> mc_frame_cmd(Enc *enc);  // the frame's command buffer with no encoder open (native shading pipeline)
void mc_render_resume(Enc *enc, id<MTLComputeCommandEncoder> compute);
