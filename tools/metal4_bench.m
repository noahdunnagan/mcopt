// Metal 4 vs Metal 3 encode benchmark — the frame shape of mcopt's own renderer:
// 8 render passes x 180 draws = 1440 draws/frame, per draw: vertex buffer (varying offset),
// uniform buffer (varying offset), atlas texture, sampler. Metal 4 replaces the four
// encoder bind calls with four writes into one MTL4ArgumentTable plus one setArgumentTable
// per pass; the index buffer moves into the draw call as an MTLGPUAddress.
//
// clang -fno-objc-arc -O2 -Wall -arch arm64 -mmacosx-version-min=26.0 \
//   -framework Metal -framework Foundation -framework QuartzCore -framework CoreVideo \
//   -o m4bench metal4_bench.m && ./m4bench
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#include <time.h>
#include <string.h>
#include <stdlib.h>
#include <math.h>

static const int W = 1920, H = 1080;
static const int PASSES = 8, DRAWS_PER_PASS = 180;
static const int DRAWS = PASSES * DRAWS_PER_PASS;
static const int WARMUP = 60, FRAMES = 300, INFLIGHT = 3;
static const size_t VB_STRIDE = 32;      // pos.xy, uv.xy, color.rgba
static const size_t UNI_STRIDE = 256;    // keeps every offset 256-aligned, like mcopt's ring

static uint64_t now_ns(void) {
	struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t) t.tv_sec * 1000000000ull + (uint64_t) t.tv_nsec;
}
static int cmp_u64(const void *a, const void *b) {
	uint64_t x = *(const uint64_t *) a, y = *(const uint64_t *) b;
	return x < y ? -1 : x > y;
}

static NSString *const kMSL = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VIn { float2 pos; float2 uv; float4 col; };\n"
"struct U { float4x4 mvp; float4 tint; };\n"
"struct VOut { float4 pos [[position]]; float2 uv; float4 col; };\n"
"vertex VOut v_main(const device VIn *v [[buffer(0)]], constant U &u [[buffer(1)]], uint vid [[vertex_id]]) {\n"
"    VIn a = v[vid];\n"
"    VOut o; o.pos = u.mvp * float4(a.pos, 0.0, 1.0); o.uv = a.uv; o.col = a.col * u.tint;\n"
"    return o;\n"
"}\n"
"fragment float4 f_main(VOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    return t.sample(s, in.uv) * in.col;\n"
"}\n";

typedef struct {
	id<MTLDevice> dev;
	id<MTLTexture> color, depth, atlas;
	id<MTLSamplerState> smp;
	id<MTLRenderPipelineState> pso;
	id<MTLDepthStencilState> ds;
	id<MTLBuffer> vb, uni, idx;
} Res;

static double gpuMs3, gpuMs4;
static int gAtStride = 1;  // 0: bind the vertex buffer by address only (the pipeline bakes the stride)
static long gpuN3, gpuN4;

static id<MTLTexture> newTex(id<MTLDevice> dev, MTLPixelFormat fmt, MTLTextureUsage use, MTLStorageMode storage) {
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:W height:H mipmapped:NO];
	d.usage = use; d.storageMode = storage;
	return [dev newTextureWithDescriptor:d];
}

static BOOL build(Res *r, char *err, size_t cap) {
	NSString *src = kMSL;
	NSError *e = nil;
	id<MTLLibrary> lib = [r->dev newLibraryWithSource:src options:nil error:&e];
	if (!lib) { snprintf(err, cap, "MSL: %s", e.localizedDescription.UTF8String); return NO; }

	MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
	vd.attributes[0].format = MTLVertexFormatFloat2; vd.attributes[0].offset = 0;  vd.attributes[0].bufferIndex = 0;
	vd.attributes[1].format = MTLVertexFormatFloat2; vd.attributes[1].offset = 8;  vd.attributes[1].bufferIndex = 0;
	vd.attributes[2].format = MTLVertexFormatFloat4; vd.attributes[2].offset = 16; vd.attributes[2].bufferIndex = 0;
	vd.layouts[0].stride = VB_STRIDE;
	vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;

	MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
	pd.vertexFunction = [lib newFunctionWithName:@"v_main"];
	pd.fragmentFunction = [lib newFunctionWithName:@"f_main"];
	pd.vertexDescriptor = vd;
	pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
	pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
	r->pso = [r->dev newRenderPipelineStateWithDescriptor:pd error:&e];
	if (!r->pso) { snprintf(err, cap, "PSO: %s", e.localizedDescription.UTF8String); return NO; }

	MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
	dd.depthCompareFunction = MTLCompareFunctionLess; dd.depthWriteEnabled = YES;
	r->ds = [r->dev newDepthStencilStateWithDescriptor:dd];

	MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
	sd.minFilter = MTLSamplerMinMagFilterNearest; sd.magFilter = MTLSamplerMinMagFilterNearest;
	sd.sAddressMode = MTLSamplerAddressModeClampToEdge; sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
	r->smp = [r->dev newSamplerStateWithDescriptor:sd];

	r->color = newTex(r->dev, MTLPixelFormatBGRA8Unorm, MTLTextureUsageRenderTarget, MTLStorageModeShared);
	r->depth = newTex(r->dev, MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget, MTLStorageModePrivate);

	MTLTextureDescriptor *ad = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
	ad.usage = MTLTextureUsageShaderRead; ad.storageMode = MTLStorageModeShared;
	r->atlas = [r->dev newTextureWithDescriptor:ad];
	uint32_t px[64 * 64];
	for (int i = 0; i < 64 * 64; i++) px[i] = 0xff000000u | (uint32_t) ((i * 2654435761u) >> 8);
	[r->atlas replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:px bytesPerRow:64 * 4];

	r->vb = [r->dev newBufferWithLength:DRAWS * 4 * VB_STRIDE options:MTLResourceStorageModeShared];
	float *v = (float *) r->vb.contents;
	for (int d = 0; d < DRAWS; d++) {
		float x = (float) (d % 48) * 40.0f, y = (float) (d / 48) * 34.0f;
		float quad[4][8] = {
			{x, y, 0, 0, 1, 1, 1, 1}, {x + 32, y, 1, 0, 1, 1, 1, 1},
			{x + 32, y + 28, 1, 1, 1, 1, 1, 1}, {x, y + 28, 0, 1, 1, 1, 1, 1},
		};
		memcpy(v + d * 4 * 8, quad, sizeof quad);
	}
	r->uni = [r->dev newBufferWithLength:DRAWS * UNI_STRIDE options:MTLResourceStorageModeShared];
	float *u = (float *) r->uni.contents;
	float mvp[16] = {2.0f / W, 0, 0, 0, 0, -2.0f / H, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1};
	for (int d = 0; d < DRAWS; d++) {
		float *o = u + d * (UNI_STRIDE / 4);
		memcpy(o, mvp, sizeof mvp);
		o[20] = 1.0f; o[21] = 1.0f; o[22] = 1.0f; o[23] = 1.0f;
	}
	r->idx = [r->dev newBufferWithLength:12 options:MTLResourceStorageModeShared];
	uint16_t ind[6] = {0, 1, 2, 2, 3, 0};
	memcpy(r->idx.contents, ind, sizeof ind);
	return YES;
}

static void passDesc4(MTL4RenderPassDescriptor *d, Res *r, BOOL clear) {
	d.colorAttachments[0].texture = r->color;
	d.colorAttachments[0].loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
	d.colorAttachments[0].storeAction = MTLStoreActionStore;
	d.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
	d.depthAttachment.texture = r->depth;
	d.depthAttachment.loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
	d.depthAttachment.storeAction = MTLStoreActionDontCare;
	d.depthAttachment.clearDepth = 1.0;
	d.renderTargetWidth = W;
	d.renderTargetHeight = H;
}

static void passDesc(MTLRenderPassDescriptor *d, Res *r, BOOL clear) {
	d.colorAttachments[0].texture = r->color;
	d.colorAttachments[0].loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
	d.colorAttachments[0].storeAction = MTLStoreActionStore;
	d.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
	d.depthAttachment.texture = r->depth;
	d.depthAttachment.loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
	d.depthAttachment.storeAction = MTLStoreActionDontCare;
	d.depthAttachment.clearDepth = 1.0;
}

// ---- Metal 3 ----
static uint64_t mtl3Frame(Res *r, id<MTLCommandQueue> q, dispatch_semaphore_t inflight) {
	@autoreleasepool {
		id<MTLCommandBuffer> cb = [q commandBuffer];
		[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
			gpuMs3 += (done.GPUEndTime - done.GPUStartTime) * 1000.0; gpuN3++;
			dispatch_semaphore_signal(inflight);
		}];
		uint64_t t0 = now_ns();
		for (int p = 0; p < PASSES; p++) {
			MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
			passDesc(rp, r, p == 0);
			id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
			[e setRenderPipelineState:r->pso];
			[e setDepthStencilState:r->ds];
			[e setCullMode:MTLCullModeBack];
			[e setFrontFacingWinding:MTLWindingCounterClockwise];
			for (int i = 0; i < DRAWS_PER_PASS; i++) {
				int d = p * DRAWS_PER_PASS + i;
				[e setVertexBuffer:r->vb offset:d * 4 * VB_STRIDE atIndex:0];
				[e setVertexBuffer:r->uni offset:d * UNI_STRIDE atIndex:1];
				[e setFragmentTexture:r->atlas atIndex:0];
				[e setFragmentSamplerState:r->smp atIndex:0];
				[e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16
					indexBuffer:r->idx indexBufferOffset:0];
			}
			[e endEncoding];
		}
		[cb commit];
		uint64_t t1 = now_ns();
		return t1 - t0;
	}
}

// ---- Metal 4 ----
static uint64_t mtl4Frame(Res *r, id<MTL4CommandQueue> q, id<MTL4CommandAllocator> alloc, id<MTL4CommandBuffer> cb,
                          id<MTL4ArgumentTable> at, id<MTLResidencySet> res, MTL4CommitOptions *opts, dispatch_semaphore_t inflight) {
	@autoreleasepool {
		[alloc reset];
		[cb beginCommandBufferWithAllocator:alloc];
		[cb useResidencySet:res];
		uint64_t t0 = now_ns();
		for (int p = 0; p < PASSES; p++) {
			MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
			passDesc4(rp, r, p == 0);
			id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
			[e setRenderPipelineState:r->pso];
			[e setDepthStencilState:r->ds];
			[e setCullMode:MTLCullModeBack];
			[e setFrontFacingWinding:MTLWindingCounterClockwise];
			[e setArgumentTable:at atStages:MTLRenderStageVertex | MTLRenderStageFragment];
			for (int i = 0; i < DRAWS_PER_PASS; i++) {
				int d = p * DRAWS_PER_PASS + i;
				if (gAtStride) [at setAddress:(r->vb.gpuAddress + d * 4 * VB_STRIDE) attributeStride:VB_STRIDE atIndex:0];
				else [at setAddress:(r->vb.gpuAddress + d * 4 * VB_STRIDE) atIndex:0];
				[at setAddress:(r->uni.gpuAddress + d * UNI_STRIDE) atIndex:1];
				[at setTexture:r->atlas.gpuResourceID atIndex:0];
				[at setSamplerState:r->smp.gpuResourceID atIndex:0];
				[e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16
					indexBuffer:(r->idx.gpuAddress + 0) indexBufferLength:12];
			}
			[e endEncoding];
		}
		[cb endCommandBuffer];
		[opts addFeedbackHandler:^(id<MTL4CommitFeedback> fb) {
			gpuMs4 += (fb.GPUEndTime - fb.GPUStartTime) * 1000.0; gpuN4++;
			dispatch_semaphore_signal(inflight);
		}];
		[q commit:&cb count:1 options:opts];
		uint64_t t1 = now_ns();
		return t1 - t0;
	}
}

static uint64_t *run3(Res *r, uint64_t *out) {
	id<MTLCommandQueue> q = [r->dev newCommandQueue];
	dispatch_semaphore_t inflight = dispatch_semaphore_create(INFLIGHT);
	for (int i = 0; i < WARMUP; i++) { mtl3Frame(r, q, inflight); dispatch_semaphore_wait(inflight, DISPATCH_TIME_FOREVER); }
	for (int i = 0; i < FRAMES; i++) {
		out[i] = mtl3Frame(r, q, inflight);
		dispatch_semaphore_wait(inflight, DISPATCH_TIME_FOREVER);
	}
	return out;
}

static uint64_t *run4(Res *r, uint64_t *out, id<MTLResidencySet> res) {
	id<MTL4CommandQueue> q = [r->dev newMTL4CommandQueue];
	dispatch_semaphore_t inflight = dispatch_semaphore_create(INFLIGHT);
	id<MTL4CommandAllocator> allocs[INFLIGHT];
	id<MTL4CommandBuffer> cbs[INFLIGHT];
	for (int i = 0; i < INFLIGHT; i++) { allocs[i] = [r->dev newCommandAllocator]; cbs[i] = [r->dev newCommandBuffer]; }
	MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
	ad.maxBufferBindCount = 2; ad.maxTextureBindCount = 1; ad.maxSamplerStateBindCount = 1;
	ad.supportAttributeStrides = gAtStride != 0; ad.initializeBindings = YES;
	id<MTL4ArgumentTable> at = [r->dev newArgumentTableWithDescriptor:ad error:nil];
	MTL4CommitOptions *opts = [MTL4CommitOptions new];
	for (int i = 0; i < WARMUP; i++) {
		int s = i % INFLIGHT;
		mtl4Frame(r, q, allocs[s], cbs[s], at, res, opts, inflight);
		dispatch_semaphore_wait(inflight, DISPATCH_TIME_FOREVER);
	}
	for (int i = 0; i < FRAMES; i++) {
		int s = i % INFLIGHT;
		out[i] = mtl4Frame(r, q, allocs[s], cbs[s], at, res, opts, inflight);
		dispatch_semaphore_wait(inflight, DISPATCH_TIME_FOREVER);
	}
	return out;
}

static void stats(const char *name, uint64_t *v, int n) {
	uint64_t *c = malloc(sizeof(uint64_t) * n);
	memcpy(c, v, sizeof(uint64_t) * n);
	qsort(c, n, sizeof(uint64_t), cmp_u64);
	double sum = 0;
	for (int i = 0; i < n; i++) sum += (double) c[i];
	printf("%-30s p50 %7.2f ms  p95 %7.2f ms  mean %7.2f ms  p99 %7.2f ms\n", name,
		c[n / 2] / 1e6, c[(int) (n * 0.95)] / 1e6, sum / n / 1e6, c[(int) (n * 0.99)] / 1e6);
	free(c);
}

int main(int argc, const char **argv) {
	setbuf(stdout, NULL);
	int mode = argc > 1 ? atoi(argv[1]) : 0;  // 1 = MTL3 only, 2 = MTL4 only, 3 = MTL4 without attribute strides
	if (mode == 3) gAtStride = 0;
	@autoreleasepool {
		Res r; memset(&r, 0, sizeof r);
		r.dev = MTLCreateSystemDefaultDevice();
		if (!r.dev) { printf("no Metal device\n"); return 1; }
		BOOL m4 = [r.dev supportsFamily:MTLGPUFamilyMetal4];
		printf("device: %s | cores %lu | metal4=%d\n", r.dev.name.UTF8String,
			(unsigned long) r.dev.maxThreadsPerThreadgroup.width, (int) m4);
		if (!m4) { printf("MTLGPUFamilyMetal4 not supported: nothing to compare\n"); return 2; }
		char err[512] = {0};
		if (!build(&r, err, sizeof err)) { printf("build failed: %s\n", err); return 3; }

		MTLResidencySetDescriptor *rd = [MTLResidencySetDescriptor new];
		rd.initialCapacity = 8;
		id<MTLResidencySet> res = [r.dev newResidencySetWithDescriptor:rd error:nil];
		[res addAllocation:r.color]; [res addAllocation:r.depth]; [res addAllocation:r.atlas];
		[res addAllocation:r.vb]; [res addAllocation:r.uni]; [res addAllocation:r.idx];
		[res commit];

		uint64_t *a = calloc(FRAMES, sizeof(uint64_t)), *b = calloc(FRAMES, sizeof(uint64_t));
		printf("%d passes x %d draws = %d draws/frame, %d frames measured\n", PASSES, DRAWS_PER_PASS, DRAWS, FRAMES);
		if (mode != 2) { printf("mtl3 start\n"); run3(&r, a); printf("mtl3 done\n"); }
		if (mode != 1) { printf("mtl4 start\n"); run4(&r, b, res); printf("mtl4 done\n"); }
		double gpu3 = gpuN3 ? gpuMs3 / gpuN3 : 0, gpu4 = gpuN4 ? gpuMs4 / gpuN4 : 0;
		if (mode != 2 && mode != 3) stats("MTL3 encode CPU/frame", a, FRAMES);
		if (mode != 1) stats(gAtStride ? "MTL4 encode CPU/frame" : "MTL4 (no stride) CPU/frame", b, FRAMES);
		printf("%-30s %7.3f ms/frame\n", "MTL3 GPU", gpu3);
		printf("%-30s %7.3f ms/frame\n", "MTL4 GPU", gpu4);

		// pixel identity: one frame through each path, same scene
		id<MTLCommandQueue> q3 = [r.dev newCommandQueue];
		dispatch_semaphore_t s3 = dispatch_semaphore_create(0);
		mtl3Frame(&r, q3, s3);
		dispatch_semaphore_wait(s3, DISPATCH_TIME_FOREVER);
		uint8_t *p3 = malloc(W * H * 4), *p4 = malloc(W * H * 4);
		[r.color getBytes:p3 bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];

		id<MTL4CommandQueue> q4 = [r.dev newMTL4CommandQueue];
		id<MTL4CommandAllocator> a4 = [r.dev newCommandAllocator];
		id<MTL4CommandBuffer> c4 = [r.dev newCommandBuffer];
		MTL4ArgumentTableDescriptor *adPix = [MTL4ArgumentTableDescriptor new];
		adPix.maxBufferBindCount = 2; adPix.maxTextureBindCount = 1; adPix.maxSamplerStateBindCount = 1;
		adPix.supportAttributeStrides = YES; adPix.initializeBindings = YES;
		id<MTL4ArgumentTable> at4 = [r.dev newArgumentTableWithDescriptor:adPix error:nil];
		dispatch_semaphore_t s4 = dispatch_semaphore_create(0);
		MTL4CommitOptions *o4 = [MTL4CommitOptions new];
		[o4 addFeedbackHandler:^(id<MTL4CommitFeedback> fb) { (void) fb; dispatch_semaphore_signal(s4); }];
		mtl4Frame(&r, q4, a4, c4, at4, res, o4, s4);
		dispatch_semaphore_wait(s4, DISPATCH_TIME_FOREVER);
		[r.color getBytes:p4 bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
		long diff = 0, maxd = 0;
		for (long i = 0; i < (long) W * H * 4; i++) {
			int dd = abs((int) p3[i] - (int) p4[i]);
			if (dd) { diff++; if (dd > maxd) maxd = dd; }
		}
		printf("%-30s %s (bytes differing %ld of %ld, max delta %ld)\n", "MTL3 vs MTL4 pixels",
			diff == 0 ? "identical" : "DIFFER", diff, (long) W * H * 4, maxd);
		free(p3); free(p4);
		return diff == 0 ? 0 : 4;
	}
}
