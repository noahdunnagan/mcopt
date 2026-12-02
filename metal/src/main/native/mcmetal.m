// Thin C surface over Metal for the Java backend (called through java.lang.foreign).
// Objects cross the boundary as retained pointers; Java owns them and hands them back to mc_release.
// Built without ARC so ownership is explicit. Hot encoder calls allocate nothing, so they need no autorelease pool.
#include <stdatomic.h>
#import "mcmetal.h"
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/CABase.h>
#include <mach/mach_time.h>
#include <sys/event.h>
#include <math.h>
#include <os/lock.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

// The Metal 4 present path is opt-in: -Dmcopt.metal4=true (Java calls mc_metal4_on before mc_create) or MCOPT_METAL4=1.
// Its presentation and cross-queue ordering are not trustworthy enough to be the default yet; the classic in-frame path is.
static int metal4On, metal4Off;
void mc_metal4_on(void) { metal4On = 1; }
void mc_metal4_off(void) { metal4Off = 1; }
// -Dmcopt.metal4.frame=true (Java, before mc_create) or MCOPT_METAL4_FRAME=1: the backend's whole frame on Metal 4.
static int metal4Frame;
// The slot rotation (allocator + staging) and the frame counter are shared: the game creates command buffers from upload
// threads too, and two threads picking the same slot corrupts both command streams (lost texture uploads -> magenta atlas).
static os_unfair_lock m4SlotLock = OS_UNFAIR_LOCK_INIT;
static int metal4FrameLogged;  // (guards one-shot logs from the frame path)
// MCOPT_METAL4_LOG=1: once a second, what the frame path actually did (commits/presents/feedbacks/draws). Diagnosis only.
static int m4probeWanted(void) { static int on = -1; if (on < 0) { const char *e = getenv("MCOPT_METAL4_READBACK"); on = e && strcmp(e, "0") != 0; } return on; }
static long m4Frames, m4Commits, m4Presents, m4Feedbacks, m4Draws, m4Passes;
// Diagnostic: highest binding index the game used on each table, and per-family draw counts (argument tables have a fixed
// maximum; a bind past it is silently out of range and the draw then reads garbage).
static int m4MaxBuf = -1, m4MaxTex = -1;
static long m4DrawIndexed, m4DrawIndirect, m4DrawMulti;
static long m4NilPso, m4NilEnc;  // (draws dropped: no pipeline state or no encoder)
static int m4ClearLog;
static int m4Log;
// MCOPT_METAL4_READBACK=1: every N presents, copy a 32x32 centre block of the frame texture into a shared buffer and print
// its average colour. Tells "the world never reached the frame texture" from "the present pass never wrote the drawable".
// MCOPT_METAL4_DUMPTEX=1: once, copy the largest texture the game binds (the block atlas / GUI atlas) into a shared buffer
// and save it as PPM in the commit feedback. Tells whether the atlas upload worked (colourful) or not (uniform).
static id<MTLTexture> m4DumpTex[4];
static id<MTLBuffer> m4DumpBuf[4];
static int m4DumpPending, m4DumpCount;
static id<MTLBuffer> m4probeBuf; /* (allocated with the first frame path present) */
static id<MTLBuffer> m4passBuf;  /* same block, but copied from the last render pass's colour attachment */
static id<MTLTexture> m4lastPassTarget;
static int m4probePending;
static int m4passPending;
// MCOPT_METAL4_READBACK=2: dump a 512x288 block of the frame texture as PPM (uncompressed; view with any image tool).
static int m4probeDump(void) { static int on = -1; if (on < 0) { const char *e = getenv("MCOPT_METAL4_READBACK"); on = e ? atoi(e) : 0; } return on >= 2; }
static void m4probeDumpWrite(void) {
	if (!m4probeBuf) return;
	const int W = 512, H = 288;
	const uint8_t *p = m4probeBuf.contents;
	FILE *f = fopen("/tmp/m4-frame.ppm", "wb");
	if (!f) return;
	fprintf(f, "P6\n%d %d\n255\n", W, H);
	for (int i = 0; i < W * H; i++) {
		uint8_t rgb[3] = {p[i * 4], p[i * 4 + 1], p[i * 4 + 2]};  // (RGBA8 source)
		fwrite(rgb, 1, 3, f);
	}
	fclose(f);
}
static void m4probeWritePPM(id<MTLBuffer> buf, const char *path, int W, int H) {
	if (!buf) return;
	const uint8_t *p = buf.contents;
	FILE *f = fopen(path, "wb");
	if (!f) return;
	fprintf(f, "P6\n%d %d\n255\n", W, H);
	for (int i = 0; i < W * H; i++) { uint8_t rgb[3] = {p[i * 4], p[i * 4 + 1], p[i * 4 + 2]}; fwrite(rgb, 1, 3, f); }
	fclose(f);
}
static void m4probeReport(void) {
	if (m4passPending && m4passBuf) {
		m4passPending = 0;
		if (m4probeDump()) m4probeWritePPM(m4passBuf, "/tmp/m4-pass.ppm", 512, 288);
	}
	if (!m4probePending || !m4probeBuf) return;
	m4probePending = 0;
	if (m4probeDump()) {
		m4probeWritePPM(m4probeBuf, "/tmp/m4-frame.ppm", 512, 288);
		// Prove the next copy is fresh: zero the buffer now; a dump that still has content means the copy ran again.
		memset(m4probeBuf.contents, 0, 512 * 288 * 4);
		if (m4Log) fprintf(stderr, "mcopt-metal4: frame dump at present %ld (passes %ld)\n", m4Presents, m4Passes);
		return;
	}
	const uint8_t *p = m4probeBuf.contents;
	uint64_t r = 0, g = 0, b = 0;
	int rmin = 255, rmax = 0, gmin = 255, gmax = 0;
	for (int i = 0; i < 32 * 32; i++) {
		r += p[i * 4]; g += p[i * 4 + 1]; b += p[i * 4 + 2];
		if (p[i * 4] < rmin) rmin = p[i * 4]; if (p[i * 4] > rmax) rmax = p[i * 4];
		if (p[i * 4 + 1] < gmin) gmin = p[i * 4 + 1]; if (p[i * 4 + 1] > gmax) gmax = p[i * 4 + 1];
	}
	fprintf(stderr, "mcopt-metal4 probe: frame texture avg rgb %llu,%llu,%llu  r[%d..%d] g[%d..%d]  (uniform => a clear, spread => content)\n",
		(unsigned long long) (r / 1024), (unsigned long long) (g / 1024), (unsigned long long) (b / 1024), rmin, rmax, gmin, gmax);
}
static void m4stats(void) {
	if (!m4Log) return;
	static double last;
	double now = CFAbsoluteTimeGetCurrent();
	if (now - last < 1.0) return;
	last = now;
	fprintf(stderr, "mcopt-metal4: frames %ld, commits %ld, presents %ld, feedbacks %ld, passes %ld, draws %ld (idx %ld ind %ld) nilPso %ld nilEnc %ld, max buf %d tex %d\n",
		m4Frames, m4Commits, m4Presents, m4Feedbacks, m4Passes, m4Draws, m4DrawIndexed, m4DrawIndirect, m4NilPso, m4NilEnc, m4MaxBuf, m4MaxTex);
}
void mc_metal4_frame_on(void) { metal4Frame = 1; }


#define FAN_PRIMITIVE 5
#define FAN_MAX_VERTICES 65536  // vanilla fans are 10-18 vertices (sky, sunrise, debug shapes)

static void copyError(NSError *e, char *err, int cap) {
	if (err && cap > 0) strlcpy(err, e ? e.description.UTF8String : "unknown error", cap);
}

static NSString *presentSource = @
	"#include <metal_stdlib>\n"
	"using namespace metal;\n"
	"struct V { float4 pos [[position]]; float2 uv; };\n"
	"vertex V present_vs(uint id [[vertex_id]]) {\n"
	"  float2 p = float2((id << 1) & 2, id & 2);\n"
	"  V v; v.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); v.uv = p; return v;\n"   // uv.y = 0 at the bottom: row 0 is the scene's bottom row
	"}\n"
	"fragment float4 present_fs(V v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
	"  return t.sample(s, v.uv);\n"
	"}\n"
	"struct Clear { float4 color; float depth; };\n"
	"vertex float4 clear_vs(uint id [[vertex_id]], constant Clear &c [[buffer(0)]]) {\n"
	"  float2 p = float2((id << 1) & 2, id & 2);\n"
	"  return float4(p * 2.0 - 1.0, c.depth, 1.0);\n"
	"}\n"
	"fragment float4 clear_fs(constant Clear &c [[buffer(0)]]) { return c.color; }\n";

Ctx *mc_create(char *name, int nameCap, char *err, int errCap) {
	@autoreleasepool {
		id<MTLDevice> device = MTLCreateSystemDefaultDevice();
		if (!device) { copyError(nil, err, errCap); return NULL; }
		NSError *e = nil;
		id<MTLLibrary> lib = [device newLibraryWithSource:presentSource options:nil error:&e];
		if (!lib) { copyError(e, err, errCap); return NULL; }
		MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
		pd.vertexFunction = [[lib newFunctionWithName:@"present_vs"] autorelease];
		pd.fragmentFunction = [[lib newFunctionWithName:@"present_fs"] autorelease];
		pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
		id<MTLRenderPipelineState> present = [device newRenderPipelineStateWithDescriptor:pd error:&e];
		if (!present) { copyError(e, err, errCap); return NULL; }
		MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor new] autorelease];
		sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterNearest;
		MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor new] autorelease];
		dd.depthCompareFunction = MTLCompareFunctionAlways;

		Ctx *ctx = calloc(1, sizeof(Ctx));
		ctx->device = device;
		ctx->queue = [device newCommandQueueWithMaxCommandBufferCount:64];
		ctx->builtins = lib;
		ctx->present = present;
		ctx->presentSampler = [device newSamplerStateWithDescriptor:sd];
		ctx->clearPipelines = [NSMutableDictionary new];
		ctx->depthKeep = [device newDepthStencilStateWithDescriptor:dd];
		dd.depthWriteEnabled = YES;
		ctx->depthWrite = [device newDepthStencilStateWithDescriptor:dd];
		ctx->fanIndices = [device newBufferWithLength:(FAN_MAX_VERTICES - 2) * 3 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
		uint32_t *fan = ctx->fanIndices.contents;
		for (uint32_t k = 0; k < FAN_MAX_VERTICES - 2; k++) {
			fan[k * 3] = 0;
			fan[k * 3 + 1] = k + 1;
			fan[k * 3 + 2] = k + 2;
		}
		// Metal 4 (macOS 26+): the drawable's copy/present pass gets its own MTL4 command buffer and argument table; the
		// frame's command buffer signals a shared event that the MTL4 queue waits on, and signalDrawable/present hand the
		// drawable over. MCOPT_METAL4=0 keeps the classic in-frame encode for A/B.
		const char *m4fenv = getenv("MCOPT_METAL4_FRAME");
		int m4frame = metal4Frame || (m4fenv && strcmp(m4fenv, "1") == 0);
		if (m4frame && [device supportsFamily:MTLGPUFamilyMetal4]) {
			Metal4Frame *m = &ctx->m4;
			m->queue = [device newMTL4CommandQueue];
			for (int i = 0; i < M4_SLOTS; i++) {
				m->alloc[i] = [device newCommandAllocator];
				m->bytes[i] = [device newBufferWithLength:2u << 20 options:MTLResourceStorageModeShared];
				m->slotGroup[i] = dispatch_group_create();
			}
			MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor new] autorelease];
			rd.initialCapacity = 256;
			m->residency = [device newResidencySetWithDescriptor:rd error:&e];
			m->enabled = m->queue && m->residency && m->alloc[0] && m->bytes[0];
			if (m->enabled) [m->queue addResidencySet:m->residency];
			// The split present path is the stage-1 design; with the whole frame on MTL4 the present pass lives in the
			// frame's own command buffer, so that path stays off.
			m4frame = m->enabled;
		} else {
			m4frame = 0;
		}
		const char *m4env = getenv("MCOPT_METAL4");
		int m4 = !m4frame && (metal4On || (m4env && strcmp(m4env, "1") == 0));
		if ([device supportsFamily:MTLGPUFamilyMetal4] && m4 && !metal4Off && !(m4env && strcmp(m4env, "0") == 0)) {
			Present4 *p = &ctx->present4;
			MTL4ArgumentTableDescriptor *ad = [[MTL4ArgumentTableDescriptor new] autorelease];
			ad.maxBufferBindCount = 1;
			ad.maxTextureBindCount = 1;
			ad.maxSamplerStateBindCount = 1;
			ad.initializeBindings = YES;
			p->queue = [device newMTL4CommandQueue];
			p->alloc = [device newCommandAllocator];
			for (int i = 0; i < PRESENT_TABLES; i++) {
				p->table[i] = [device newArgumentTableWithDescriptor:ad error:&e];
				p->options[i] = [MTL4CommitOptions new];
			}
			p->event = [device newSharedEvent];
			p->copyDone = [device newSharedEvent];
			p->pass = [MTL4RenderPassDescriptor new];
			p->pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
			p->pass.colorAttachments[0].storeAction = MTLStoreActionStore;
			MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor new] autorelease];
			rd.initialCapacity = 4;
			p->residency = [device newResidencySetWithDescriptor:rd error:&e];
			p->enabled = p->queue && p->alloc && p->event && p->copyDone && p->pass && p->residency;
			for (int i = 0; i < PRESENT_TABLES; i++) p->enabled = p->enabled && p->table[i] && p->options[i];
			if (p->enabled) [p->queue addResidencySet:p->residency];
		}
		printf("[mcopt] present: %s\n", ctx->present4.enabled ? "Metal 4 command queue" : "classic (in-frame) path");
		if (m4frame) printf("[mcopt] frame: Metal 4 (command buffer/encoders/argument tables; the vanilla renderer runs, own/LOD are off)\n");
		{ const char *lg = getenv("MCOPT_METAL4_LOG"); m4Log = m4frame && lg ? atoi(lg) : 0; }
		strlcpy(name, device.name.UTF8String, nameCap);
		return ctx;
	}
}

// The handle mc_enc_commit returns: Java waits on it and releases it (mc_release) once retired. The group is what makes the
// frame complete only after the Metal 4 copy/present command buffer that reads the frame texture and the drawable.
@implementation MCFrameDone
- (void) dealloc {
	if (group) dispatch_release(group);
	[super dealloc];
}
@end

uint64_t mc_max_buffer_length(Ctx *ctx) { return ctx->device.maxBufferLength; }
// 1 when the backend submits its presentation through the Metal 4 queue (the F3 driver label follows this).
int mc_metal4(Ctx *ctx) { return ctx->present4.enabled || ctx->m4.enabled; }
static int poolRelease(id obj);
void mc_release(id obj) {
	if (!poolRelease(obj)) [obj release];
}

// ---- resources ----

// ---- opt-in stall diagnostics (-Dmcopt.metal.cbdiag=MS) ----
// Logs every buffer allocation of 1 MiB or more, and every command buffer that the kernel scheduled or the GPU ran for longer
// than MS, that started more than MS after its kernel scheduling ended, or that was committed in a submit with a big (>= 16 MiB)
// allocation. Times are host-clock ms relative to the commit; "at" is wall-clock seconds, to line up with report.json and gc.log.
static int diagOn;
static int gcOn;  // -Dmcopt.metal.gpuCount (GPU counting, measurement only: see 'GPU counting' below)
static char gcLabel[256];  // the next pipeline's name while counting (mc_gpucount_label), used once
static double diagMs, diagWallMinusHost;
static uint64_t diagBigBytes, diagPreBytes, diagMainBytes;
static long diagSubmit;

void mc_diag_enable(double thresholdMs) {
	struct timeval tv;
	gettimeofday(&tv, NULL);
	diagWallMinusHost = tv.tv_sec + tv.tv_usec * 1e-6 - CACurrentMediaTime();
	diagMs = thresholdMs;
	diagOn = 1;
}

static void diagReport(const char *which, long submit, double commit, uint64_t big, uint64_t copied, id<MTLCommandBuffer> cb) {
	double ks = cb.kernelStartTime, ke = cb.kernelEndTime, gs = cb.GPUStartTime, ge = cb.GPUEndTime;
	if (!big && (ke - ks) * 1e3 < diagMs && (ge - gs) * 1e3 < diagMs && (gs - ke) * 1e3 < diagMs) return;
	fprintf(stderr, "mcopt-metal diag: %s submit %ld at %.6f kernel %+.3f..%+.3f gpu %+.3f..%+.3f ms (gpu %.3f) copied %llu big %llu\n",
		which, submit, commit + diagWallMinusHost, (ks - commit) * 1e3, (ke - commit) * 1e3, (gs - commit) * 1e3, (ge - commit) * 1e3,
		(ge - gs) * 1e3, (unsigned long long) copied, (unsigned long long) big);
}

// ---- provisioned buffers: memory made resident ahead of need, off the render thread ----
// newBufferWithLength only reserves address space. The pages are found, zeroed and wired for the GPU in the submission of the
// first command buffer that uses the buffer, the whole buffer at once, and when free memory is short the kernel first compresses
// other memory to make room, synchronously: for Sodium's fresh 179 MB arena that submission took 36-45 ms on the M4 mini with a
// 4 GiB heap (5 ms with plenty free), a stalled frame. mc_pool_add does that work on a background queue instead, for a buffer
// expected to be asked for later: it touches every page from the CPU, a little at a time so the kernel can reclaim memory for it
// in the background rather than in a burst that leaves other threads waiting for free pages, then adds the buffer to a residency
// set the command queue carries, which keeps it wired until it's released (a buffer wired only for one command buffer is
// unwired after it, and its idle pages get compressed again). mc_pool_take / mc_buffer_new hand it out once it's ready.
#define POOL_MAX 8
#define RESIDENT_MAX 32
static struct { id<MTLBuffer> buffer; int ready; } pool[POOL_MAX];
static id<MTLBuffer> resident[RESIDENT_MAX];  // in residentSet: provisioned buffers, pooled or handed out, until released
static os_unfair_lock poolLock = OS_UNFAIR_LOCK_INIT;  // pool and resident; held only for quick scans
static dispatch_queue_t provisionQueue;  // serial: provisioning, and every change to residentSet
static id<MTLResidencySet> residentSet;

static id<MTLBuffer> poolTake(uint64_t minLength, uint64_t maxLength) {
	id<MTLBuffer> best = nil;
	int at = -1;
	os_unfair_lock_lock(&poolLock);
	for (int i = 0; i < POOL_MAX; i++) {
		id<MTLBuffer> b = pool[i].buffer;
		if (b && pool[i].ready && b.length >= minLength && b.length <= maxLength && (!best || b.length < best.length)) {
			best = b;
			at = i;
		}
	}
	if (at >= 0) pool[at].buffer = nil;
	os_unfair_lock_unlock(&poolLock);
	return best;
}

// Provisions a buffer of size bytes for the pool, starting after delayMs. Returns 0 if the pool is full or already holds two
// buffers of this size (nothing allocated).
int mc_pool_add(Ctx *ctx, uint64_t size, int delayMs) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		provisionQueue = dispatch_queue_create("mcopt.provision", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
		@autoreleasepool {
			MTLResidencySetDescriptor *d = [[MTLResidencySetDescriptor new] autorelease];
			d.label = @"mcopt provisioned buffers";
			residentSet = [ctx->device newResidencySetWithDescriptor:d error:nil];
		}
		if (residentSet) {
			[ctx->queue addResidencySet:residentSet];
			[residentSet requestResidency];
		}
	});
	int slot = -1, same = 0;
	os_unfair_lock_lock(&poolLock);
	for (int i = 0; i < POOL_MAX; i++) {
		if (!pool[i].buffer) slot = slot < 0 ? i : slot;
		else if (pool[i].buffer.length == size) same++;
	}
	id<MTLBuffer> b = slot < 0 || same >= 2 ? nil : [ctx->device newBufferWithLength:size options:MTLResourceStorageModeShared];
	if (b) {
		pool[slot].buffer = b;
		pool[slot].ready = 0;
	}
	os_unfair_lock_unlock(&poolLock);
	if (!b) return 0;
	[b retain];  // for the block: the pool's reference is handed out once ready, maybe before the block ends
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) delayMs * NSEC_PER_MSEC), provisionQueue, ^{
		double t0 = CACurrentMediaTime();
		volatile uint8_t *p = b.contents;
		for (uint64_t o = 0; o < size; o += 16384) {
			p[o] = 0;
			if ((o & ((2u << 20) - 1)) == (2u << 20) - 16384) usleep(1000);  // 2 MiB, then a breather
		}
		double t1 = CACurrentMediaTime();
		int wired = 0;
		if (residentSet) {
			os_unfair_lock_lock(&poolLock);
			for (int i = 0; i < RESIDENT_MAX && !wired; i++) {
				if (!resident[i]) {
					resident[i] = b;
					wired = 1;
				}
			}
			os_unfair_lock_unlock(&poolLock);
			if (wired) {
				[residentSet addAllocation:b];
				[residentSet commit];
			}
		}
		double t2 = CACurrentMediaTime();
		os_unfair_lock_lock(&poolLock);
		pool[slot].ready = 1;
		os_unfair_lock_unlock(&poolLock);
		if (diagOn) {
			fprintf(stderr, "mcopt-metal diag: provisioned %llu at %.6f touch %.3f ms wire %.3f ms%s\n", (unsigned long long) size,
				t0 + diagWallMinusHost, (t1 - t0) * 1e3, (t2 - t1) * 1e3, wired ? "" : " (not kept resident)");
		}
		[b release];
	});
	return 1;
}

// A ready provisioned buffer of minLength to maxLength bytes (the smallest), or nil. The caller owns it (mc_release as usual).
id<MTLBuffer> mc_pool_take(uint64_t minLength, uint64_t maxLength) {
	id<MTLBuffer> b = poolTake(minLength, maxLength);
	if (b && diagOn) fprintf(stderr, "mcopt-metal diag: took provisioned %llu at %.6f\n", (unsigned long long) b.length, CACurrentMediaTime() + diagWallMinusHost);
	return b;
}

// -Dmcopt.metal.residentAnim: sprite animation frame textures in a residency set of their own that the queue carries, so they stay wired
// between the ticks that sample them (else their idle pages get compressed and the next tick's first pass waits for them). add 1 adds,
// 0 removes (before the texture's release). Returns 0 if residency sets aren't available.
static id<MTLResidencySet> animSet;
int mc_texture_resident(Ctx *ctx, id<MTLTexture> texture, int add) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		@autoreleasepool {
			MTLResidencySetDescriptor *d = [[MTLResidencySetDescriptor new] autorelease];
			d.label = @"mcopt animation frames";
			animSet = [ctx->device newResidencySetWithDescriptor:d error:nil];
		}
		if (animSet) [ctx->queue addResidencySet:animSet];
	});
	if (!animSet || !texture) return 0;
	if (add) [animSet addAllocation:texture];
	else [animSet removeAllocation:texture];
	[animSet commit];
	if (add) [animSet requestResidency];
	return 1;
}

// A provisioned buffer (pooled or handed out) leaves the residency set, which unwires it, before it's released: on the
// provisioning queue, as its commit can take a while. Every release of a buffer handle goes through mc_release, so this
// catches them all. Returns 0 (and does nothing) for anything else.
static int poolRelease(id obj) {
	if (!provisionQueue || !obj) return 0;
	int owned = 0;
	os_unfair_lock_lock(&poolLock);
	for (int i = 0; i < RESIDENT_MAX && !owned; i++) owned = resident[i] == obj;
	os_unfair_lock_unlock(&poolLock);
	if (!owned) return 0;
	dispatch_async(provisionQueue, ^{
		[residentSet removeAllocation:obj];
		[residentSet commit];
		os_unfair_lock_lock(&poolLock);
		for (int i = 0; i < RESIDENT_MAX; i++) {
			if (resident[i] == obj) resident[i] = nil;
		}
		os_unfair_lock_unlock(&poolLock);
		[obj release];
	});
	return 1;
}

uint64_t mc_buffer_length(id<MTLBuffer> buffer) { return buffer.length; }

id<MTLBuffer> mc_buffer_new(Ctx *ctx, uint64_t size) {
	// Whole-buffer uniform bindings read the MSL struct's 16-byte-aligned size: allocate a multiple of 16 (zeros past the
	// caller's size, which the Java side keeps as the buffer's logical size).
	size = (size + 15) & ~(uint64_t) 15;
	// A provisioned buffer at most a quarter bigger (see mc_pool_add) is ready to use; it holds zeros, like a new one.
	if (size >= (1u << 20)) {
		id<MTLBuffer> b = mc_pool_take(size, size + size / 4);
		if (b) return b;
	}
	// Unified memory: shared storage is both the CPU mapping and what the GPU reads. No staging copies.
	if (!diagOn || size < (1u << 20)) return [ctx->device newBufferWithLength:size options:MTLResourceStorageModeShared];
	double t0 = CACurrentMediaTime();
	id<MTLBuffer> b = [ctx->device newBufferWithLength:size options:MTLResourceStorageModeShared];
	double t1 = CACurrentMediaTime();
	if (size >= (16u << 20)) __atomic_add_fetch(&diagBigBytes, size, __ATOMIC_RELAXED);
	fprintf(stderr, "mcopt-metal diag: alloc %llu at %.6f took %.3f ms\n", (unsigned long long) size, t0 + diagWallMinusHost, (t1 - t0) * 1e3);
	return b;
}
// A private copy of src's first size bytes, made before returning (a one-off at setup, so it waits). For a small index
// buffer an instanced draw rereads every instance: read from shared memory that runs about half speed in some processes,
// from private memory never (rig22).
id<MTLBuffer> mc_buffer_private(Ctx *ctx, id<MTLBuffer> src, uint64_t size) {
	@autoreleasepool {
		id<MTLBuffer> dst = [ctx->device newBufferWithLength:size options:MTLResourceStorageModePrivate];
		id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
		id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
		[b copyFromBuffer:src sourceOffset:0 toBuffer:dst destinationOffset:0 size:size];
		[b endEncoding];
		[cb commit];
		[cb waitUntilCompleted];
		return dst;
	}
}
void *mc_buffer_contents(id<MTLBuffer> buffer) { return buffer.contents; }
uint64_t mc_buffer_gpu_address(id<MTLBuffer> buffer) { return buffer.gpuAddress; }

id<MTLTexture> mc_texture_new(Ctx *ctx, int format, int width, int height, int layers, int mips, int usage, int cube) {
	@autoreleasepool {
		MTLTextureDescriptor *d = [[MTLTextureDescriptor new] autorelease];
		d.textureType = cube ? MTLTextureTypeCube : MTLTextureType2D;
		d.pixelFormat = (MTLPixelFormat) format;
		d.width = width;
		d.height = height;
		d.mipmapLevelCount = mips;
		d.usage = (MTLTextureUsage) usage;
		d.storageMode = MTLStorageModePrivate;
		(void) layers;  // cubes carry their 6 faces implicitly; arrays aren't used by the game yet
		return [ctx->device newTextureWithDescriptor:d];
	}
}

id<MTLTexture> mc_texture_view(id<MTLTexture> texture, int baseMip, int mips) {
	NSUInteger slices = texture.textureType == MTLTextureTypeCube ? 6 : 1;
	return [texture newTextureViewWithPixelFormat:texture.pixelFormat textureType:texture.textureType
		levels:NSMakeRange(baseMip, mips) slices:NSMakeRange(0, slices)];
}

id<MTLTexture> mc_texture_buffer(Ctx *ctx, id<MTLBuffer> buffer, int format, uint64_t offset, uint64_t length, int texelSize) {
	@autoreleasepool {
		NSUInteger texels = length / texelSize;
		MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:(MTLPixelFormat) format
			width:texels resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead];
		return [buffer newTextureWithDescriptor:d offset:offset bytesPerRow:texels * texelSize];
	}
}

uint64_t mc_texture_buffer_alignment(Ctx *ctx, int format) {
	return [ctx->device minimumLinearTextureAlignmentForPixelFormat:(MTLPixelFormat) format];
}

id<MTLSamplerState> mc_sampler_new(Ctx *ctx, int addressU, int addressV, int minFilter, int magFilter, int mipFilter, int anisotropy, float maxLod) {
	@autoreleasepool {
		MTLSamplerDescriptor *d = [[MTLSamplerDescriptor new] autorelease];
		d.sAddressMode = (MTLSamplerAddressMode) addressU;
		d.tAddressMode = (MTLSamplerAddressMode) addressV;
		d.minFilter = (MTLSamplerMinMagFilter) minFilter;
		d.magFilter = (MTLSamplerMinMagFilter) magFilter;
		d.mipFilter = (MTLSamplerMipFilter) mipFilter;
		d.maxAnisotropy = anisotropy;
		d.lodMaxClamp = maxLod;
		return [ctx->device newSamplerStateWithDescriptor:d];
	}
}

// ---- pipelines ----

id<MTLLibrary> mc_library_new(Ctx *ctx, const char *source, char *err, int errCap) {
	@autoreleasepool {
		MTLCompileOptions *o = [[MTLCompileOptions new] autorelease];
		o.languageVersion = MTLLanguageVersion3_0;
		o.mathMode = MTLMathModeFast;
		NSError *e = nil;
		id<MTLLibrary> lib = [ctx->device newLibraryWithSource:[NSString stringWithUTF8String:source] options:o error:&e];
		if (!lib) copyError(e, err, errCap);
		return lib;
	}
}

/*
 * desc layout (ints):
 *   [0] vertexBufferCount, then per buffer: bufferIndex, stride, stepRate(0 = per vertex)
 *   [.] attributeCount, then per attribute: location, bufferIndex, offset, vertexFormat
 *   [.] colorCount, then per color: pixelFormat (0 = unused), writeMask, blend, srcRGB, dstRGB, opRGB, srcA, dstA, opA
 *   [.] depthPixelFormat (0 = none)
 *   [.] topologyClass (MTLPrimitiveTopologyClass)
 */
id<MTLRenderPipelineState> mc_pipeline_new(Ctx *ctx, id<MTLLibrary> vlib, const char *vname, id<MTLLibrary> flib, const char *fname,
	const int *desc, char *err, int errCap) {
	@autoreleasepool {
		MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
		pd.vertexFunction = [[vlib newFunctionWithName:[NSString stringWithUTF8String:vname]] autorelease];
		pd.fragmentFunction = [[flib newFunctionWithName:[NSString stringWithUTF8String:fname]] autorelease];
		if (gcOn) {  // -Dmcopt.metal.gpuCount: the game's pipeline name (mc_gpucount_label) names the per-pipeline counts
			pd.label = gcLabel[0] ? [NSString stringWithUTF8String:gcLabel] : [NSString stringWithFormat:@"%s|%s", vname, fname];
			gcLabel[0] = 0;
		}
		MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
		int i = 0;
		int buffers = desc[i++];
		for (int b = 0; b < buffers; b++, i += 3) {
			MTLVertexBufferLayoutDescriptor *l = vd.layouts[desc[i]];
			l.stride = desc[i + 1];
			if (desc[i + 2] > 0) {
				l.stepFunction = MTLVertexStepFunctionPerInstance;
				l.stepRate = desc[i + 2];
			}
		}
		int attributes = desc[i++];
		for (int a = 0; a < attributes; a++, i += 4) {
			MTLVertexAttributeDescriptor *ad = vd.attributes[desc[i]];
			ad.bufferIndex = desc[i + 1];
			ad.offset = desc[i + 2];
			ad.format = (MTLVertexFormat) desc[i + 3];
		}
		if (buffers > 0) pd.vertexDescriptor = vd;
		int colors = desc[i++];
		for (int c = 0; c < colors; c++, i += 9) {
			MTLRenderPipelineColorAttachmentDescriptor *cd = pd.colorAttachments[c];
			cd.pixelFormat = (MTLPixelFormat) desc[i];
			cd.writeMask = (MTLColorWriteMask) desc[i + 1];
			cd.blendingEnabled = desc[i + 2] != 0;
			cd.sourceRGBBlendFactor = (MTLBlendFactor) desc[i + 3];
			cd.destinationRGBBlendFactor = (MTLBlendFactor) desc[i + 4];
			cd.rgbBlendOperation = (MTLBlendOperation) desc[i + 5];
			cd.sourceAlphaBlendFactor = (MTLBlendFactor) desc[i + 6];
			cd.destinationAlphaBlendFactor = (MTLBlendFactor) desc[i + 7];
			cd.alphaBlendOperation = (MTLBlendOperation) desc[i + 8];
		}
		pd.depthAttachmentPixelFormat = (MTLPixelFormat) desc[i++];
		pd.inputPrimitiveTopology = (MTLPrimitiveTopologyClass) desc[i++];
		NSError *e = nil;
		id<MTLRenderPipelineState> pso = [ctx->device newRenderPipelineStateWithDescriptor:pd error:&e];
		if (!pso) copyError(e, err, errCap);
		return pso;
	}
}

id<MTLDepthStencilState> mc_depth_state_new(Ctx *ctx, int compare, int write) {
	@autoreleasepool {
		MTLDepthStencilDescriptor *d = [[MTLDepthStencilDescriptor new] autorelease];
		d.depthCompareFunction = (MTLCompareFunction) compare;
		d.depthWriteEnabled = write != 0;
		if (write) d.label = @"w";  // (mc_r_pipeline marks the open encoder's depth written: mc_tl_restart)
		return [ctx->device newDepthStencilStateWithDescriptor:d];
	}
}

// ---- command encoding ----

static int cpuAhead;  // opt-in (-Dmcopt.cpu.cmdAhead, mc_cpu_flags bit 1)

Enc *mc_enc_new(Ctx *ctx) {
	Enc *enc = calloc(1, sizeof(Enc));
	enc->ctx = ctx;
	return enc;
}

// The encoder log: main command buffers, pre command buffers and blit encoders opened since the last read (mc_enc_counters).
static int encCounters[3];
void mc_enc_counters(int *out) {
	for (int i = 0; i < 3; i++) {
		out[i] = encCounters[i];
		encCounters[i] = 0;
	}
}

// ---- Metal 4 frame path (etapa 2) --------------------------------------------------------------------
// One MTL4CommandBuffer per frame. The renderer proprio is not ported yet, so this mode is entered only with the vanilla
// renderer (Profile forces mcopt.own/lod off). Slots rotate 4 deep: an allocator being reset or a byte staging buffer
// being rewritten while its frame is still on the GPU would corrupt command streams (the class of bug the present path hit).
static void endRender(Enc *enc);  // (defined below)
static void *m4bytes(Enc *enc, int length);  // (defined below)

// The game allocates transient resources every frame, so the residency set would grow forever. Expire entries older than a
// grace period comfortably beyond the frames in flight (M4_SLOTS * a few); a sweep runs every 32 frames.
#define M4_RESIDENCY_GRACE 64
static void m4residencySweep(Metal4Frame *m) {
	if (m->residentCount == 0) return;
	int w = 0;
	for (int i = 0; i < m->residentCount; i++) {
		if (m4Frames - m->residentFrame[i] > M4_RESIDENCY_GRACE) {
			[m->residency removeAllocation:(id<MTLAllocation>) m->resident[i]];
			[(id) m->resident[i] release];  // (the reference m4residentAdd took)
		} else {
			m->resident[w] = m->resident[i];
			m->residentFrame[w] = m->residentFrame[i];
			w++;
		}
	}
	if (w != m->residentCount) {
		m->residentCount = w;
		[m->residency commit];
	}
}

static id<MTL4CommandBuffer> m4cmd(Enc *enc) {
	if (enc->cb4) return enc->cb4;
	Metal4Frame *m = &enc->ctx->m4;
	if ((m4Frames & 31) == 0) m4residencySweep(m);
	// Pick a slot whose previous command buffer finished (feedback fired). At 900 fps the GPU can be more than M4_SLOTS
	// frames behind; resetting a busy slot's allocator corrupts its command stream and that frame's draws vanish.
	os_unfair_lock_lock(&m4SlotLock);
	m4Frames++;
	int slot = -1;
	for (int t = 0; t < M4_SLOTS; t++) {
		int candidate = (m->slot + t) % M4_SLOTS;
		if (dispatch_group_wait(m->slotGroup[candidate], DISPATCH_TIME_NOW) == 0) { slot = candidate; break; }
	}
	if (slot < 0) {  // every slot is in flight (pathological): wait for the oldest one
		slot = m->slot;
		m->slot = (slot + 1) % M4_SLOTS;
		os_unfair_lock_unlock(&m4SlotLock);
		dispatch_group_wait(m->slotGroup[slot], DISPATCH_TIME_FOREVER);
		os_unfair_lock_lock(&m4SlotLock);
	}
	else m->slot = (slot + 1) % M4_SLOTS;
	os_unfair_lock_unlock(&m4SlotLock);
	enc->m4slot = slot;
	[m->alloc[slot] reset];
	enc->cb4 = [enc->ctx->device newCommandBuffer];
	[enc->cb4 beginCommandBufferWithAllocator:m->alloc[enc->m4slot]];
	[enc->cb4 useResidencySet:m->residency];
	enc->bytesOffset = 0;
	return enc->cb4;
}

// Metal 4 residency is explicit: every resource reached by address/argument table (and every attachment) must be in the set.
// The game uploads textures from worker threads (atlas stitching), so the set and its cache are serialized.
static os_unfair_lock m4ResidencyLock = OS_UNFAIR_LOCK_INIT;
// (lock held)
static void m4residentAdd(Metal4Frame *m, id resource) {
	if (!resource) return;
	for (int i = 0; i < m->residentCount; i++) {
		if (m->resident[i] == (id) resource) { m->residentFrame[i] = m4Frames; return; }  // (age refreshes on every use)
	}
	if (m->residentCount >= (int) (sizeof m->resident / sizeof m->resident[0])) {
		if (!metal4FrameLogged++) fprintf(stderr, "mcopt-metal4: residency set full (%d resources); new resources are NOT resident\n", m->residentCount);
		return;
	}
	// Metal 4 does not retain resources that a command buffer reaches through an argument table or a GPU address: the app
	// must keep them alive until the work finishes. The classic path's command buffer did that for us. Hold a reference
	// here and drop it when the sweep expires the entry (M4_RESIDENCY_GRACE frames after its last use).
	[resource retain];
	m->resident[m->residentCount] = (id) resource;
	m->residentFrame[m->residentCount] = m4Frames;
	m->residentCount++;
	if (m4Log && (m->residentCount % 4096) == 0) fprintf(stderr, "mcopt-metal4: residency %d resources\n", m->residentCount);
	[m->residency addAllocation:(id<MTLAllocation>) resource];
}

static void m4resident(Enc *enc, id resource) {
	Metal4Frame *m = &enc->ctx->m4;
	if (!resource) return;
	os_unfair_lock_lock(&m4ResidencyLock);
	m4residentAdd(m, resource);
	// A texture view's parent must be resident too (the view itself is not the allocation the GPU reads).
	if ([(id) resource conformsToProtocol:@protocol(MTLTexture)]) {
		id<MTLTexture> parent = [(id<MTLTexture>) resource parentTexture];
		if (parent) m4residentAdd(m, parent);
	}
	[m->residency commit];
	os_unfair_lock_unlock(&m4ResidencyLock);
}

static void endBlit4(Enc *enc) {
	if (enc->blit4) {
		[enc->blit4 endEncoding];
		[enc->blit4 release];
		enc->blit4 = nil;
	}
}

static id<MTL4ComputeCommandEncoder> m4blit(Enc *enc) {
	if (!enc->blit4) {
		endRender(enc);
		@autoreleasepool {
			enc->blit4 = [[m4cmd(enc) computeCommandEncoder] retain];
		}
	}
	return enc->blit4;
}

static id<MTLCommandBuffer> cmd(Enc *enc) {
	if (enc->ctx->m4.enabled) {  // (every frame-path call site branches before here; this is the defensive path)
		if (!metal4FrameLogged++) fprintf(stderr, "mcopt-metal4: classic command buffer requested on the MTL4 path (nil)\n");
		return nil;
	}
	if (!enc->cmd && enc->cpuNextPending) {  // opt-in (cmdAhead): the buffer made after the last commit
		dispatch_semaphore_wait(enc->cpuNextReady, DISPATCH_TIME_FOREVER);
		enc->cpuNextPending = 0;
		enc->cmd = enc->cpuNext;
		enc->cpuNext = nil;
	}
	if (!enc->cmd) {
		@autoreleasepool {
			enc->cmd = [[enc->ctx->queue commandBuffer] retain];
			encCounters[0]++;
			Present4 *p4 = &enc->ctx->present4;
			// The previous copy reads the frame texture this one is about to write: wait for it, unless it already finished.
			// The GPU-side wait is kept, but a classic command buffer waiting on an event signalled by an MTL4 queue is not
			// something to rely on (that interop is what the remaining garbage frames pointed at), so the render thread also
			// waits for the value here. 250 ms, so a lost feedback can never wedge the frame loop.
			if (p4->enabled && p4->copyValue) {
				[p4->copyDone waitUntilSignaledValue:p4->copyValue timeoutMS:250];
				if (p4->copyDone.signaledValue < p4->copyValue) { /* keep going: never wedge the frame loop */ }
			}
		}
	}
	return enc->cmd;
}

static void endBlit(Enc *enc) {
	if (enc->ctx->m4.enabled) {
		endBlit4(enc);
		return;
	}
	if (enc->blit) {
		[enc->blit endEncoding];
		[enc->blit release];
		enc->blit = nil;
	}
}

#define DEAD_DEPTH (1u << 8)

// Measurement (-Dmcopt.metal.trace=N's frame only): every render encoder's attachments with their load action when it opens and
// the store action endRender picks when it closes (MetalEncoder switches this on for the traced submit).
static int rpLog = 0;
void mc_set_rp_log(int on) { rpLog = on; }
static const char *rpLoad(MTLLoadAction a) { return a == MTLLoadActionLoad ? "load" : a == MTLLoadActionClear ? "clear" : "dontCare"; }
static void rpLogTex(const char *what, int i, id<MTLTexture> t, const char *action) {
	printf("mcopt-metal rp   %s%d %s %lux%lu fmt %lu %s %s\n", what, i, t.label ? t.label.UTF8String : "?", (unsigned long) t.width,
		(unsigned long) t.height, (unsigned long) t.pixelFormat, t.storageMode == MTLStorageModeMemoryless ? "memoryless" : "memory", action);
}

// ---- GPU counting, measurement only (-Dmcopt.metal.gpuCount[=PATH]) ----------------------------------
// Per render encoder, and per debug group inside one: the samples that pass the depth/stencil test as the draws are submitted
// (a visibility-result counter in counting mode: depth-test traffic in submission order, an upper bound; NOT fragment shader
// invocations, helper lanes, unique pixels or cycles: these TBDR GPUs' hidden surface removal shades less, and the query may
// itself constrain it), and draws and primitives per pipeline. Direct draws count from their
// arguments; indirect draws from their GPU-written arguments, copied back by a blit right after the encoder ends. Both arms
// draw through this encoder, whatever encodes the draws (here, the own renderer, the alpha's terrain): while counting,
// enc->render is a proxy that counts each draw and forwards everything to the real encoder. One JSON line per segment
// (encoder + debug group) per frame goes to PATH (default gpucount.jsonl in the working directory, the game dir).
// Off (no flag): none of this runs; enc->render is the plain encoder and pass descriptors and pipelines are as before.
#include <objc/runtime.h>
static FILE *gcOut;
static long gcFrame, gcEvery = 1;
static int gcGroups = 1;  // a new visibility slot at each debug group push/pop (-Dmcopt.metal.gpuCount.groups=false: one per encoder)
static os_unfair_lock gcLock = OS_UNFAIR_LOCK_INIT;
#define GC_SLOTS 2048

typedef struct { id pso; long draws; double prims; } GcPso;
typedef struct { id buf; uint64_t off; int indexed, pso; MTLPrimitiveType type; } GcInd;

static double gcPrims(MTLPrimitiveType t, double n) {
	switch (t) {
	case MTLPrimitiveTypeTriangle: return floor(n / 3);
	case MTLPrimitiveTypeTriangleStrip: return n >= 3 ? n - 2 : 0;
	case MTLPrimitiveTypeLine: return floor(n / 2);
	case MTLPrimitiveTypeLineStrip: return n >= 2 ? n - 1 : 0;
	default: return n;
	}
}

@interface McGcSeg : NSObject {
@public
	int enc, seg, slot, w, h;
	NSString *group;
	long draws, indirect, icb;
	double prims;
	GcPso *pso; int npso, cpso;
	GcInd *ind; int nind, cind;
	id<MTLBuffer> args;  // the indirect draws' arguments, copied back (20 bytes each)
}
@end
@implementation McGcSeg
- (void)dealloc {
	for (int i = 0; i < npso; i++) [pso[i].pso release];
	for (int i = 0; i < nind; i++) [ind[i].buf release];
	free(pso); free(ind);
	[group release]; [args release];
	[super dealloc];
}
@end

@interface McGcCB : NSObject {  // one per command buffer that has counted encoders
@public
	id<MTLCommandBuffer> cmd;  // retained while this is the current record, so its address can't come back as another's
	id<MTLBuffer> vis;  // GC_SLOTS visibility counts
	int slots, encoders, conflict;
	long frame;
	NSMutableArray *segs;
}
@end
@implementation McGcCB
- (void)dealloc { [cmd release]; [vis release]; [segs release]; [super dealloc]; }
@end

@interface McGcEnc : NSProxy {  // the counting stand-in for enc->render
@public
	id<MTLRenderCommandEncoder> real;
	id<MTLCommandBuffer> cmd;  // not retained: only used while encoding, before the commit
	McGcCB *cb;
	McGcSeg *seg;
	id pso;  // the current pipeline (retained by the encoder anyway)
	NSMutableArray *groups;
	int enc, segs, w, h;
}
@end

static McGcSeg *gcSegment(McGcEnc *p) {
	McGcSeg *s = [McGcSeg new];
	s->enc = p->enc;
	s->seg = p->segs++;
	s->w = p->w;
	s->h = p->h;
	s->group = [[p->groups componentsJoinedByString:@"/"] retain];
	s->slot = p->cb->slots < GC_SLOTS ? p->cb->slots++ : -1;
	[p->real setVisibilityResultMode:s->slot >= 0 ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled
		offset:s->slot >= 0 ? (NSUInteger) s->slot * 8 : 0];
	[p->cb->segs addObject:s];
	[s release];  // the cb's list keeps it
	return s;
}

static int gcPsoIndex(McGcSeg *s, id pso) {
	for (int i = 0; i < s->npso; i++) if (s->pso[i].pso == pso) return i;
	if (s->npso == s->cpso) {
		s->cpso = s->cpso ? s->cpso * 2 : 8;
		s->pso = realloc(s->pso, sizeof(GcPso) * s->cpso);
	}
	s->pso[s->npso] = (GcPso) {[pso retain], 0, 0};
	return s->npso++;
}

static void gcDraw(McGcEnc *p, MTLPrimitiveType t, NSUInteger count, NSUInteger instances) {
	McGcSeg *s = p->seg;
	double n = gcPrims(t, (double) count) * (double) instances;
	int i = gcPsoIndex(s, p->pso);
	s->draws++; s->prims += n;
	s->pso[i].draws++; s->pso[i].prims += n;
}

static void gcIndirect(McGcEnc *p, MTLPrimitiveType t, id<MTLBuffer> buf, NSUInteger off, int indexed) {
	McGcSeg *s = p->seg;
	if (s->nind == s->cind) {
		s->cind = s->cind ? s->cind * 2 : 16;
		s->ind = realloc(s->ind, sizeof(GcInd) * s->cind);
	}
	s->ind[s->nind++] = (GcInd) {[buf retain], off, indexed, gcPsoIndex(s, p->pso), t};
	s->draws++; s->indirect++;
}

@implementation McGcEnc
- (id)forwardingTargetForSelector:(SEL)sel { return real; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel { return [(NSObject *) real methodSignatureForSelector:sel]; }
- (void)forwardInvocation:(NSInvocation *)inv { [inv invokeWithTarget:real]; }
- (BOOL)respondsToSelector:(SEL)sel { return [real respondsToSelector:sel]; }
- (BOOL)conformsToProtocol:(Protocol *)proto { return [real conformsToProtocol:proto]; }
- (void)dealloc { [real release]; [cb release]; [groups release]; [super dealloc]; }
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state { pso = state; [real setRenderPipelineState:state]; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n {
	gcDraw(self, t, n, 1);
	[real drawPrimitives:t vertexStart:s vertexCount:n];
}
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)k {
	gcDraw(self, t, n, k);
	[real drawPrimitives:t vertexStart:s vertexCount:n instanceCount:k];
}
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)k baseInstance:(NSUInteger)b {
	gcDraw(self, t, n, k);
	[real drawPrimitives:t vertexStart:s vertexCount:n instanceCount:k baseInstance:b];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)ib indexBufferOffset:(NSUInteger)io {
	gcDraw(self, t, n, 1);
	[real drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:ib indexBufferOffset:io];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)ib indexBufferOffset:(NSUInteger)io
	instanceCount:(NSUInteger)k {
	gcDraw(self, t, n, k);
	[real drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:ib indexBufferOffset:io instanceCount:k];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)ib indexBufferOffset:(NSUInteger)io
	instanceCount:(NSUInteger)k baseVertex:(NSInteger)bv baseInstance:(NSUInteger)bi {
	gcDraw(self, t, n, k);
	[real drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:ib indexBufferOffset:io instanceCount:k baseVertex:bv baseInstance:bi];
}
- (void)drawPrimitives:(MTLPrimitiveType)t indirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)o {
	gcIndirect(self, t, b, o, 0);
	[real drawPrimitives:t indirectBuffer:b indirectBufferOffset:o];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)ib indexBufferOffset:(NSUInteger)io
	indirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)o {
	gcIndirect(self, t, b, o, 1);
	[real drawIndexedPrimitives:t indexType:it indexBuffer:ib indexBufferOffset:io indirectBuffer:b indirectBufferOffset:o];
}
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)icb withRange:(NSRange)r {
	seg->icb += r.length;  // counts unknown on the CPU: reported as icb draws
	[real executeCommandsInBuffer:icb withRange:r];
}
- (void)pushDebugGroup:(NSString *)g {
	[real pushDebugGroup:g];
	if (!gcGroups) return;  // one segment (one visibility slot) per encoder
	[groups addObject:g ? g : @"?"];
	seg = gcSegment(self);
}
- (void)popDebugGroup {
	[real popDebugGroup];
	if (!gcGroups) return;
	if (groups.count) [groups removeLastObject];
	seg = gcSegment(self);
}
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)m offset:(NSUInteger)o {
	cb->conflict = 1;  // someone else uses visibility results in this encoder: its counts would mix with ours
	[real setVisibilityResultMode:m offset:o];
}
@end

static void gcEscape(char *out, size_t cap, NSString *s) {
	const char *c = s ? s.UTF8String : "";
	size_t j = 0;
	for (; *c && j + 2 < cap; c++) {
		if (*c == '"' || *c == '\\') out[j++] = '\\';
		out[j++] = (unsigned char) *c < 0x20 ? ' ' : *c;
	}
	out[j] = 0;
}

static void gcReport(McGcCB *g, id<MTLCommandBuffer> done) {
	const uint64_t *vis = g->vis.contents;
	double ms = (CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970) * 1000;
	double gpuMs = (done.GPUEndTime - done.GPUStartTime) * 1000;
	os_unfair_lock_lock(&gcLock);
	for (McGcSeg *s in g->segs) {
		if (s->args) {  // the indirect draws' GPU-written arguments
			const uint32_t *a = s->args.contents;
			for (int i = 0; i < s->nind; i++) {
				const uint32_t *r = a + i * 5;
				double n = gcPrims(s->ind[i].type, (double) r[0]) * (double) r[1];
				s->prims += n;
				s->pso[s->ind[i].pso].prims += n;
				s->pso[s->ind[i].pso].draws++;
			}
		}
		char group[512], pso[256];
		gcEscape(group, sizeof group, s->group);
		fprintf(gcOut, "{\"frame\":%ld,\"t\":%.1f,\"gpuMs\":%.3f,\"enc\":%d,\"seg\":%d,\"group\":\"%s\",\"w\":%d,\"h\":%d,\"samples\":%lld,"
			"\"draws\":%ld,\"indirect\":%ld,\"icb\":%ld,\"prims\":%.0f%s,\"pso\":[", g->frame, ms, gpuMs, s->enc, s->seg, group, s->w, s->h,
			s->slot >= 0 ? (long long) vis[s->slot] : -1LL, s->draws, s->indirect, s->icb, s->prims, g->conflict ? ",\"conflict\":1" : "");
		for (int i = 0; i < s->npso; i++) {
			id<MTLRenderPipelineState> p = s->pso[i].pso;
			gcEscape(pso, sizeof pso, p ? (p.label ? p.label : [NSString stringWithFormat:@"pso@%p", p]) : @"none");
			fprintf(gcOut, "%s[\"%s\",%ld,%.0f,\"%p\"]", i ? "," : "", pso, s->pso[i].draws, s->pso[i].prims, (void *) p);
		}
		fprintf(gcOut, "]}\n");
	}
	fflush(gcOut);
	os_unfair_lock_unlock(&gcLock);
}

// Opening a render encoder while counting: the pass gets this command buffer's visibility buffer (rp), and the new encoder
// is wrapped (returned retained, the plain one released). gcCurrent (retained) is the record of the command buffer being
// encoded (render thread only); mc_enc_commit drops it, and the completion handler's block keeps it until the report.
static McGcCB *gcCurrent;
static void gcBeforeOpen(Enc *enc, MTLRenderPassDescriptor *rp, id<MTLCommandBuffer> c) {
	if (!gcCurrent || gcCurrent->cmd != c) {
		[gcCurrent release];
		McGcCB *g = [McGcCB new];
		g->cmd = [c retain];
		g->vis = [enc->ctx->device newBufferWithLength:GC_SLOTS * 8 options:MTLResourceStorageModeShared];
		memset(g->vis.contents, 0, GC_SLOTS * 8);
		g->segs = [NSMutableArray new];
		g->frame = gcFrame;
		[c addCompletedHandler:^(id<MTLCommandBuffer> done) { gcReport(g, done); }];  // the copied block retains g (MRC)
		gcCurrent = g;
	}
	rp.visibilityResultBuffer = gcCurrent->vis;
}

static id<MTLRenderCommandEncoder> gcWrap(Enc *enc, id<MTLRenderCommandEncoder> real, id<MTLCommandBuffer> c) {
	McGcEnc *p = [McGcEnc alloc];  // NSProxy: no -init
	p->real = real;  // takes over the caller's retain
	p->cmd = c;
	p->cb = [gcCurrent retain];
	p->groups = [NSMutableArray new];
	p->enc = gcCurrent->encoders++;
	p->w = enc->width;
	p->h = enc->height;
	p->pso = nil;
	p->segs = 0;
	p->seg = gcSegment(p);
	return (id<MTLRenderCommandEncoder>) p;
}

// After the counted encoder ended: copy each indirect draw's arguments into a shared buffer, read when the command buffer is done.
static void gcAfterEnd(id<MTLRenderCommandEncoder> render) {
	if (object_getClass(render) != [McGcEnc class]) return;
	McGcEnc *p = (McGcEnc *) render;
	id<MTLBlitCommandEncoder> b = nil;
	for (McGcSeg *s in p->cb->segs) {
		if (s->enc != p->enc || !s->nind || s->args) continue;
		s->args = [[p->real device] newBufferWithLength:(NSUInteger) s->nind * 20 options:MTLResourceStorageModeShared];
		memset(s->args.contents, 0, (size_t) s->nind * 20);
		if (!b) b = [p->cmd blitCommandEncoder];
		for (int i = 0; i < s->nind; i++)
			[b copyFromBuffer:s->ind[i].buf sourceOffset:s->ind[i].off toBuffer:s->args destinationOffset:(NSUInteger) i * 20
				size:s->ind[i].indexed ? 20 : 16];
	}
	[b endEncoding];
}

void mc_gpucount_label(const char *name) { snprintf(gcLabel, sizeof gcLabel, "%s", name ? name : ""); }

void mc_gpucount_enable(const char *path, int every, int groups) {
	if (gcOn) return;
	// (measurement only; the counting proxy wraps MTLRenderCommandEncoder, so it is unavailable on the MTL4 frame path)

	gcEvery = every > 0 ? every : 1;
	gcGroups = groups;
	gcOut = fopen(path && *path ? path : "gpucount.jsonl", "a");
	if (!gcOut) { fprintf(stderr, "mcopt-metal: gpuCount: can't open %s\n", path ? path : "gpucount.jsonl"); return; }
	gcOn = 1;
	fprintf(stderr, "mcopt-metal: gpuCount on (depth-passing samples + draws/primitives per pipeline, per render encoder%s, every %ld frame(s)): %s\n",
		gcGroups ? " and debug group" : "", gcEvery, path && *path ? path : "gpucount.jsonl");
}
// ---- end of GPU counting ---------------------------------------------------------------------------------------------------

static void endRender(Enc *enc) {
	if (enc->ctx->m4.enabled) {
		if (!enc->r4) return;
		for (int i = 0; i < enc->colorCount; i++) {
			if (enc->colors[i]) [enc->r4 setColorStoreAction:(enc->dead >> i & 1) || enc->colors[i].storageMode == MTLStorageModeMemoryless
				? MTLStoreActionDontCare : MTLStoreActionStore atIndex:i];
		}
		if (m4Log >= 2) fprintf(stderr, "mcopt-metal4 end pass: color0 %p store %s dead 0x%x depth %p store %s\n",
			(void *) (enc->colorCount ? enc->colors[0] : nil),
			(enc->colorCount && enc->colors[0] && !((enc->dead & 1) || enc->colors[0].storageMode == MTLStorageModeMemoryless)) ? "store" : "dontcare",
			(unsigned) enc->dead, (void *) enc->depth, (enc->depth && !(enc->dead & DEAD_DEPTH)) ? "store" : "dontcare");
		if (enc->depth) [enc->r4 setDepthStoreAction:(enc->dead & DEAD_DEPTH) ? MTLStoreActionDontCare : MTLStoreActionStore];
		[enc->r4 endEncoding];
		[enc->r4 release];
		enc->r4 = nil;
		enc->dead = 0;
		return;
	}
	if (!enc->render) return;
	if (rpLog) {
		printf("mcopt-metal rp end #%d\n", enc->renderSerial);
		for (int i = 0; i < enc->colorCount; i++)
			if (enc->colors[i]) rpLogTex("color", i, enc->colors[i], (enc->dead >> i & 1) || enc->colors[i].storageMode == MTLStorageModeMemoryless ? "store dontCare" : "store");
		if (enc->depth) rpLogTex("depth", 0, enc->depth, (enc->dead & DEAD_DEPTH) ? "store dontCare" : "store");
		fflush(stdout);
	}
	for (int i = 0; i < enc->colorCount; i++) {
		// Memoryless attachments (the native shading pipeline's G-buffer) have nothing to store.
		if (enc->colors[i]) [enc->render setColorStoreAction:(enc->dead >> i & 1) || enc->colors[i].storageMode == MTLStorageModeMemoryless
			? MTLStoreActionDontCare : MTLStoreActionStore atIndex:i];
	}
	if (enc->depth) [enc->render setDepthStoreAction:(enc->dead & DEAD_DEPTH) ? MTLStoreActionDontCare : MTLStoreActionStore];
	if (enc->renderGroup >= 0 && enc->renderGroup < 512 && enc->sampleInfo[enc->renderGroup][0]) {
		size_t len = strlen(enc->sampleInfo[enc->renderGroup]);
		snprintf(enc->sampleInfo[enc->renderGroup] + len, 48 - len, " S%d]", enc->colors[0] ? ((enc->dead & 1) ? 0 : 1) : 1);
	}
	enc->renderGroup = -1;
	[enc->render endEncoding];
	if (gcOn) gcAfterEnd(enc->render);  // -Dmcopt.metal.gpuCount: the indirect draws' arguments, copied back
	[enc->render release];
	enc->render = nil;
	enc->dead = 0;
}

// The texture's contents are dead (a full clear is pending); if it's attached to the open encoder, don't store it.
void mc_discard(Enc *enc, id<MTLTexture> texture) {
	if (!enc->render) return;
	for (int i = 0; i < enc->colorCount; i++) {
		if (enc->colors[i] == texture) enc->dead |= 1u << i;
	}
	if (enc->depth == texture) enc->dead |= DEAD_DEPTH;
}

static id<MTLBlitCommandEncoder> blit(Enc *enc) {
	if (enc->ctx->m4.enabled) {  // every blit call site branches to m4blit() first; this is the defensive path
		if (!metal4FrameLogged++) fprintf(stderr, "mcopt-metal4: classic blit requested on the MTL4 frame path (ignored)\n");
		return nil;
	}
	if (!enc->blit) {
		encCounters[2]++;
		endRender(enc);
		@autoreleasepool {
			enc->blit = [[cmd(enc) blitCommandEncoder] retain];
		}
	}
	return enc->blit;
}

id<MTLBlitCommandEncoder> mc_blit(Enc *enc) { return blit(enc); }

// The native shading pipeline (mcshade.m) encodes compute work between passes: it ends whatever is open and gets the
// frame's command buffer.
id<MTLCommandBuffer> mc_frame_cmd(Enc *enc) {
	endBlit(enc);
	endRender(enc);
	if (enc->ctx->m4.enabled) return nil;  // the in-engine recorder (opt-in) is classic-only; see docs/metal4-api-inventory.md
	return cmd(enc);
}

// ---- the pre command buffer (terrain culling) ----

void mc_pre_end_encoders(Enc *enc) {
	if (enc->preBlit) {
		[enc->preBlit endEncoding];
		[enc->preBlit release];
		enc->preBlit = nil;
	}
	if (enc->preCompute) {
		[enc->preCompute endEncoding];
		[enc->preCompute release];
		enc->preCompute = nil;
	}
}

static int lastComputeGroup = -1;

int mc_last_compute_group(void) {
	return lastComputeGroup;
}

id<MTLComputeCommandEncoder> mc_profiled_compute(Enc *enc, id<MTLCommandBuffer> c, MTLDispatchType type) {
	if (enc->ctx->m4.enabled) return nil;  // (renderer proprio/rec: ported in stage 3)
	@autoreleasepool {
		lastComputeGroup = -1;
		if (enc->samples && enc->sampleCount + 4 <= (int) enc->samples.sampleCount) {
			// (as mcs_compute_begin: start and end in the "vertex" slots of the encoder's group of 4)
			MTLComputePassDescriptor *d = [MTLComputePassDescriptor computePassDescriptor];
			d.dispatchType = type;
			d.sampleBufferAttachments[0].sampleBuffer = enc->samples;
			d.sampleBufferAttachments[0].startOfEncoderSampleIndex = enc->sampleCount;
			d.sampleBufferAttachments[0].endOfEncoderSampleIndex = enc->sampleCount + 1;
			lastComputeGroup = enc->sampleCount / 4;
			int group = enc->sampleCount / 4;
			enc->sampleCount += 4;
			id<MTLComputeCommandEncoder> ce = [[c computeCommandEncoderWithDescriptor:d] retain];
			if (group < 512) {
				enc->sampleEnc[group] = [ce retain];
				enc->sampleKind[group] = c == enc->pre ? 'P' : 'C';
			}
			return ce;
		}
		return [[c computeCommandEncoderWithDispatchType:type] retain];
	}
}

// A blit encoder on c, timestamped like mc_profiled_compute when the encoder log is on (kind 'B'). Retained: the caller releases it.
id<MTLBlitCommandEncoder> mc_profiled_blit(Enc *enc, id<MTLCommandBuffer> c) {
	if (enc->ctx->m4.enabled) return nil;
	@autoreleasepool {
		if (enc->samples && enc->sampleCount + 4 <= (int) enc->samples.sampleCount) {
			MTLBlitPassDescriptor *d = [MTLBlitPassDescriptor blitPassDescriptor];
			d.sampleBufferAttachments[0].sampleBuffer = enc->samples;
			d.sampleBufferAttachments[0].startOfEncoderSampleIndex = enc->sampleCount;
			d.sampleBufferAttachments[0].endOfEncoderSampleIndex = enc->sampleCount + 1;
			int group = enc->sampleCount / 4;
			enc->sampleCount += 4;
			id<MTLBlitCommandEncoder> be = [[c blitCommandEncoderWithDescriptor:d] retain];
			if (group < 512) {
				enc->sampleEnc[group] = [be retain];
				enc->sampleKind[group] = 'B';
			}
			return be;
		}
		return [[c blitCommandEncoder] retain];
	}
}

id<MTLCommandBuffer> mc_pre(Enc *enc) {
	if (!enc->pre) {
		@autoreleasepool {
			enc->pre = [[enc->ctx->queue commandBuffer] retain];
			encCounters[1]++;
		}
	}
	return enc->pre;
}

id<MTLComputeCommandEncoder> mc_pre_compute(Enc *enc) {
	if (!enc->preCompute) {
		mc_pre_end_encoders(enc);
		enc->preCompute = mc_profiled_compute(enc, mc_pre(enc), MTLDispatchTypeSerial);
	}
	return enc->preCompute;
}

// A copy that must land before this frame's culling reads the destination (Sodium's geometry uploads and moves).
static id<MTLBlitCommandEncoder> preBlit(Enc *enc) {
	if (!enc->preBlit) {
		mc_pre_end_encoders(enc);
		@autoreleasepool {
			enc->preBlit = [[mc_pre(enc) blitCommandEncoder] retain];
		}
	}
	return enc->preBlit;
}

void mc_pre_blit_buffer(Enc *enc, id<MTLBuffer> src, uint64_t srcOffset, id<MTLBuffer> dst, uint64_t dstOffset, uint64_t size) {
	if (diagOn) diagPreBytes += size;
	[preBlit(enc) copyFromBuffer:src sourceOffset:srcOffset toBuffer:dst destinationOffset:dstOffset size:size];
}

void mc_pre_fill(Enc *enc, id<MTLBuffer> buffer, uint64_t offset, uint64_t length, int value) {
	[preBlit(enc) fillBuffer:buffer range:NSMakeRange(offset, length) value:(uint8_t) value];
}

static void pqSubmit(void);
static void paceWatch(id<CAMetalDrawable> drawable);
static _Atomic double gpuLatency;  // encode-to-GPU-done of presented frames (the pacer's lead); sampled on both present paths

// Metal 4: encodes the drawable copy/present pass into its own command buffer, after the frame's own commit, and presents.
// The frame's command buffer encoded a signal of present4.event; the MTL4 queue waits on it, so the copy samples the frame
// only after it is finished. The copy source is a frame texture the backend owns; the residency set keeps it resident (a
// new one, after a resize or reload, is added on first use).
static void present4Submit(Enc *enc, MCFrameDone *done) {
	Present4 *p = &enc->ctx->present4;
	id<CAMetalDrawable> d = enc->presentDrawable;
	id<MTLTexture> src = enc->presentSrc;
	enc->presentDrawable = nil;
	enc->presentSrc = nil;  // (released below, after the copy was encoded)
	enc->presentPending = 0;
	if (!d) {
		dispatch_group_leave(done->group);  // entered by mc_enc_commit for this copy buffer
		[(id) src release];
		return;
	}
	@autoreleasepool {
		if (src && p->residentSrc != src) {
			[p->residency addAllocation:src];
			[p->residency commit];
			p->residentSrc = src;
		}
		if (p->residentDst != d.texture) {  // the drawable the copy renders into
			[p->residency addAllocation:(id<MTLAllocation>) d.texture];
			[p->residency commit];
			p->residentDst = d.texture;
		}
		int k = p->next++ & (PRESENT_TABLES - 1);  // four deep: no waiting, and a table is rewritten only after 4 presents
		[p->table[k] setTexture:src.gpuResourceID atIndex:0];
		[p->table[k] setSamplerState:enc->ctx->presentSampler.gpuResourceID atIndex:0];
		p->pass.colorAttachments[0].texture = d.texture;
		p->pass.renderTargetWidth = d.texture.width;
		p->pass.renderTargetHeight = d.texture.height;
		[p->alloc reset];  // MTL4CommandAllocator's contract: reusable once the command buffer ended
		id<MTL4CommandBuffer> cb = [enc->ctx->device newCommandBuffer];
		[cb beginCommandBufferWithAllocator:p->alloc];
		[cb useResidencySet:p->residency];
		[p->queue waitForEvent:p->event value:p->value];
		id<MTL4RenderCommandEncoder> r = [cb renderCommandEncoderWithDescriptor:p->pass];
		[r setRenderPipelineState:enc->ctx->present];
		[r setArgumentTable:p->table[k] atStages:MTLRenderStageFragment];
		[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
		[r endEncoding];
		[cb endCommandBuffer];
		double encodedAt = enc->presentEncodedAt;
		[p->options[k] addFeedbackHandler:^(id<MTL4CommitFeedback> fb) {
			gpuLatency += (CACurrentMediaTime() - encodedAt - gpuLatency) * 0.1;
			dispatch_group_leave(done->group);
			// Present only once the GPU wrote the drawable: with the classic presentDrawable the presentation is scheduled
			// for the command buffer's completion, but MTLDrawable's present is not. Presenting right after the commit let
			// the compositor show a half-written drawable (garbage regions). Then drop the retains this copy held.
			[d present];
			[(id) src release];
			[d release];
			[cb release];
		}];
		[p->queue commit:&cb count:1 options:p->options[k]];
		p->copyValue++;
		[p->queue signalEvent:p->copyDone value:p->copyValue];  // the next frame's command buffer waits on this
		[p->queue signalDrawable:d];
	}
	paceWatch(d);
}

// Commits everything recorded so far (the pre command buffer first). Returns the frame's completion handle (FrameDone) so
// Java can wait on it (frame pacing, fences, drawable release): it is done when the frame's command buffer AND, on the Metal
// 4 present path, the copy/present command buffer after it have both finished. Without that, the game reuses the frame
// texture and the drawable while the copy still reads them (the vsync-off corruption).
void *mc_enc_commit(Enc *enc) {
	if (enc->ctx->m4.enabled) {
		endBlit(enc);
		endRender(enc);
		MCFrameDone *done = [[MCFrameDone alloc] init];
		done->group = dispatch_group_create();
		dispatch_group_enter(done->group);
		id<MTL4CommandBuffer> cb = enc->cb4;
		enc->cb4 = nil;
		if (!cb) {
			dispatch_group_leave(done->group);  // nothing was recorded this frame
			return done;
		}
		if (m4Log) fprintf(stderr, "mcopt-metal4: commit cb %p (present %d)\n", (void *) cb, enc->presentDrawable ? 1 : 0);
		if (getenv("MCOPT_METAL4_DUMPTEX") && m4DumpCount > 0 && m4DumpCount <= 4) {
			fprintf(stderr, "mcopt-metal4: dump encode at commit (%d textures)\n", m4DumpCount);
			id<MTL4ComputeCommandEncoder> c = nil;
			for (int i = 0; i < m4DumpCount; i++) {
				id<MTLTexture> t = m4DumpTex[i];
				NSUInteger w = t.width, h = t.height;
				if (w * h > 4096 * 4096) continue;
				if (!m4DumpBuf[i]) m4DumpBuf[i] = [enc->ctx->device newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
				if (m4DumpBuf[i].length < w * h * 4) continue;
				m4resident(enc, m4DumpBuf[i]);
				@autoreleasepool {
					if (!c) c = [cb computeCommandEncoder];  // (enc->cb4 is already nil here: the commit took it)
					[c copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
						sourceSize:MTLSizeMake(w, h, 1) toBuffer:m4DumpBuf[i] destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
				}
			}
			if (c) { [c endEncoding]; m4DumpPending = 1; }
		}
		[cb endCommandBuffer];
		Metal4Frame *m = &enc->ctx->m4;
		id<CAMetalDrawable> d = enc->presentDrawable;
		id<MTLTexture> src = enc->presentSrc;
		enc->presentDrawable = nil;
		enc->presentSrc = nil;
		dispatch_group_enter(m->slotGroup[enc->m4slot]);
		int commitSlot = enc->m4slot;
		int deferPresent = getenv("MCOPT_METAL4_PRESENT_DEFER") != NULL;
		MTL4CommitOptions *opts = [MTL4CommitOptions new];
		[opts addFeedbackHandler:^(id<MTL4CommitFeedback> fb) {
			dispatch_group_leave(m->slotGroup[commitSlot]);
			if (deferPresent && d) [d present];  // (alternative to the immediate present below; the drawable was signalled)
			m4Feedbacks++;
			m4probeReport();
			if (m4DumpPending) {
				m4DumpPending = 0;
				fprintf(stderr, "mcopt-metal4: dump write in feedback\n");
				for (int i = 0; i < m4DumpCount && i < 4; i++) {
					id<MTLTexture> t = m4DumpTex[i];
					NSUInteger w = t.width, h = t.height;
					const uint8_t *p = m4DumpBuf[i].contents;
					char path[64];
					snprintf(path, sizeof path, "/tmp/m4-tex-%d.ppm", i);
					FILE *f = fopen(path, "wb");
					if (!f) continue;
					fprintf(f, "P6\n%lu %lu\n255\n", (unsigned long) w, (unsigned long) h);
					for (NSUInteger k = 0; k < w * h; k++) { uint8_t rgb[3] = {p[k * 4], p[k * 4 + 1], p[k * 4 + 2]}; fwrite(rgb, 1, 3, f); }
					fclose(f);
					fprintf(stderr, "mcopt-metal4: texture %d dump %lux%lu (fmt %lu) -> %s\n", i, (unsigned long) w, (unsigned long) h,
						(unsigned long) t.pixelFormat, path);
				}
			}
			m4stats();
			done->start = fb.GPUStartTime;
			done->end = fb.GPUEndTime;
			dispatch_group_leave(done->group);
			[(id) src release];
			if (d) [d release];
			[cb release];
			[opts release];
		}];
		m4Commits++;
		[m->queue commit:&cb count:1 options:opts];
		if (d) {
			// Metal 4's documented order: commit the command buffers that write the drawable, signal it, then present.
			// Presenting from the commit feedback (the stage-1 workaround) left the window un-updated, and signalling
			// without a prior present path crashed inside QuartzCore.
			[m->queue signalDrawable:d];
			if (!deferPresent) [d present];
		}
		enc->bytesOffset = 0;
		return done;
	}
	double t = 0;
	long n = 0;
	uint64_t big = 0, preBytes = 0, mainBytes = 0;
	if (diagOn) {
		t = CACurrentMediaTime();
		n = diagSubmit++;
		big = __atomic_exchange_n(&diagBigBytes, 0, __ATOMIC_RELAXED);
		preBytes = diagPreBytes;
		mainBytes = diagMainBytes;
		diagPreBytes = diagMainBytes = 0;
	}
	if (enc->pre) {
		mc_pre_end_encoders(enc);
		if (diagOn) [enc->pre addCompletedHandler:^(id<MTLCommandBuffer> cb) { diagReport("pre", n, t, big, preBytes, cb); }];
		[enc->pre commit];
		[enc->pre release];
		enc->pre = nil;
	}
	endBlit(enc);
	endRender(enc);
	MCFrameDone *done = [[MCFrameDone alloc] init];
	done->group = dispatch_group_create();
	int copy = enc->presentPending && enc->ctx->present4.enabled;
	dispatch_group_enter(done->group);
	if (copy) dispatch_group_enter(done->group);
	id<MTLCommandBuffer> c = cmd(enc);
	if (diagOn) [c addCompletedHandler:^(id<MTLCommandBuffer> cb) { diagReport("main", n, t, big, mainBytes, cb); }];
	[c addCompletedHandler:^(id<MTLCommandBuffer> cb) {
		done->start = cb.GPUStartTime;
		done->end = cb.GPUEndTime;
		dispatch_group_leave(done->group);
	}];
	if (copy) {  // Metal 4: the copy/present pass runs on its own command buffer, after this one
		enc->ctx->present4.value++;
		[c encodeSignalEvent:enc->ctx->present4.event value:enc->ctx->present4.value];
	}
	[c commit];
	if (copy) present4Submit(enc, done);
	if (gcOn) {  // -Dmcopt.metal.gpuCount: the next frame's encoders get a new record and frame index
		gcFrame++;
		[gcCurrent release];
		gcCurrent = nil;
	}
	enc->cmd = nil;
	if (cpuAhead && !enc->cpuNextPending) {  // opt-in: queue order is commit order, not creation order
		if (!enc->cpuNextReady) enc->cpuNextReady = dispatch_semaphore_create(0);
		enc->cpuNextPending = 1;
		id<MTLCommandQueue> queue = enc->ctx->queue;
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
			@autoreleasepool {
				enc->cpuNext = [[queue commandBuffer] retain];
			}
			dispatch_semaphore_signal(enc->cpuNextReady);
		});
	}
	pqSubmit();  // -Dmcopt.metal.presentQueue: the present this frame encoded (nothing without the flag)
	return done;
}

void mc_cmd_wait(void *h) { MCFrameDone *d = h; dispatch_group_wait(d->group, DISPATCH_TIME_FOREVER); }
int mc_cmd_done(void *h) { MCFrameDone *d = h; return dispatch_group_wait(d->group, DISPATCH_TIME_NOW) == 0; }
// Nothing recorded since the last commit: no command buffer open (-Dmcopt.cpu.fence).
int mc_enc_empty(Enc *enc) {
	// "nothing recorded since the last commit" -> no command buffer (classic or Metal 4) and no open encoder. Without the
	// Metal 4 fields this returned true on every frame of the Metal 4 path, which breaks the game's fence bookkeeping
	// (it then reuses a stale fence index and uploads stop being ordered).
	return enc->cmd == nil && enc->pre == nil && enc->cb4 == nil && enc->render == nil && enc->r4 == nil
		&& enc->blit == nil && enc->blit4 == nil;
}
double mc_cmd_gpu_us(void *h) { MCFrameDone *d = h; return (d->end - d->start) * 1e6; }  // (the frame's, not the copy's)
double mc_cmd_gpu_end(void *h) { MCFrameDone *d = h; return d->end; }
double mc_cmd_gpu_start(void *h) { MCFrameDone *d = h; return d->start; }
double mc_host_seconds(void) { return CACurrentMediaTime(); }
// Opt-in cadence probe. Fixed storage; callbacks never enter Java. Callback time is NOT scanout time.
#define CADENCE_CAPACITY 1048576
static uint64_t cadenceHandler[CADENCE_CAPACITY], cadencePresented[CADENCE_CAPACITY];
void mc_cadence_present(id<CAMetalDrawable> drawable, int slot) {
	if (slot < 0 || slot >= CADENCE_CAPACITY) return;
	[drawable addPresentedHandler:^(id<MTLDrawable> d) {
		__atomic_store_n(&cadencePresented[slot], (uint64_t)(d.presentedTime * 1e9), __ATOMIC_RELEASE);
		__atomic_store_n(&cadenceHandler[slot], (uint64_t)(CACurrentMediaTime() * 1e9), __ATOMIC_RELEASE);
	}];
}
uint64_t mc_cadence_handler(int slot) { return __atomic_load_n(&cadenceHandler[slot], __ATOMIC_ACQUIRE); }
uint64_t mc_cadence_presented(int slot) { return __atomic_load_n(&cadencePresented[slot], __ATOMIC_ACQUIRE); }


// ---- profiling: GPU timestamps at every render encoder's stage boundaries, for one submit at a time ----

static MTLTimestamp profileCpu0, profileGpu0;

int mc_profile_begin(Enc *enc, int maxEncoders) {
	id<MTLDevice> device = enc->ctx->device;
	if (![device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return 0;
	@autoreleasepool {
		for (id<MTLCounterSet> set in device.counterSets) {
			if (![set.name isEqualToString:MTLCommonCounterSetTimestamp]) continue;
			MTLCounterSampleBufferDescriptor *d = [[MTLCounterSampleBufferDescriptor new] autorelease];
			d.counterSet = set;
			d.storageMode = MTLStorageModeShared;
			d.sampleCount = maxEncoders * 4;
			enc->samples = [device newCounterSampleBufferWithDescriptor:d error:nil];
			enc->sampleCount = 0;
			// calibrated once: the rate in mc_profile_read only gets better with a longer baseline, and the encoder log's absolute times
			// (mc_profile_read_abs) stay comparable across submits
			if (profileGpu0 == 0) [device sampleTimestamps:&profileCpu0 gpuTimestamp:&profileGpu0];
			return enc->samples != nil;
		}
	}
	return 0;
}

// Detaches the profiled submit's samples; call just before its commit, read them with mc_profile_read after it completes.
id<MTLCounterSampleBuffer> mc_profile_end(Enc *enc, int *count) {
	id<MTLCounterSampleBuffer> s = enc->samples;
	*count = enc->sampleCount;
	enc->samples = nil;
	return s;
}

// out: per encoder {vertex start, vertex end, fragment start, fragment end} in µs from the first sample (-1 = stage didn't run).
void mc_profile_read(Ctx *ctx, id<MTLCounterSampleBuffer> s, int count, double *out) {
	MTLTimestamp cpu1, gpu1;
	[ctx->device sampleTimestamps:&cpu1 gpuTimestamp:&gpu1];
	// Timestamps are in GPU ticks; the CPU side of the calibration pair is in nanoseconds.
	double usPerTick = (double) (cpu1 - profileCpu0) / (double) (gpu1 - profileGpu0) / 1000.0;
	@autoreleasepool {
		const MTLCounterResultTimestamp *ts = [s resolveCounterRange:NSMakeRange(0, count)].bytes;
		uint64_t origin = UINT64_MAX;
		for (int i = 0; i < count; i++) {
			if (ts[i].timestamp != MTLCounterErrorValue && ts[i].timestamp != 0 && ts[i].timestamp < origin) origin = ts[i].timestamp;
		}
		for (int i = 0; i < count; i++) {
			out[i] = ts[i].timestamp == MTLCounterErrorValue || ts[i].timestamp == 0 ? -1 : (double) (ts[i].timestamp - origin) * usPerTick;
		}
	}
	[s release];
}

// The encoder log (-Dmcopt.own.int.encLog): samples in µs since the first profiled submit's calibration (-1 = didn't run), so encoders of
// different submits compare; releases s.
void mc_profile_read_abs(Ctx *ctx, id<MTLCounterSampleBuffer> s, int count, double *out) {
	MTLTimestamp cpu1, gpu1;
	[ctx->device sampleTimestamps:&cpu1 gpuTimestamp:&gpu1];
	double usPerTick = (double) (cpu1 - profileCpu0) / (double) (gpu1 - profileGpu0) / 1000.0;
	@autoreleasepool {
		const MTLCounterResultTimestamp *ts = [s resolveCounterRange:NSMakeRange(0, count)].bytes;
		for (int i = 0; i < count; i++) {
			out[i] = ts[i].timestamp == MTLCounterErrorValue || ts[i].timestamp == 0 ? -1 : (double) (int64_t) (ts[i].timestamp - profileGpu0) * usPerTick;
		}
	}
	[s release];
}

// Metal memory the device has allocated (bytes): -Dmcopt.metal.atlasDouble logs it around making the second atlas copy.
uint64_t mc_device_allocated(Ctx *ctx) { return ctx->device.currentAllocatedSize; }

int mc_profile_count(Enc *enc) { return enc->samples ? enc->sampleCount : -1; }

// The encoder log: each profiled group's kind (R render, C compute, P compute in the pre buffer) and Metal label into out (stride bytes
// a group, "K:label"), then lets the encoders go. Call before mc_profile_end.
void mc_profile_labels(Enc *enc, char *out, int stride, int max) {
	int n = enc->sampleCount / 4;
	for (int g = 0; g < n && g < 512; g++) {
		id e = enc->sampleEnc[g];
		if (g < max) {
			NSString *label = e ? [(id<MTLCommandEncoder>) e label] : nil;
			snprintf(out + (size_t) g * stride, (size_t) stride, "%c:%s%s", enc->sampleKind[g] ? enc->sampleKind[g] : '?', label ? label.UTF8String : "",
				enc->sampleInfo[g]);
		}
		if (e) [e release];
		enc->sampleEnc[g] = nil;
		enc->sampleKind[g] = 0;
		enc->sampleInfo[g][0] = 0;
	}
}

void mc_blit_buffer(Enc *enc, id<MTLBuffer> src, uint64_t srcOffset, id<MTLBuffer> dst, uint64_t dstOffset, uint64_t size) {
	if (diagOn) diagMainBytes += size;
	if (enc->ctx->m4.enabled) {
		m4resident(enc, src);
		m4resident(enc, dst);
		[m4blit(enc) copyFromBuffer:src sourceOffset:srcOffset toBuffer:dst destinationOffset:dstOffset size:size];
		return;
	}
	[blit(enc) copyFromBuffer:src sourceOffset:srcOffset toBuffer:dst destinationOffset:dstOffset size:size];
}

void mc_blit_fill(Enc *enc, id<MTLBuffer> buffer, uint64_t offset, uint64_t length, int value) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, buffer);
		[m4blit(enc) fillBuffer:buffer range:NSMakeRange(offset, length) value:(uint8_t) value];
		return;
	}
	[blit(enc) fillBuffer:buffer range:NSMakeRange(offset, length) value:(uint8_t) value];
}

// MCOPT_BLITLOG=1: how many texture writes the backend is handed (writeToTexture -> this), and their pixel count.
static long texWriteCalls, texWritePixels;
void mc_blit_buffer_to_texture(Enc *enc, id<MTLBuffer> src, uint64_t offset, int bytesPerRow, int bytesPerImage,
	id<MTLTexture> dst, int slice, int mip, int x, int y, int w, int h) {
	texWriteCalls++;
	texWritePixels += (long) w * h;
	if (getenv("MCOPT_BLITLOG") && (texWriteCalls % 1000) == 0)
		fprintf(stderr, "mcopt-blitlog %s: texture writes %ld, pixels %ld\n", enc->ctx->m4.enabled ? "m4" : "classic", texWriteCalls, texWritePixels);
	if (enc->ctx->m4.enabled) {
		m4resident(enc, src);
		m4resident(enc, dst);
		[m4blit(enc) copyFromBuffer:src sourceOffset:offset sourceBytesPerRow:bytesPerRow sourceBytesPerImage:bytesPerImage
			sourceSize:MTLSizeMake(w, h, 1) toTexture:dst destinationSlice:slice destinationLevel:mip destinationOrigin:MTLOriginMake(x, y, 0)];
		return;
	}
	[blit(enc) copyFromBuffer:src sourceOffset:offset sourceBytesPerRow:bytesPerRow sourceBytesPerImage:bytesPerImage
		sourceSize:MTLSizeMake(w, h, 1) toTexture:dst destinationSlice:slice destinationLevel:mip destinationOrigin:MTLOriginMake(x, y, 0)];
}

void mc_blit_texture_to_buffer(Enc *enc, id<MTLTexture> src, int mip, int x, int y, int w, int h,
	id<MTLBuffer> dst, uint64_t offset, int bytesPerRow) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, src);
		m4resident(enc, dst);
		[m4blit(enc) copyFromTexture:src sourceSlice:0 sourceLevel:mip sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1)
			toBuffer:dst destinationOffset:offset destinationBytesPerRow:bytesPerRow destinationBytesPerImage:(NSUInteger) bytesPerRow * h];
		return;
	}
	[blit(enc) copyFromTexture:src sourceSlice:0 sourceLevel:mip sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1)
		toBuffer:dst destinationOffset:offset destinationBytesPerRow:bytesPerRow destinationBytesPerImage:(NSUInteger) bytesPerRow * h];
}

void mc_blit_texture_to_texture(Enc *enc, id<MTLTexture> src, id<MTLTexture> dst, int mip, int dx, int dy, int sx, int sy, int w, int h) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, src);
		m4resident(enc, dst);
		[m4blit(enc) copyFromTexture:src sourceSlice:0 sourceLevel:mip sourceOrigin:MTLOriginMake(sx, sy, 0) sourceSize:MTLSizeMake(w, h, 1)
			toTexture:dst destinationSlice:0 destinationLevel:mip destinationOrigin:MTLOriginMake(dx, dy, 0)];
		return;
	}
	[blit(enc) copyFromTexture:src sourceSlice:0 sourceLevel:mip sourceOrigin:MTLOriginMake(sx, sy, 0) sourceSize:MTLSizeMake(w, h, 1)
		toTexture:dst destinationSlice:0 destinationLevel:mip destinationOrigin:MTLOriginMake(dx, dy, 0)];
}

static int sameTargets(Enc *enc, int count, id<MTLTexture> const *colors, const float *clears, id<MTLTexture> depth) {
	if (!enc->render || count != enc->colorCount || depth != enc->depth) return 0;
	for (int i = 0; i < count; i++) {
		if (colors[i] != enc->colors[i] || clears[i * 5] != 0) return 0;
	}
	return 1;
}

// opt-in (-Dmcopt.cpu.pass, set by mc_cpu_flags at device creation; off: everything below runs as before).
// bit 0: foldDepthClear finds its pipeline by the attachments' pixel formats in a small table before building the string key
// (the pipeline is the same object: the table only remembers what clearPipelines returned, and clearPipelines never drops an
// entry); mc_render_begin fills one kept MTLRenderPassDescriptor, every field it may hold reset, instead of a new one per pass
// (Metal copies the descriptor when it makes the encoder).
static int cpuPass;

void mc_cpu_flags(int flags) {
	cpuPass = flags & 1;
	cpuAhead = flags >> 1 & 1;
}

#define FOLD_SLOTS 16
static struct {
	Ctx *ctx;
	MTLPixelFormat depth;
	int count;
	MTLPixelFormat colors[MAX_COLORS];
	id<MTLRenderPipelineState> pso;  // not retained: owned by ctx->clearPipelines, which keeps every entry
} foldSlots[FOLD_SLOTS];
static int foldUsed;

static id<MTLRenderPipelineState> foldFind(Enc *enc) {
	MTLPixelFormat depth = enc->depth.pixelFormat;
	for (int s = 0; s < foldUsed; s++) {
		if (foldSlots[s].ctx != enc->ctx || foldSlots[s].depth != depth || foldSlots[s].count != enc->colorCount) continue;
		int i = 0;
		for (; i < enc->colorCount; i++) {
			if (foldSlots[s].colors[i] != (enc->colors[i] ? enc->colors[i].pixelFormat : MTLPixelFormatInvalid)) break;
		}
		if (i == enc->colorCount) return foldSlots[s].pso;
	}
	return nil;
}

static void foldKeep(Enc *enc, id<MTLRenderPipelineState> pso) {
	if (!pso || foldUsed == FOLD_SLOTS) return;
	foldSlots[foldUsed].ctx = enc->ctx;
	foldSlots[foldUsed].depth = enc->depth.pixelFormat;
	foldSlots[foldUsed].count = enc->colorCount;
	for (int i = 0; i < enc->colorCount; i++) foldSlots[foldUsed].colors[i] = enc->colors[i] ? enc->colors[i].pixelFormat : MTLPixelFormatInvalid;
	foldSlots[foldUsed].pso = pso;
	foldUsed++;
}

// Clears the open encoder's depth attachment in place with a depth-only full-screen triangle: cheaper than ending the encoder,
// which would store every attachment and load them all back for the next pass.
static void foldDepthClear(Enc *enc, float depthValue, int width, int height) {
	Ctx *ctx = enc->ctx;
	enc->tlDepthWritten = 1;
	@autoreleasepool {
		id<MTLRenderPipelineState> pso = cpuPass ? foldFind(enc) : nil;  // opt-in
		if (!pso) {
		NSMutableString *key = [NSMutableString stringWithFormat:@"fold %lu", (unsigned long) enc->depth.pixelFormat];
		for (int i = 0; i < enc->colorCount; i++) [key appendFormat:@" %lu", (unsigned long) (enc->colors[i] ? enc->colors[i].pixelFormat : 0)];
		pso = ctx->clearPipelines[(id) key];
		if (!pso) {
			MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
			pd.vertexFunction = [[ctx->builtins newFunctionWithName:@"clear_vs"] autorelease];
			for (int i = 0; i < enc->colorCount; i++) {
				if (!enc->colors[i]) continue;
				pd.colorAttachments[i].pixelFormat = enc->colors[i].pixelFormat;
				pd.colorAttachments[i].writeMask = MTLColorWriteMaskNone;
			}
			pd.depthAttachmentPixelFormat = enc->depth.pixelFormat;
			pso = [ctx->device newRenderPipelineStateWithDescriptor:pd error:nil];
			ctx->clearPipelines[(id) key] = pso;
			[pso release];
		}
		if (cpuPass) foldKeep(enc, pso);
		}
		struct { float color[4]; float depth; float pad[3]; } c = {{0}, depthValue, {0}};
		[enc->render setRenderPipelineState:pso];
		[enc->render setDepthStencilState:ctx->depthWrite];
		[enc->render setCullMode:MTLCullModeNone];
		[enc->render setTriangleFillMode:MTLTriangleFillModeFill];
		[enc->render setDepthBias:0 slopeScale:0 clamp:0];
		[enc->render setScissorRect:(MTLScissorRect) {0, 0, width, height}];
		[enc->render setVertexBytes:&c length:sizeof c atIndex:0];
		[enc->render drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
	}
	enc->dead &= ~DEAD_DEPTH;
}

// Opens `render` on rp (with the profiling timestamps, while profiling) at enc's viewport size.
static void openRender(Enc *enc, MTLRenderPassDescriptor *rp) {
	if (enc->samples && enc->sampleCount + 4 <= (int) enc->samples.sampleCount) {
		MTLRenderPassSampleBufferAttachmentDescriptor *s = rp.sampleBufferAttachments[0];
		s.sampleBuffer = enc->samples;
		s.startOfVertexSampleIndex = enc->sampleCount;
		s.endOfVertexSampleIndex = enc->sampleCount + 1;
		s.startOfFragmentSampleIndex = enc->sampleCount + 2;
		s.endOfFragmentSampleIndex = enc->sampleCount + 3;
		enc->sampleCount += 4;
	}
	int renderGroup = enc->samples && rp.sampleBufferAttachments[0].sampleBuffer == enc->samples ? enc->sampleCount / 4 - 1 : -1;
	int counted = gcOn && gcFrame % gcEvery == 0;  // -Dmcopt.metal.gpuCount: see GPU counting above; nothing without the flag
	if (counted) gcBeforeOpen(enc, rp, cmd(enc));
	else if (gcOn) rp.visibilityResultBuffer = nil;  // a frame between counted ones (a kept descriptor may still name the buffer)
	enc->render = [[cmd(enc) renderCommandEncoderWithDescriptor:rp] retain];
	if (renderGroup >= 0 && renderGroup < 512) {
		enc->sampleEnc[renderGroup] = [enc->render retain];  // (the encoder itself, before any counting wrapper)
		enc->sampleKind[renderGroup] = 'R';
		id<MTLTexture> t0 = rp.colorAttachments[0].texture ?: rp.depthAttachment.texture;
		snprintf(enc->sampleInfo[renderGroup], 48, " [%dx%d L%d%s", t0 ? (int) t0.width : 0, t0 ? (int) t0.height : 0,
			(int) (rp.colorAttachments[0].texture ? rp.colorAttachments[0].loadAction : rp.depthAttachment.loadAction), rp.depthAttachment.texture ? " +depth" : "");
	}
	if (counted) enc->render = gcWrap(enc, enc->render, cmd(enc));
	enc->renderGroup = renderGroup;
	enc->renderSerial++;
	if (rpLog) {
		printf("mcopt-metal rp open #%d\n", enc->renderSerial);
		for (int i = 0; i < 8; i++)
			if (rp.colorAttachments[i].texture) rpLogTex("color", i, rp.colorAttachments[i].texture, rpLoad(rp.colorAttachments[i].loadAction));
		if (rp.depthAttachment.texture) rpLogTex("depth", 0, rp.depthAttachment.texture, rpLoad(rp.depthAttachment.loadAction));
		fflush(stdout);
	}
	[enc->render setViewport:(MTLViewport) {0, 0, enc->width, enc->height, 0, 1}];
	[enc->render setFrontFacingWinding:MTLWindingClockwise];  // vertex Y is flipped to keep GL/Vulkan row order, which mirrors winding too
	enc->tlDepthCleared = rp.depthAttachment.texture && rp.depthAttachment.loadAction == MTLLoadActionClear;
	enc->tlDepthClearValue = (float) rp.depthAttachment.clearDepth;
	enc->tlDepthWritten = 0;
}

// mc_tl_restart's attachment guard: 0 when the open render encoder is the standard pass a restart is known to keep exact (every colour a
// memory-backed single-sample 2D texture, depth a memory-backed single-sample Depth32Float, nothing marked dead: a pending discard would
// store don't-care and the reopened encoder would load garbage); else why not: 1 nothing open, 2 no colour, 3 a colour memoryless,
// 4 a colour multisampled or not 2D, 5 no depth, 6 depth not Depth32Float, 7 depth memoryless or multisampled, 8 a pending discard.
// (The backend binds no resolve or stencil attachments.)
int mc_tl_restart_ok(Enc *enc) {
	if (!enc->render) return 1;
	int colours = 0;
	for (int i = 0; i < enc->colorCount; i++) {
		id<MTLTexture> t = enc->colors[i];
		if (!t) continue;
		colours++;
		if (t.storageMode == MTLStorageModeMemoryless) return 3;
		if (t.sampleCount != 1 || t.textureType != MTLTextureType2D) return 4;
	}
	if (!colours) return 2;
	if (!enc->depth) return 5;
	if (enc->depth.pixelFormat != MTLPixelFormatDepth32Float) return 6;
	if (enc->depth.storageMode == MTLStorageModeMemoryless || enc->depth.sampleCount != 1) return 7;
	if (enc->dead) return 8;
	return 0;
}

// mc_tl_restart: the open render encoder ended and reopened on the same attachments, colours loaded back, so the draws before and
// after are passes of their own (a pass's fragments start after all its vertex work; -Dmcopt.own.tl.a1Split splits phase A's first
// part this way). mode 2: when the encoder opened with its depth cleared and nothing in it wrote depth since, the depth still holds
// that clear value: it isn't stored and the new encoder clears it to the same value. Otherwise (mode 1) depth is stored and loaded.
// Returns 0 nothing open, 1 reopened (depth kept), 2 reopened (depth cleared again).
int mc_tl_restart(Enc *enc, int mode) {
	if (!enc->render || mc_tl_restart_ok(enc) != 0) return 0;  // (not a supported pass: the caller's draws stay in this encoder)
	int dead = mode == 2 && enc->depth && enc->tlDepthCleared && !enc->tlDepthWritten;
	float v = enc->tlDepthClearValue;
	if (dead) enc->dead |= DEAD_DEPTH;
	endRender(enc);
	endBlit(enc);
	@autoreleasepool {
		MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
		for (int i = 0; i < enc->colorCount; i++) {
			if (!enc->colors[i]) continue;
			rp.colorAttachments[i].texture = enc->colors[i];
			rp.colorAttachments[i].loadAction = enc->colors[i].storageMode == MTLStorageModeMemoryless ? MTLLoadActionDontCare : MTLLoadActionLoad;
			rp.colorAttachments[i].storeAction = MTLStoreActionUnknown;
		}
		if (enc->depth) {
			rp.depthAttachment.texture = enc->depth;
			rp.depthAttachment.loadAction = dead ? MTLLoadActionClear : MTLLoadActionLoad;
			rp.depthAttachment.clearDepth = v;
			rp.depthAttachment.storeAction = MTLStoreActionUnknown;
		}
		openRender(enc, rp);
	}
	return 1 + dead;
}

// opt-in (cpuPass): enc's kept pass descriptor with every field mc_render_begin or openRender may have set on it
// before back at its default, except the attachments this pass sets anyway (colors it names, depth when it has one).
static MTLRenderPassDescriptor *keptPass(Enc *enc, int count, id<MTLTexture> const *colors, id<MTLTexture> depth) {
	MTLRenderPassDescriptor *rp = enc->cpuPassDesc;
	if (!rp) rp = enc->cpuPassDesc = [[MTLRenderPassDescriptor alloc] init];
	int was = enc->cpuPassColors;
	for (int i = 0; i < was; i++) {
		if (i < count && colors[i]) continue;
		MTLRenderPassColorAttachmentDescriptor *c = rp.colorAttachments[i];
		c.texture = nil;
		c.loadAction = MTLLoadActionDontCare;
		c.storeAction = MTLStoreActionDontCare;
		c.clearColor = MTLClearColorMake(0, 0, 0, 1);
	}
	enc->cpuPassColors = count;
	if (!depth) {
		MTLRenderPassDepthAttachmentDescriptor *d = rp.depthAttachment;
		d.texture = nil;
		d.loadAction = MTLLoadActionDontCare;
		d.storeAction = MTLStoreActionDontCare;
		d.clearDepth = 1.0;
	}
	rp.renderTargetWidth = 0;
	rp.renderTargetHeight = 0;
	rp.defaultRasterSampleCount = 0;
	if (enc->cpuPassSampled) {
		MTLRenderPassSampleBufferAttachmentDescriptor *sb = rp.sampleBufferAttachments[0];
		sb.sampleBuffer = nil;
		sb.startOfVertexSampleIndex = sb.endOfVertexSampleIndex = MTLCounterDontSample;
		sb.startOfFragmentSampleIndex = sb.endOfFragmentSampleIndex = MTLCounterDontSample;
		enc->cpuPassSampled = 0;
	}
	return rp;
}

/*
 * Starts a render pass. colors: `count` texture pointers (NULL = unused slot); clears: per color {doClear, r, g, b, a} as floats.
 * Region clears are expressed as a pass that loads, so partial clears go through mc_r_clear_rect.
 * Returns 0 when it opened a new encoder, 1 when the pass continues the open one (same attachments, nothing to clear),
 * 2 when it continues it after clearing depth in place.
 */
// Metal 4: builds a MTL4RenderPassDescriptor with the same attachment/load/store semantics and opens the MTL4 encoder with
// the two argument tables already set. There is no in-place depth clear shortcut here: the pass is rebuilt, which is exact.
// MCOPT_BINDLOG=1: the clear colours of the first render passes (both paths), to compare them 1:1.
static void clearlog(const char *path, int count, id<MTLTexture> const *colors, const float *clears, id<MTLTexture> depth) {
	if (!getenv("MCOPT_BINDLOG") || m4ClearLog >= 40) return;
	for (int i = 0; i < count; i++) {
		if (!colors[i] || clears[i * 5] == 0) continue;
		m4ClearLog++;
		const float *c = clears + i * 5;
		fprintf(stderr, "mcopt-clearlog %s: #%d mode %g color %.4f %.4f %.4f %.4f target %lux%lu depth %s\n", path, m4ClearLog,
			c[0], c[1], c[2], c[3], c[4], (unsigned long) colors[i].width, (unsigned long) colors[i].height, depth ? "yes" : "no");
	}
}

// (test draw: the clear pipeline for one colour format, no depth attachment)
static id<MTLRenderPipelineState> ctxTestPso(Ctx *ctx, MTLPixelFormat fmt) {
	MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
	pd.vertexFunction = [[ctx->builtins newFunctionWithName:@"clear_vs"] autorelease];
	pd.fragmentFunction = [[ctx->builtins newFunctionWithName:@"clear_fs"] autorelease];
	pd.colorAttachments[0].pixelFormat = fmt;
	return [ctx->device newRenderPipelineStateWithDescriptor:pd error:nil];
}

static id<MTLRenderPipelineState> ctxTestPsoDepth(Ctx *ctx, MTLPixelFormat fmt, MTLPixelFormat depthFmt) {
	MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
	pd.vertexFunction = [[ctx->builtins newFunctionWithName:@"clear_vs"] autorelease];
	pd.fragmentFunction = [[ctx->builtins newFunctionWithName:@"clear_fs"] autorelease];
	pd.colorAttachments[0].pixelFormat = fmt;
	pd.depthAttachmentPixelFormat = depthFmt;
	return [ctx->device newRenderPipelineStateWithDescriptor:pd error:nil];
}

static void m4tables(Enc *enc) {
	MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
	ad.maxBufferBindCount = 31;   // (vanilla's highest binding index + headroom)
	ad.maxTextureBindCount = 32;
	ad.maxSamplerStateBindCount = 16;
	ad.initializeBindings = YES;  // unbound slots read nil instead of whatever was there
	enc->vt4 = [enc->ctx->device newArgumentTableWithDescriptor:ad error:nil];
	enc->ft4 = [enc->ctx->device newArgumentTableWithDescriptor:ad error:nil];
	[ad release];
}

static int m4RenderBegin(Enc *enc, int count, id<MTLTexture> const *colors, const float *clears,
	id<MTLTexture> depth, int clearDepth, float depthValue, int width, int height) {
	endBlit4(enc);
	endRender(enc);
	clearlog("m4", count, colors, clears, depth);
	enc->colorCount = count;
	memcpy(enc->colors, colors, sizeof(id) * count);
	enc->depth = depth;
	@autoreleasepool {
		MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
		for (int i = 0; i < count; i++) {
			if (!colors[i]) continue;
			rp.colorAttachments[i].texture = colors[i];
			const float *cl = clears + i * 5;
			rp.colorAttachments[i].loadAction = cl[0] == 2 ? MTLLoadActionDontCare : cl[0] != 0 ? MTLLoadActionClear : MTLLoadActionLoad;
			if (rp.colorAttachments[i].loadAction == MTLLoadActionLoad && colors[i].storageMode == MTLStorageModeMemoryless) rp.colorAttachments[i].loadAction = MTLLoadActionDontCare;
			rp.colorAttachments[i].clearColor = MTLClearColorMake(cl[1], cl[2], cl[3], cl[4]);
			rp.colorAttachments[i].storeAction = MTLStoreActionUnknown;  // decided in endRender
			m4resident(enc, colors[i]);
		}
		if (depth) {
			rp.depthAttachment.texture = depth;
			rp.depthAttachment.loadAction = clearDepth ? MTLLoadActionClear : MTLLoadActionLoad;
			rp.depthAttachment.clearDepth = depthValue;
			rp.depthAttachment.storeAction = MTLStoreActionUnknown;
			m4resident(enc, depth);
		}
		if (count == 0 && !depth) {
			rp.renderTargetWidth = width;
			rp.renderTargetHeight = height;
			rp.defaultRasterSampleCount = 1;
		}
		enc->width = width;
		enc->height = height;
		if (!enc->vt4) m4tables(enc);
		enc->r4 = [[m4cmd(enc) renderCommandEncoderWithDescriptor:rp] retain];
		[rp release];
		// The classic encoder never sets a viewport: Metal defaults it to the render target. Mirror that exactly (the
		// width/height arguments are the pass's own sizes, 0 or a different scale on several passes; a small viewport would
		// clip every draw).
		{
			id<MTLTexture> t0 = nil;
			for (int i = 0; i < count && !t0; i++) t0 = colors[i];
			if (!t0) t0 = depth;
			if (t0) {
				if (m4Log >= 2 && ((int) t0.width != width || (int) t0.height != height))
					fprintf(stderr, "mcopt-metal4: pass args %dx%d vs target %lux%lu (using the target)\n", width, height,
						(unsigned long) t0.width, (unsigned long) t0.height);
				width = (int) t0.width; height = (int) t0.height;
			}
		}
		if (!enc->r4) { fprintf(stderr, "mcopt-metal4: no render encoder for pass %dx%d\n", width, height); return 0; }
		m4Passes++;
		if (count > 0 && colors[0]) m4lastPassTarget = colors[0];
		if (m4Log >= 2) {
			id<MTLTexture> tc = nil;
			for (int i = 0; i < count && !tc; i++) tc = colors[i];
			fprintf(stderr, "mcopt-metal4 pass #%ld: color %p %lux%lu fmt %lu depth %p load0 %d count %d\n", m4Passes,
				(void *) tc, (unsigned long) (tc ? tc.width : 0), (unsigned long) (tc ? tc.height : 0),
				(unsigned long) (tc ? tc.pixelFormat : 0), (void *) depth, count ? (int) (clears[0]) : -1, count);
		}
		[enc->r4 setArgumentTable:enc->vt4 atStages:MTLRenderStageVertex];
		[enc->r4 setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
		[enc->r4 setViewport:(MTLViewport) {0, 0, width, height, 0, 1}];
		// A Metal 4 render encoder does not default its scissor to the render target (a zero-sided scissor clips every draw:
		// the drawable then presents uninitialized memory, the magenta/garbage frames).
		[enc->r4 setScissorRect:(MTLScissorRect) {0, 0, width, height}];
		[enc->r4 setFrontFacingWinding:MTLWindingClockwise];
		// MCOPT_METAL4_TESTDRAW=2: a solid blue full-screen triangle right after the clear of every pass with a depth
		// attachment (the world passes). Blue there proves draws work in depth passes; the game's own draws then fail
		// specifically (bindings/pipeline), not the encoder.
		if (depth && count > 0 && enc->colors[0]) {
			const char *td = getenv("MCOPT_METAL4_TESTDRAW");
			if (td && td[0] == '2') {
				static id<MTLRenderPipelineState> testPso2;
				static MTLPixelFormat tf1, tf2;
				if (!testPso2 || tf1 != enc->colors[0].pixelFormat || tf2 != depth.pixelFormat) {
					tf1 = enc->colors[0].pixelFormat; tf2 = depth.pixelFormat;
					testPso2 = ctxTestPsoDepth(enc->ctx, tf1, tf2);
				}
				if (testPso2) {
					struct { float color[4]; float depth; float pad[3]; } c = {{0, 0, 1, 1}, 0, {0}};
					void *p = m4bytes(enc, sizeof c);
					if (p) {
						memcpy(p, &c, sizeof c);
						uint64_t addr = enc->ctx->m4.bytes[enc->m4slot].gpuAddress + ((uint8_t *) p - (uint8_t *) enc->ctx->m4.bytes[enc->m4slot].contents);
						[enc->vt4 setAddress:addr atIndex:0];
						[enc->ft4 setAddress:addr atIndex:0];
					}
					[enc->r4 setRenderPipelineState:testPso2];
					[enc->r4 setArgumentTable:enc->vt4 atStages:MTLRenderStageVertex];
					[enc->r4 setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
					[enc->r4 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
				}
			}
		}
		enc->tlDepthCleared = depth && clearDepth;
		enc->tlDepthClearValue = depthValue;
		enc->tlDepthWritten = 0;
		enc->renderSerial++;
	}
	return 0;
}

int mc_render_begin(Enc *enc, int count, id<MTLTexture> const *colors, const float *clears,
	id<MTLTexture> depth, int clearDepth, float depthValue, int width, int height) {
	if (enc->ctx->m4.enabled) return m4RenderBegin(enc, count, colors, clears, depth, clearDepth, depthValue, width, height);
	endBlit(enc);
	if (sameTargets(enc, count, colors, clears, depth)) {
		if (!clearDepth) return 1;
		foldDepthClear(enc, depthValue, width, height);
		return 2;
	}
	endRender(enc);
	clearlog("classic", count, colors, clears, depth);
	enc->colorCount = count;
	memcpy(enc->colors, colors, sizeof(id) * count);
	enc->depth = depth;
	@autoreleasepool {
		MTLRenderPassDescriptor *rp = cpuPass ? keptPass(enc, count, colors, depth) : [MTLRenderPassDescriptor renderPassDescriptor];  // opt-in
		for (int i = 0; i < count; i++) {
			if (!colors[i]) continue;
			MTLRenderPassColorAttachmentDescriptor *c = rp.colorAttachments[i];
			c.texture = colors[i];
			const float *cl = clears + i * 5;
			// cl[0]: 0 load, 1 clear, 2 don't care (the pass overwrites every pixel; mcopt.metal.pack's full-screen passes).
			c.loadAction = cl[0] == 2 ? MTLLoadActionDontCare : cl[0] != 0 ? MTLLoadActionClear : MTLLoadActionLoad;
			if (c.loadAction == MTLLoadActionLoad && colors[i].storageMode == MTLStorageModeMemoryless) c.loadAction = MTLLoadActionDontCare;
			c.clearColor = MTLClearColorMake(cl[1], cl[2], cl[3], cl[4]);
			c.storeAction = MTLStoreActionUnknown;  // decided in endRender
		}
		if (depth) {
			rp.depthAttachment.texture = depth;
			rp.depthAttachment.loadAction = clearDepth ? MTLLoadActionClear : MTLLoadActionLoad;
			rp.depthAttachment.clearDepth = depthValue;
			rp.depthAttachment.storeAction = MTLStoreActionUnknown;
		}
		if (count == 0 && !depth) {
			rp.renderTargetWidth = width;
			rp.renderTargetHeight = height;
			rp.defaultRasterSampleCount = 1;
		}
		enc->width = width;
		enc->height = height;
		openRender(enc, rp);
		if (cpuPass && enc->samples) enc->cpuPassSampled = 1;
	}
	return 0;
}

// -Dmcopt.metal.passTest=N,MODE (measurement only): N empty render passes at the head of the frame (every 20th), profiled like the frame's
// own (encoder log). MODE bits: 1 a depth attachment too, 2 each pass in its own command buffer (committed at once), 4 the passes target
// mips 0..N-1 of one texture (else N separate 256x32 textures), 8 load instead of clear, 16 the test textures untracked (no hazard tracking).
static id<MTLTexture> ptColor[16], ptDepth[16], ptMipColor, ptMipDepth;
static int ptMode = -1;
static id<MTLTexture> ptTexture(Ctx *ctx, MTLPixelFormat format, int w, int h, int mips, int untracked) {
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:mips > 1];
	if (mips > 1) d.mipmapLevelCount = mips;
	d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
	d.storageMode = MTLStorageModePrivate;
	if (untracked) d.hazardTrackingMode = MTLHazardTrackingModeUntracked;
	return [ctx->device newTextureWithDescriptor:d];
}
void mc_pass_test(Enc *enc, int n, int mode) {
	if (n <= 0 || enc->ctx->m4.enabled) return;  // measurement-only, classic path

	if (n > 8) n = 8;
	Ctx *ctx = enc->ctx;
	@autoreleasepool {
		if (ptMode != mode) {
			int un = (mode & 16) != 0;
			for (int i = 0; i < 16; i++) {
				[ptColor[i] release]; [ptDepth[i] release];
				ptColor[i] = ptTexture(ctx, MTLPixelFormatRGBA8Unorm, 256, 32, 1, un);
				ptDepth[i] = ptTexture(ctx, MTLPixelFormatDepth32Float, 256, 32, 1, un);
			}
			[ptMipColor release]; [ptMipDepth release];
			ptMipColor = ptTexture(ctx, MTLPixelFormatRGBA8Unorm, 2048, 2048, 9, un);
			ptMipDepth = nil;
			ptMode = mode;
		}
		endRender(enc);
		endBlit(enc);
		for (int i = 0; i < n; i++) {
			MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
			id<MTLTexture> c = (mode & 4) ? ptMipColor : ptColor[i];
			rp.colorAttachments[0].texture = c;
			if (mode & 4) rp.colorAttachments[0].level = i;
			rp.colorAttachments[0].loadAction = (mode & 8) ? MTLLoadActionLoad : MTLLoadActionClear;
			rp.colorAttachments[0].storeAction = MTLStoreActionStore;
			if ((mode & 1) && !(mode & 4)) {
				rp.depthAttachment.texture = ptDepth[i];
				rp.depthAttachment.loadAction = MTLLoadActionClear;
				rp.depthAttachment.storeAction = MTLStoreActionStore;
			}
			int group = -1;
			if (enc->samples && enc->sampleCount + 4 <= (int) enc->samples.sampleCount) {
				MTLRenderPassSampleBufferAttachmentDescriptor *sd = rp.sampleBufferAttachments[0];
				sd.sampleBuffer = enc->samples;
				sd.startOfVertexSampleIndex = enc->sampleCount;
				sd.endOfVertexSampleIndex = enc->sampleCount + 1;
				sd.startOfFragmentSampleIndex = enc->sampleCount + 2;
				sd.endOfFragmentSampleIndex = enc->sampleCount + 3;
				group = enc->sampleCount / 4;
				enc->sampleCount += 4;
			}
			id<MTLCommandBuffer> cb = (mode & 2) ? [ctx->queue commandBuffer] : cmd(enc);
			id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
			re.label = @"passtest";
			if (group >= 0 && group < 512) {
				enc->sampleEnc[group] = [re retain];
				enc->sampleKind[group] = 'R';
				snprintf(enc->sampleInfo[group], 48, " [%dx%d m%d L%d%s S1]", (int) c.width >> ((mode & 4) ? i : 0), (int) c.height >> ((mode & 4) ? i : 0),
					(mode & 4) ? i : 0, (mode & 8) ? 1 : 2, rp.depthAttachment.texture ? " +depth" : "");
			}
			[re endEncoding];
			if (mode & 2) [cb commit];
		}
	}
}

// Terrain occlusion (mcterrain.m) only: ends the open render encoder with every live attachment stored and returns a
// concurrent compute encoder (dispatches overlap unless a barrier orders them) for work that reads them; mc_render_resume
// then reopens the pass on the same attachments with their contents loaded back. The reopened encoder has no state but the
// viewport and winding: the caller rebinds the rest.
id<MTLComputeCommandEncoder> mc_render_suspend(Enc *enc) {
	if (enc->ctx->m4.enabled) return nil;  // (renderer proprio: stage 3)
	if (rpLog) printf("mcopt-metal rp suspend (a split: compute between the pass's encoders)\n");
	endRender(enc);
	endBlit(enc);  // MetalTerrain's held arena copies, recorded just before
	return mc_profiled_compute(enc, cmd(enc), MTLDispatchTypeConcurrent);
}

void mc_render_resume(Enc *enc, id<MTLComputeCommandEncoder> compute) {
	[compute endEncoding];
	[compute release];
	@autoreleasepool {
		MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
		for (int i = 0; i < enc->colorCount; i++) {
			if (!enc->colors[i]) continue;
			rp.colorAttachments[i].texture = enc->colors[i];
			rp.colorAttachments[i].loadAction = enc->colors[i].storageMode == MTLStorageModeMemoryless ? MTLLoadActionDontCare : MTLLoadActionLoad;
			rp.colorAttachments[i].storeAction = MTLStoreActionUnknown;
		}
		if (enc->depth) {
			rp.depthAttachment.texture = enc->depth;
			rp.depthAttachment.loadAction = MTLLoadActionLoad;
			rp.depthAttachment.storeAction = MTLStoreActionUnknown;
		}
		openRender(enc, rp);
	}
}

// Metal 4 has no setVertexBytes/setFragmentBytes: the block goes into the frame slot's staging buffer and the argument
// tables get its address. 256-byte aligned; 2 MiB a slot a frame (vanilla's uniform blocks are tiny).
// The working microbench (tools/metal4_bench.m) binds its resources and *then* sets the argument table, and it renders
// identical pixels. The backend sets the table once per pass, before the game's binds. Metal documents the snapshot as
// happening when a draw is encoded, but this is the one ordering difference left, so mirror the proven one: refresh the
// encoder's table bindings right before each draw (two driver calls; revisit if profiling shows it matters).
static void m4syncTables(Enc *enc) {
	if (!enc->r4) return;
	[enc->r4 setArgumentTable:enc->vt4 atStages:MTLRenderStageVertex];
	[enc->r4 setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
}

static void *m4bytes(Enc *enc, int length) {
	Metal4Frame *m = &enc->ctx->m4;
	uint64_t need = ((uint64_t) length + 255) & ~(uint64_t) 255;
	id<MTLBuffer> b = m->bytes[enc->m4slot];
	if (enc->bytesOffset + need > b.length) {
		if (!metal4FrameLogged++) fprintf(stderr, "mcopt-metal4: byte staging overflow (%d bytes), binding skipped\n", length);
		return NULL;
	}
	void *p = (uint8_t *) b.contents + enc->bytesOffset;
	enc->bytesOffset += need;
	m4resident(enc, b);
	return p;
}

void mc_r_pipeline(Enc *enc, id<MTLRenderPipelineState> pso, id<MTLDepthStencilState> depth, int cull, int wireframe,
	float biasConstant, float biasSlope, int primitive) {
	if (enc->ctx->m4.enabled) {
		id<MTL4RenderCommandEncoder> r = enc->r4;
		if (!pso) m4NilPso++;
		if (!r) m4NilEnc++;
		[r setRenderPipelineState:pso];
		if (depth) [r setDepthStencilState:depth];
		if (depth && depth.label.length) enc->tlDepthWritten = 1;
		[r setCullMode:cull ? MTLCullModeBack : MTLCullModeNone];
		[r setTriangleFillMode:wireframe ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
		[r setDepthBias:biasConstant slopeScale:biasSlope clamp:0];
		enc->primitive = (MTLPrimitiveType) primitive;
		return;
	}
	id<MTLRenderCommandEncoder> r = enc->render;
	[r setRenderPipelineState:pso];
	if (depth) [r setDepthStencilState:depth];
	if (depth && depth.label.length) enc->tlDepthWritten = 1;  // (a writing depth state: mc_depth_state_new labels it)
	[r setCullMode:cull ? MTLCullModeBack : MTLCullModeNone];
	[r setTriangleFillMode:wireframe ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
	[r setDepthBias:biasConstant slopeScale:biasSlope clamp:0];
	enc->primitive = (MTLPrimitiveType) primitive;
}

// MCOPT_BINDLOG=1: the first few buffer-0 bindings of each path (address/offset and, for shared storage, the first four
// floats the shader will read). Comparing a world draw between the classic and the Metal 4 path finds a wrong binding.
static int m4BindLog;
static int m4VbLog;
static void vblog(const char *path, int index, id<MTLBuffer> buffer, uint64_t offset) {
	if (!getenv("MCOPT_BINDLOG") || m4VbLog >= 30) return;
	m4VbLog++;
	fprintf(stderr, "mcopt-vblog %s: #%d index %d ptr 0x%lx len %lu off %llu\n", path, m4VbLog, index,
		(unsigned long) buffer.contents, (unsigned long) buffer.length, (unsigned long long) offset);
}
static void bindlog(const char *path, int index, id<MTLBuffer> buffer, uint64_t offset, id<MTLTexture> depth) {
	if (!getenv("MCOPT_BINDLOG") || m4BindLog >= 60) return;
	// (only world passes: a depth attachment is open; GUI/overlay passes have none, so the sequences line up)
	if (!depth) return;
	m4BindLog++;
	float v[4] = {0};
	if ((buffer.storageMode == MTLStorageModeShared || buffer.storageMode == MTLStorageModeManaged) && buffer.contents && offset + 16 <= buffer.length)
		memcpy(v, (uint8_t *) buffer.contents + offset, 16);
	fprintf(stderr, "mcopt-bindlog %s: #%d index %d ptr 0x%lx len %lu off %llu first4 %.6g %.6g %.6g %.6g\n",
		path, m4BindLog, index, (unsigned long) buffer.contents, (unsigned long) buffer.length,
		(unsigned long long) offset, v[0], v[1], v[2], v[3]);
}

void mc_r_buffer(Enc *enc, int index, id<MTLBuffer> buffer, uint64_t offset) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, buffer);
		if (index > m4MaxBuf) { m4MaxBuf = index; if (m4Log) fprintf(stderr, "mcopt-metal4: buffer bind index %d (table max 30)\n", index); }
		bindlog("m4", index, buffer, offset, enc->depth);
		[enc->vt4 setAddress:(buffer.gpuAddress + offset) atIndex:index];
		[enc->ft4 setAddress:(buffer.gpuAddress + offset) atIndex:index];
		return;
	}
	bindlog("classic", index, buffer, offset, enc->depth);
	[enc->render setVertexBuffer:buffer offset:offset atIndex:index];
	[enc->render setFragmentBuffer:buffer offset:offset atIndex:index];
}

void mc_r_vertex_buffer(Enc *enc, int index, id<MTLBuffer> buffer, uint64_t offset) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, buffer);
		if (index > m4MaxBuf) { m4MaxBuf = index; if (m4Log) fprintf(stderr, "mcopt-metal4: vertex buffer bind index %d (table max 30)\n", index); }
		vblog("m4", index, buffer, offset);
		[enc->vt4 setAddress:(buffer.gpuAddress + offset) atIndex:index];
		return;
	}
	vblog("classic", index, buffer, offset);
	[enc->render setVertexBuffer:buffer offset:offset atIndex:index];
}

static int m4ByLog;
static void bylog(const char *path, int index, const void *bytes, int length) {
	if (!getenv("MCOPT_BINDLOG") || m4ByLog >= 12) return;
	m4ByLog++;
	const float *f = (const float *) bytes;
	fprintf(stderr, "mcopt-bylog %s: #%d index %d len %d first8 %g %g %g %g %g %g %g %g\n", path, m4ByLog, index, length,
		f[0], f[1], f[2], f[3], length >= 32 ? f[4] : 0, length >= 32 ? f[5] : 0, length >= 32 ? f[6] : 0, length >= 32 ? f[7] : 0);
}

void mc_r_bytes(Enc *enc, int index, const void *bytes, int length) {
	bylog(enc->ctx->m4.enabled ? "m4" : "classic", index, bytes, length);
	// A uniform block's std140 size isn't always a multiple of 16, but the translated MSL struct is (its alignment): bind the
	// struct's size, zero-padded. Every member keeps its bytes; only the struct's tail padding was outside (Metal API validation:
	// "has space for N bytes, but argument has a length(N+4..8)").
	int padded = (length + 15) & ~15;
	uint8_t tmp[4096];
	if (padded != length && padded <= (int) sizeof tmp) {
		memcpy(tmp, bytes, length);
		memset(tmp + length, 0, padded - length);
		bytes = tmp;
		length = padded;
	}
	if (enc->ctx->m4.enabled) {
		void *p = m4bytes(enc, length);
		if (!p) return;
		memcpy(p, bytes, (size_t) length);
		[enc->vt4 setAddress:(enc->ctx->m4.bytes[enc->m4slot].gpuAddress + (uint8_t *) p - (uint8_t *) enc->ctx->m4.bytes[enc->m4slot].contents) atIndex:index];
		[enc->ft4 setAddress:(enc->ctx->m4.bytes[enc->m4slot].gpuAddress + (uint8_t *) p - (uint8_t *) enc->ctx->m4.bytes[enc->m4slot].contents) atIndex:index];
		return;
	}
	[enc->render setVertexBytes:bytes length:length atIndex:index];
	[enc->render setFragmentBytes:bytes length:length atIndex:index];
}

void mc_r_texture(Enc *enc, int index, id<MTLTexture> texture, id<MTLSamplerState> sampler) {
	if (enc->ctx->m4.enabled) {
		m4resident(enc, texture);
		if (index > m4MaxTex) { m4MaxTex = index; if (m4Log) fprintf(stderr, "mcopt-metal4: texture bind index %d (table max 31)\n", index); }
		if (getenv("MCOPT_METAL4_TEXLOG")) {
			static id seen[32];
			static int seenCount;
			int known = 0;
			for (int i = 0; i < seenCount; i++) if (seen[i] == texture) { known = 1; break; }
			if (!known && seenCount < 32) {
				seen[seenCount++] = texture;
				fprintf(stderr, "mcopt-texlog: bind index %d %lux%lu fmt %lu mips %lu layers %lu\n", index,
					(unsigned long) texture.width, (unsigned long) texture.height, (unsigned long) texture.pixelFormat,
					(unsigned long) texture.mipmapLevelCount, (unsigned long) texture.arrayLength);
			}
		}
		if (getenv("MCOPT_METAL4_DUMPTEX") && texture.width * texture.height >= 64 * 64) {
			int known = 0;
			for (int i = 0; i < m4DumpCount && i < 4; i++) if (m4DumpTex[i] == texture) known = 1;
			if (!known && m4DumpCount < 4) {
				m4DumpTex[m4DumpCount] = [texture retain];  // (debug probe: hold it)
				fprintf(stderr, "mcopt-metal4: dump candidate %d: %lux%lu fmt %lu index %d\n", m4DumpCount,
					(unsigned long) texture.width, (unsigned long) texture.height, (unsigned long) texture.pixelFormat, index);
				m4DumpCount++;
			}
		}
		[enc->vt4 setTexture:texture.gpuResourceID atIndex:index];
		[enc->ft4 setTexture:texture.gpuResourceID atIndex:index];
		if (sampler) {
			[enc->vt4 setSamplerState:sampler.gpuResourceID atIndex:index];
			[enc->ft4 setSamplerState:sampler.gpuResourceID atIndex:index];
		}
		return;
	}
	[enc->render setVertexTexture:texture atIndex:index];
	[enc->render setFragmentTexture:texture atIndex:index];
	if (sampler) {
		[enc->render setVertexSamplerState:sampler atIndex:index];
		[enc->render setFragmentSamplerState:sampler atIndex:index];
	}
}

void mc_r_scissor(Enc *enc, int x, int y, int w, int h) {
	if (enc->ctx->m4.enabled) { [enc->r4 setScissorRect:(MTLScissorRect) {x, y, w, h}]; return; }
	[enc->render setScissorRect:(MTLScissorRect) {x, y, w, h}];
}

// A buffer the vertex stage reaches through a GPU address stored in another buffer (bindless) must be made resident.
void mc_r_use(Enc *enc, id<MTLBuffer> buffer) {
	if (enc->ctx->m4.enabled) { m4resident(enc, buffer); return; }  // MTL4 has no useResource: residency set instead
	[enc->render useResource:buffer usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
}
static int m4IxLog;
void mc_r_index(Enc *enc, id<MTLBuffer> buffer, int intIndices) {
	if (getenv("MCOPT_BINDLOG") && m4IxLog < 10) {
		m4IxLog++;
		fprintf(stderr, "mcopt-ixlog %s: #%d len %lu int32 %d\n", enc->ctx->m4.enabled ? "m4" : "classic",
			m4IxLog, (unsigned long) buffer.length, intIndices);
	}
	enc->indexBuffer = buffer;
	enc->indexType = intIndices ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
	enc->indexSize = intIndices ? 4 : 2;
}

static void drawFan(Enc *enc, int firstVertex, int vertexCount, int instances, int firstInstance) {
	if (vertexCount < 3) return;
	id<MTLBuffer> ib = enc->ctx->fanIndices;
	if (enc->ctx->m4.enabled) {
		m4resident(enc, ib);
		[enc->r4 drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:(vertexCount - 2) * 3 indexType:MTLIndexTypeUInt32
			indexBuffer:ib.gpuAddress indexBufferLength:ib.length instanceCount:instances baseVertex:firstVertex baseInstance:firstInstance];
		return;
	}
	[enc->render drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:(vertexCount - 2) * 3 indexType:MTLIndexTypeUInt32
		indexBuffer:ib indexBufferOffset:0 instanceCount:instances baseVertex:firstVertex baseInstance:firstInstance];
}

void mc_r_draw(Enc *enc, int vertexCount, int instances, int firstVertex, int firstInstance) {
	if (enc->primitive == FAN_PRIMITIVE) {
		drawFan(enc, firstVertex, vertexCount, instances, firstInstance);
		return;
	}
	if (enc->ctx->m4.enabled) {
		m4Draws++;
		m4syncTables(enc);
		[enc->r4 drawPrimitives:enc->primitive vertexStart:firstVertex vertexCount:vertexCount instanceCount:instances baseInstance:firstInstance];
		return;
	}
	[enc->render drawPrimitives:enc->primitive vertexStart:firstVertex vertexCount:vertexCount instanceCount:instances baseInstance:firstInstance];
}

void mc_r_draw_indexed(Enc *enc, int indexCount, int instances, int firstIndex, int baseVertex, int firstInstance) {
	// Indexed fans only come with the game's sequential index buffer, so index i is vertex i.
	if (enc->primitive == FAN_PRIMITIVE) {
		drawFan(enc, baseVertex + firstIndex, indexCount, instances, firstInstance);
		return;
	}
	if (enc->ctx->m4.enabled) {
		id<MTLBuffer> ib = enc->indexBuffer;
		if (!ib) return;
		uint64_t off = (uint64_t) firstIndex * enc->indexSize;
		m4resident(enc, ib);
		m4DrawIndexed++;
		m4syncTables(enc);
		[enc->r4 drawIndexedPrimitives:enc->primitive indexCount:indexCount indexType:enc->indexType
			indexBuffer:(ib.gpuAddress + off) indexBufferLength:(NSUInteger) (ib.length - off)
			instanceCount:instances baseVertex:baseVertex baseInstance:firstInstance];
		return;
	}
	[enc->render drawIndexedPrimitives:enc->primitive indexCount:indexCount indexType:enc->indexType indexBuffer:enc->indexBuffer
		indexBufferOffset:(NSUInteger) firstIndex * enc->indexSize instanceCount:instances baseVertex:baseVertex baseInstance:firstInstance];
}

// params: drawCount × {firstIndex, indexCount, vertexOffset} (VkMultiDrawIndexedInfoEXT layout).
void mc_r_multi_draw_indexed(Enc *enc, const int *params, int drawCount, int instances, int firstInstance) {
	for (int i = 0; i < drawCount; i++, params += 3) {
		if (enc->ctx->m4.enabled) {
			id<MTLBuffer> ib = enc->indexBuffer;
			if (!ib) return;
			uint64_t off = (uint64_t) params[0] * enc->indexSize;
			m4resident(enc, ib);
			[enc->r4 drawIndexedPrimitives:enc->primitive indexCount:params[1] indexType:enc->indexType
				indexBuffer:(ib.gpuAddress + off) indexBufferLength:(NSUInteger) (ib.length - off)
				instanceCount:instances baseVertex:params[2] baseInstance:firstInstance];
			continue;
		}
		[enc->render drawIndexedPrimitives:enc->primitive indexCount:params[1] indexType:enc->indexType indexBuffer:enc->indexBuffer
			indexBufferOffset:(NSUInteger) params[0] * enc->indexSize instanceCount:instances baseVertex:params[2] baseInstance:firstInstance];
	}
}

// GL-style separate arrays: byte offsets into the index buffer, index counts, base vertices.
void mc_r_multi_draw_indexed_separate(Enc *enc, const uint64_t *offsets, const int *counts, const int *baseVertices, int drawCount) {
	for (int i = 0; i < drawCount; i++) {
		if (enc->ctx->m4.enabled) {
			id<MTLBuffer> ib = enc->indexBuffer;
			if (!ib) return;
			m4resident(enc, ib);
			[enc->r4 drawIndexedPrimitives:enc->primitive indexCount:counts[i] indexType:enc->indexType
				indexBuffer:(ib.gpuAddress + offsets[i]) indexBufferLength:(NSUInteger) (ib.length - offsets[i])
				instanceCount:1 baseVertex:baseVertices[i] baseInstance:0];
			continue;
		}
		[enc->render drawIndexedPrimitives:enc->primitive indexCount:counts[i] indexType:enc->indexType indexBuffer:enc->indexBuffer
			indexBufferOffset:offsets[i] instanceCount:1 baseVertex:baseVertices[i] baseInstance:0];
	}
}

// params: drawCount × {firstVertex, vertexCount} (VkMultiDrawInfoEXT layout).
void mc_r_multi_draw(Enc *enc, const int *params, int drawCount, int instances, int firstInstance) {
	for (int i = 0; i < drawCount; i++, params += 2) {
		if (enc->ctx->m4.enabled) {
			[enc->r4 drawPrimitives:enc->primitive vertexStart:params[0] vertexCount:params[1] instanceCount:instances baseInstance:firstInstance];
			continue;
		}
		[enc->render drawPrimitives:enc->primitive vertexStart:params[0] vertexCount:params[1] instanceCount:instances baseInstance:firstInstance];
	}
}

void mc_r_multi_draw_separate(Enc *enc, const int *firsts, const int *counts, int drawCount) {
	for (int i = 0; i < drawCount; i++) {
		if (enc->ctx->m4.enabled) {
			[enc->r4 drawPrimitives:enc->primitive vertexStart:firsts[i] vertexCount:counts[i]];
			continue;
		}
		[enc->render drawPrimitives:enc->primitive vertexStart:firsts[i] vertexCount:counts[i]];
	}
}

void mc_r_draw_indexed_indirect(Enc *enc, id<MTLBuffer> buffer, uint64_t offset, int drawCount) {
	for (int i = 0; i < drawCount; i++) {
		if (enc->ctx->m4.enabled) {
			id<MTLBuffer> ib = enc->indexBuffer;
			if (!ib) return;
			m4resident(enc, ib);
			m4resident(enc, buffer);
			m4DrawIndirect++;
			m4syncTables(enc);
			[enc->r4 drawIndexedPrimitives:enc->primitive indexType:enc->indexType indexBuffer:ib.gpuAddress
				indexBufferLength:ib.length indirectBuffer:(buffer.gpuAddress + offset + (uint64_t) i * 20)];
			continue;
		}
		[enc->render drawIndexedPrimitives:enc->primitive indexType:enc->indexType indexBuffer:enc->indexBuffer indexBufferOffset:0
			indirectBuffer:buffer indirectBufferOffset:offset + (uint64_t) i * 20];
	}
}

void mc_r_draw_indirect(Enc *enc, id<MTLBuffer> buffer, uint64_t offset, int drawCount) {
	for (int i = 0; i < drawCount; i++) {
		if (enc->ctx->m4.enabled) {
			m4resident(enc, buffer);
			[enc->r4 drawPrimitives:enc->primitive indirectBuffer:(buffer.gpuAddress + offset + (uint64_t) i * 16)];
			continue;
		}
		[enc->render drawPrimitives:enc->primitive indirectBuffer:buffer indirectBufferOffset:offset + (uint64_t) i * 16];
	}
}

void mc_r_debug_push(Enc *enc, const char *label) {
	@autoreleasepool {
		if (enc->ctx->m4.enabled) { [enc->r4 pushDebugGroup:[NSString stringWithUTF8String:label]]; return; }
		[enc->render pushDebugGroup:[NSString stringWithUTF8String:label]];
	}
}

void mc_r_debug_pop(Enc *enc) {
	if (enc->ctx->m4.enabled) { [enc->r4 popDebugGroup]; return; }
	[enc->render popDebugGroup];
}

// Clears part of a color and/or depth texture by drawing a scissored full-screen triangle (Metal can only clear whole attachments).
// depth < 0 leaves the depth texture untouched.
void mc_clear_rect(Enc *enc, id<MTLTexture> color, id<MTLTexture> depthTex, float r, float g, float b, float a, float depth,
	int x, int y, int w, int h, int mip) {
	endBlit(enc);
	endRender(enc);
	Ctx *ctx = enc->ctx;
	@autoreleasepool {
		NSNumber *key = @(((NSUInteger) (color ? color.pixelFormat : 0) << 16) | (depthTex ? depthTex.pixelFormat : 0));
		id<MTLRenderPipelineState> pso = ctx->clearPipelines[key];
		if (!pso) {
			MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
			pd.vertexFunction = [[ctx->builtins newFunctionWithName:@"clear_vs"] autorelease];
			pd.fragmentFunction = color ? [[ctx->builtins newFunctionWithName:@"clear_fs"] autorelease] : nil;
			if (color) pd.colorAttachments[0].pixelFormat = color.pixelFormat;
			if (depthTex) pd.depthAttachmentPixelFormat = depthTex.pixelFormat;
			pso = [ctx->device newRenderPipelineStateWithDescriptor:pd error:nil];
			ctx->clearPipelines[key] = pso;
			[pso release];
		}
		MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
		if (color) {
			rp.colorAttachments[0].texture = color;
			rp.colorAttachments[0].level = mip;
			rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
			rp.colorAttachments[0].storeAction = MTLStoreActionStore;
		}
		if (depthTex) {
			rp.depthAttachment.texture = depthTex;
			rp.depthAttachment.level = mip;
			rp.depthAttachment.loadAction = MTLLoadActionLoad;
			rp.depthAttachment.storeAction = MTLStoreActionStore;
		}
		struct { float color[4]; float depth; float pad[3]; } c = {{r, g, b, a}, depth < 0 ? 0 : depth, {0}};
		if (enc->ctx->m4.enabled) {
			MTL4RenderPassDescriptor *rp4 = [MTL4RenderPassDescriptor new];
			if (color) {
				rp4.colorAttachments[0].texture = color;
				rp4.colorAttachments[0].level = mip;
				rp4.colorAttachments[0].loadAction = MTLLoadActionLoad;
				rp4.colorAttachments[0].storeAction = MTLStoreActionStore;
				m4resident(enc, color);
			}
			if (depthTex) {
				rp4.depthAttachment.texture = depthTex;
				rp4.depthAttachment.level = mip;
				rp4.depthAttachment.loadAction = MTLLoadActionLoad;
				rp4.depthAttachment.storeAction = MTLStoreActionStore;
				m4resident(enc, depthTex);
			}
			if (!enc->vt4) m4tables(enc);
			enc->r4 = [[m4cmd(enc) renderCommandEncoderWithDescriptor:rp4] retain];
			[rp4 release];
			[enc->r4 setViewport:(MTLViewport) {0, 0, (double) (color ? color.width : depthTex ? depthTex.width : w), (double) (color ? color.height : depthTex ? depthTex.height : h), 0, 1}];
			[enc->r4 setRenderPipelineState:pso];
			[enc->r4 setDepthStencilState:depth >= 0 ? ctx->depthWrite : ctx->depthKeep];
			[enc->r4 setScissorRect:(MTLScissorRect) {x, y, w, h}];
			[enc->r4 setArgumentTable:enc->vt4 atStages:MTLRenderStageVertex];
			[enc->r4 setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
			void *p = m4bytes(enc, sizeof c);
			if (p) {
				memcpy(p, &c, sizeof c);
				uint64_t addr = enc->ctx->m4.bytes[enc->m4slot].gpuAddress + (uint8_t *) p - (uint8_t *) enc->ctx->m4.bytes[enc->m4slot].contents;
				[enc->vt4 setAddress:addr atIndex:0];
				[enc->ft4 setAddress:addr atIndex:0];
			}
			[enc->r4 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
			[enc->r4 endEncoding];
			[enc->r4 release];
			enc->r4 = nil;
			return;
		}
		id<MTLRenderCommandEncoder> re = [cmd(enc) renderCommandEncoderWithDescriptor:rp];
		[re setRenderPipelineState:pso];
		[re setDepthStencilState:depth >= 0 ? ctx->depthWrite : ctx->depthKeep];
		[re setScissorRect:(MTLScissorRect) {x, y, w, h}];
		[re setVertexBytes:&c length:sizeof c atIndex:0];
		[re setFragmentBytes:&c length:sizeof c atIndex:0];
		[re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
		[re endEncoding];
	}
}

// ---- surface ----

void mc_layer_configure(Ctx *ctx, CAMetalLayer *layer, int width, int height, int vsync) {
	if (getenv("MCOPT_METAL4_LOG")) fprintf(stderr, "mcopt-metal4: layer configure %p %dx%d vsync %d\n", (void *) layer, width, height, vsync);
	layer.device = ctx->device;
	layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
	layer.framebufferOnly = YES;
	layer.drawableSize = CGSizeMake(width, height);
	// vsync: bit 0 = display sync; bits 8-15 = maximumDrawableCount (0 = the default, 3; -Dmcopt.metal.drawables)
	layer.displaySyncEnabled = (vsync & 1) != 0;
	if (getenv("MCOPT_METAL4_SYNC")) layer.displaySyncEnabled = YES;  // (diagnosis: force display sync)
	int drawables = (vsync >> 8) & 0xff;
	layer.maximumDrawableCount = drawables == 2 || drawables == 3 ? drawables : 3;
}

// ---- present pacing ----
// Minecraft renders far more frames than the display shows, and every present costs the copy pass in mc_present plus
// WindowServer work. Paced, only the last frame that can still make the next refresh is presented; the others render in
// full and are dropped before the copy, as the compositor would have dropped them. The refresh grid comes from a display
// link on the main display (presented handlers report no presentedTime on some displays, the rig's among them). The lead
// is the measured encode-to-GPU-done time of presented frames plus the caller's margin for the compositor's latch.
static _Atomic double nextRefresh, refreshPeriod;
static double pacedFor, lastPace, frameInterval;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // CVDisplayLink: its replacement needs a run loop to deliver on
static CVReturn onRefresh(CVDisplayLinkRef link, const CVTimeStamp *now, const CVTimeStamp *next, CVOptionFlags flags, CVOptionFlags *outFlags, void *user) {
	static double hostSeconds;
	if (hostSeconds == 0) {
		mach_timebase_info_data_t tb;
		mach_timebase_info(&tb);
		hostSeconds = (double) tb.numer / tb.denom / 1e9;
	}
	nextRefresh = next->hostTime * hostSeconds; // host time is CACurrentMediaTime's clock
	refreshPeriod = next->videoTimeScale ? (double) next->videoRefreshPeriod / next->videoTimeScale : 0;
	return kCVReturnSuccess;
}

static void startDisplayLink(void) {
	CVDisplayLinkRef link;
	if (CVDisplayLinkCreateWithCGDisplay(CGMainDisplayID(), &link) != kCVReturnSuccess) return;
	CVDisplayLinkSetOutputCallback(link, onRefresh, NULL);
	CVDisplayLinkStart(link); // runs for the life of the process
}
#pragma clang diagnostic pop

// 1 if this frame should be presented: it is the first to make some refresh, and the next one, allowing it twice the
// usual frame interval, would miss it. Frame times jitter, so with one interval of slack the frame after a skip often came
// in late and ~1 refresh in 11 got nothing new (55.6 presents/s at 60 Hz); two give 59.7 at the same fps.
// -Dmcopt.metal.paceAdapt (opt-in): the margin learns the compositor's latch from scanout times. Every paced present registers
// a presented handler with the refresh it was aimed at (paceTarget). If the frame reached the screen more than half a refresh
// after that, it missed the latch (on the laptop's 120 Hz panel such a frame shows a refresh late, or ~1.9 ms after the next
// refresh, right before its successor: the paired presents of LATENCY.md lt4), and the lead grows by PACE_UP; a frame on time
// shrinks it by PACE_DOWN. That settles at about PACE_DOWN / PACE_UP (2%) late frames, just at the latch deadline. Without
// scanout times (presentedTime 0, as on the mini's display) nothing changes: the margin stays the caller's.
static int paceAdapt;
static _Atomic double paceExtra;  // seconds added to the caller's margin
static double paceTarget;         // the refresh the frame being presented was paced for (render thread)
#define PACE_UP 0.00025
#define PACE_DOWN 0.000005
#define PACE_EXTRA_MAX 0.006
void mc_pace_adapt(int on) { paceAdapt = on; }
double mc_pace_extra_ms(void) { return paceExtra * 1e3; }
static void paceWatch(id<CAMetalDrawable> drawable) {
	if (!paceAdapt || paceTarget <= 0) return;
	double target = paceTarget, period = refreshPeriod;
	[drawable addPresentedHandler:^(id<MTLDrawable> d) {
		double shown = d.presentedTime;
		if (shown <= 0 || period <= 0) return;
		double e = paceExtra;
		e = shown - target > period * 0.5 ? e + PACE_UP : e - PACE_DOWN;
		paceExtra = e < 0 ? 0 : e > PACE_EXTRA_MAX ? PACE_EXTRA_MAX : e;
	}];
}

int mc_pace(double margin) {
	static int started;
	if (!started) {
		started = 1;
		startDisplayLink();
	}
	double now = CACurrentMediaTime(), anchor = nextRefresh, period = refreshPeriod, lead = gpuLatency + margin + paceExtra;
	if (lastPace > 0) frameInterval += (now - lastPace - frameInterval) * 0.1;
	lastPace = now;
	if (period <= 0 || now - anchor > 0.25) return 1; // no refreshes lately (starting, display asleep): present everything
	double target = anchor + ceil((now + lead - anchor) / period) * period;
	if (target < pacedFor + period / 2 || now + 2 * frameInterval + lead < target) return 0;
	pacedFor = target;
	paceTarget = target;
	return 1;
}

// ---- frame limiter wait ----
// Blocks the calling thread for ns on a kernel timer that may not be deferred: NOTE_CRITICAL with zero leeway. The frame
// limiter's own wait (parkNanos) is a normal-urgency timer, which macOS coalesces by up to a quarter of the wait for the
// render thread's latency tier, so a 60 fps cap ran at 51-57 fps and the limiter spun away the rest of each frame.
void mc_sleep_precise(int64_t ns) {
	static __thread int kq = -1;
	if (ns <= 0) return;
	if (kq < 0) kq = kqueue();
	struct kevent64_s ev, out;
	EV_SET64(&ev, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_NSECONDS | NOTE_CRITICAL | NOTE_LEEWAY, ns, 0, 0, 0);
	if (kq < 0 || kevent64(kq, &ev, 1, &out, 1, 0, NULL) < 0) {
		struct timespec t = {ns / 1000000000, ns % 1000000000};
		nanosleep(&t, NULL);
	}
}

id<CAMetalDrawable> mc_layer_next(CAMetalLayer *layer) {
	@autoreleasepool {
		id<CAMetalDrawable> d = [[layer nextDrawable] retain];
		if (getenv("MCOPT_METAL4_LOG")) {
			static double last;
			double now = CACurrentMediaTime();
			if (now - last >= 1.0) {
				last = now;
				fprintf(stderr, "mcopt-metal4: layer next %p -> drawable %p %lux%lu\n", (void *) layer, (void *) d,
					(unsigned long) (d ? d.texture.width : 0), (unsigned long) (d ? d.texture.height : 0));
			}
		}
		return d;
	}
}

// Draws src into the drawable (flipped back to top-down) and schedules the present on the current command buffer.
void mc_present(Enc *enc, id<CAMetalDrawable> drawable, id<MTLTexture> src) {
	if (enc->ctx->m4.enabled) {
		endBlit(enc);
		endRender(enc);
		@autoreleasepool {
			MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
			rp.colorAttachments[0].texture = drawable.texture;
			// MCOPT_METAL4_PRESENT_TEST=1: clear the drawable green. Green on screen proves this pass executes; if the screen
			// keeps the old content, the pass never runs (and the red is the stale frame).
			if (getenv("MCOPT_METAL4_PRESENT_TEST")) {
				rp.colorAttachments[0].loadAction = MTLLoadActionClear;
				rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 1, 0, 1);
			} else {
				rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
			}
			rp.colorAttachments[0].storeAction = MTLStoreActionStore;
			rp.renderTargetWidth = drawable.texture.width;
			rp.renderTargetHeight = drawable.texture.height;
			m4resident(enc, src);
			m4resident(enc, drawable.texture);
			if (!enc->vt4) m4tables(enc);
			id<MTL4CommandBuffer> pcb = m4cmd(enc);
			if (m4Log) fprintf(stderr, "mcopt-metal4: present pass into cb %p (drawable %p)\n", (void *) pcb, (void *) drawable);
			id<MTL4RenderCommandEncoder> r = [pcb renderCommandEncoderWithDescriptor:rp];
			if (m4Log) fprintf(stderr, "mcopt-metal4: present encoder %p (drawable fmt %lu) pass fmt %lu\n",
				(void *) r, (unsigned long) drawable.texture.pixelFormat, (unsigned long) rp.colorAttachments[0].texture.pixelFormat);
			[rp release];
			if (!r) { fprintf(stderr, "mcopt-metal4: no encoder for the present pass (drawable %lux%lu)\n", (unsigned long) drawable.texture.width, (unsigned long) drawable.texture.height); return; }
			[r setViewport:(MTLViewport) {0, 0, drawable.texture.width, drawable.texture.height, 0, 1}];
			[r setScissorRect:(MTLScissorRect) {0, 0, drawable.texture.width, drawable.texture.height}];
			[r setRenderPipelineState:enc->ctx->present];
			[enc->ft4 setTexture:src.gpuResourceID atIndex:0];
			[enc->ft4 setSamplerState:enc->ctx->presentSampler.gpuResourceID atIndex:0];
			[r setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
			[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
			// MCOPT_METAL4_TESTDRAW=1: a solid blue full-screen triangle *after* the present draw. Blue on screen proves an
			// MTL4 encoder's draw reaches the drawable; the frame texture (red clear) then proves the game's draws don't.
			const char *tdv = getenv("MCOPT_METAL4_TESTDRAW");
			if (tdv && (!strcmp(tdv, "1") || !strcmp(tdv, "3"))) {
				static id<MTLRenderPipelineState> testPso;
				if (!testPso) testPso = ctxTestPso(enc->ctx, drawable.texture.pixelFormat);
				if (testPso) {
					// mode 3 animates the colour per frame: two captures that differ prove the window is updating.
					float anim = (tdv && !strcmp(tdv, "3")) ? (float) (m4Frames & 0xff) / 255.0f : 0.0f;
					struct { float color[4]; float depth; float pad[3]; } c = {{anim, 0, 1.0f - anim, 1}, 0, {0}};
					void *p = m4bytes(enc, sizeof c);
					if (p) {
						memcpy(p, &c, sizeof c);
						uint64_t addr = enc->ctx->m4.bytes[enc->m4slot].gpuAddress + ((uint8_t *) p - (uint8_t *) enc->ctx->m4.bytes[enc->m4slot].contents);
						[enc->vt4 setAddress:addr atIndex:0];
						[enc->ft4 setAddress:addr atIndex:0];
					}
					[r setRenderPipelineState:testPso];
					[r setArgumentTable:enc->vt4 atStages:MTLRenderStageVertex];
					[r setArgumentTable:enc->ft4 atStages:MTLRenderStageFragment];
					[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
				}
			}
			[r endEncoding];
			if (m4probeWanted() && (m4Presents % 240) == 0 && (src.pixelFormat == MTLPixelFormatRGBA8Unorm || src.pixelFormat == MTLPixelFormatBGRA8Unorm)) {
				int pw = m4probeDump() ? 512 : 32, ph = m4probeDump() ? 288 : 32;
				if ((int) src.width < pw || (int) src.height < ph) { pw = (int) src.width & ~1; ph = (int) src.height & ~1; }
				if (!m4probeBuf) m4probeBuf = [enc->ctx->device newBufferWithLength:512 * 288 * 4 options:MTLResourceStorageModeShared];
				m4resident(enc, m4probeBuf);
				@autoreleasepool {
					id<MTL4ComputeCommandEncoder> c = [m4cmd(enc) computeCommandEncoder];
					[c fillBuffer:m4probeBuf range:NSMakeRange(0, (NSUInteger) pw * 4 * ph) value:0xAB];  // (if the copy fails, the dump is uniformly 0xAB)
					[c copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake((NSUInteger) (src.width / 2) - pw / 2, (NSUInteger) (src.height / 2) - ph / 2, 0)
						sourceSize:MTLSizeMake(pw, ph, 1) toBuffer:m4probeBuf destinationOffset:0 destinationBytesPerRow:pw * 4 destinationBytesPerImage:pw * 4 * ph];
					[c endEncoding];
				}
				m4probePending = 1;
			}
			if (m4probeDump() && m4lastPassTarget && (m4Presents % 240) == 0) {
				int pw = 512, ph = 288;
				if ((int) m4lastPassTarget.width < pw || (int) m4lastPassTarget.height < ph) { pw = (int) m4lastPassTarget.width & ~1; ph = (int) m4lastPassTarget.height & ~1; }
				if (!m4passBuf) m4passBuf = [enc->ctx->device newBufferWithLength:512 * 288 * 4 options:MTLResourceStorageModeShared];
				m4resident(enc, m4passBuf);
				@autoreleasepool {
					id<MTL4ComputeCommandEncoder> c = [m4cmd(enc) computeCommandEncoder];
					[c copyFromTexture:m4lastPassTarget sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake((NSUInteger) (m4lastPassTarget.width / 2) - pw / 2, (NSUInteger) (m4lastPassTarget.height / 2) - ph / 2, 0)
						sourceSize:MTLSizeMake(pw, ph, 1) toBuffer:m4passBuf destinationOffset:0 destinationBytesPerRow:pw * 4 destinationBytesPerImage:pw * 4 * ph];
					[c endEncoding];
				}
				m4passPending = 1;
			}
			if (enc->presentDrawable) [enc->presentDrawable release];
			if (enc->presentSrc) [(id) enc->presentSrc release];
			enc->presentDrawable = [drawable retain];
			enc->presentSrc = [(id) src retain];
			enc->presentEncodedAt = CACurrentMediaTime();
			m4Presents++;
			if (m4Log >= 2 || (m4Log && m4Presents <= 3)) fprintf(stderr, "mcopt-metal4: present #%ld src %p drawable %p %lux%lu\n", m4Presents, (void *) src, (void *) drawable.texture, (unsigned long) drawable.texture.width, (unsigned long) drawable.texture.height);
			if (m4Log && m4Presents <= 3) fprintf(stderr, "mcopt-metal4: present #%ld drawable %lux%lu fmt %lu src %lux%lu fmt %lu\n", m4Presents,
				(unsigned long) drawable.texture.width, (unsigned long) drawable.texture.height, (unsigned long) drawable.texture.pixelFormat,
				(unsigned long) src.width, (unsigned long) src.height, (unsigned long) src.pixelFormat);
			m4stats();
		}
		paceWatch(drawable);
		return;
	}
	Present4 *p4 = &enc->ctx->present4;
	if (p4->enabled) {  // Metal 4: stash the drawable; mc_enc_commit encodes and submits the copy pass right after the frame
		endBlit(enc);
		endRender(enc);
		if (enc->presentDrawable) [enc->presentDrawable release];  // (a present that was never committed)
		if (enc->presentSrc) [(id) enc->presentSrc release];
		enc->presentDrawable = [drawable retain];
		enc->presentSrc = [(id) src retain];  // used at commit time, after this call returns: hold it until the copy is submitted
		enc->presentEncodedAt = CACurrentMediaTime();
		enc->presentPending = 1;
		paceWatch(drawable);
		return;
	}
	endBlit(enc);
	endRender(enc);
	@autoreleasepool {
		MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
		rp.colorAttachments[0].texture = drawable.texture;
		rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
		rp.colorAttachments[0].storeAction = MTLStoreActionStore;
		id<MTLRenderCommandEncoder> r = [cmd(enc) renderCommandEncoderWithDescriptor:rp];
		[r setRenderPipelineState:enc->ctx->present];
		[r setFragmentTexture:src atIndex:0];
		[r setFragmentSamplerState:enc->ctx->presentSampler atIndex:0];
		[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
		// Control for the Metal 4 animated-present test: the same animated solid draw through the classic encoder.
		const char *tdc = getenv("MCOPT_METAL4_TESTDRAW");
		if (tdc && !strcmp(tdc, "3")) {
			static id<MTLRenderPipelineState> ctrlPso;
			static MTLPixelFormat ctrlFmt;
			static unsigned long ctrlFrames;
			if (!ctrlPso || ctrlFmt != drawable.texture.pixelFormat) {
				ctrlFmt = drawable.texture.pixelFormat;
				MTLRenderPipelineDescriptor *cpd = [[MTLRenderPipelineDescriptor new] autorelease];
				cpd.vertexFunction = [[enc->ctx->builtins newFunctionWithName:@"clear_vs"] autorelease];
				cpd.fragmentFunction = [[enc->ctx->builtins newFunctionWithName:@"clear_fs"] autorelease];
				cpd.colorAttachments[0].pixelFormat = ctrlFmt;
				ctrlPso = [enc->ctx->device newRenderPipelineStateWithDescriptor:cpd error:nil];
			}
			float anim = (float) (ctrlFrames++ & 0xff) / 255.0f;
			struct { float color[4]; float depth; float pad[3]; } c = {{anim, 0, 1.0f - anim, 1}, 0, {0}};
			[r setRenderPipelineState:ctrlPso];
			[r setVertexBytes:&c length:sizeof c atIndex:0];
			[r setFragmentBytes:&c length:sizeof c atIndex:0];
			[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
		}
		[r endEncoding];
		double encodedAt = CACurrentMediaTime();
		[cmd(enc) addCompletedHandler:^(id<MTLCommandBuffer> b) { gpuLatency += (CACurrentMediaTime() - encodedAt - gpuLatency) * 0.1; }];
		paceWatch(drawable);
		[cmd(enc) presentDrawable:drawable];
	}
}

// ---- present off the frame's command buffer (opt-in: -Dmcopt.metal.presentQueue) ----
// Idea: ByteV0rtex, noahdunnagan/mcopt#2. mc_present encodes the drawable's draw and presentDrawable into the frame's own
// command buffer, so the frame's completion, which the render thread waits on (MAX_IN_FLIGHT retire, the uniform ring's
// fences), is tied to the drawable. Here the frame's command buffer only copies the finished image into a staging slot and
// signals pqEvent; once the frame is committed, a command buffer on a second queue waits for that signal, draws the slot into
// the drawable and presents it. Staging slots are fenced: a slot is busy from the frame that fills it until the present
// command buffer that reads it completes (its completed handler clears the flag). If the next slot is still busy, the frame
// skips its present (returns 0) instead of waiting, so the render thread never blocks here and no slot is overwritten while
// it is read. Single caller (the render thread); the handlers only touch atomics.
#define PQ_SLOTS 3
static id<MTLCommandQueue> pqQueue;
static id<MTLEvent> pqEvent;
static uint64_t pqValue;
static id<MTLTexture> pqStaging[PQ_SLOTS];
static _Atomic int pqBusy[PQ_SLOTS];
static int pqNext;
static id<CAMetalDrawable> pqDrawable;  // retained: encoded by mc_present_queued, presented by pqSubmit after the commit
static int pqSlot;
static uint64_t pqWait;
static _Atomic long pqSkipped;
static Ctx *pqCtx;

// Fills the next staging slot with src in the frame's command buffer and signals pqEvent; the slot index, or -1 if that slot
// is still being read by an earlier present (the caller skips this frame's present).
static int pqFill(Enc *enc, id<MTLTexture> src) {
	endBlit(enc);
	endRender(enc);
	Ctx *ctx = pqCtx = enc->ctx;
	int k = pqNext;
	if (atomic_load(&pqBusy[k])) {
		atomic_fetch_add(&pqSkipped, 1);
		return -1;
	}
	@autoreleasepool {
		if (!pqQueue) {
			pqQueue = [ctx->device newCommandQueue];
			pqEvent = [ctx->device newEvent];
		}
		id<MTLTexture> st = pqStaging[k];
		if (!st || st.width != src.width || st.height != src.height || st.pixelFormat != src.pixelFormat) {
			[st release];  // not busy: the present that read it has completed
			MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat width:src.width height:src.height mipmapped:NO];
			d.usage = MTLTextureUsageShaderRead;
			d.storageMode = MTLStorageModePrivate;
			st = pqStaging[k] = [ctx->device newTextureWithDescriptor:d];
		}
		atomic_store(&pqBusy[k], 1);
		pqNext = (k + 1) % PQ_SLOTS;
		id<MTLBlitCommandEncoder> b = [cmd(enc) blitCommandEncoder];
		[b copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(src.width, src.height, 1)
			toTexture:st destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
		[b endEncoding];
		[cmd(enc) encodeSignalEvent:pqEvent value:++pqValue];
	}
	return k;
}

// Draws staging slot `slot` into `drawable` on a pqQueue command buffer that first waits for the slot's fill, presents it,
// and frees the slot when the GPU is done with it.
static void pqEncodePresent(id<CAMetalDrawable> drawable, int slot, uint64_t wait, double queuedAt) {
	Ctx *ctx = pqCtx;
	id<MTLCommandBuffer> p = [pqQueue commandBuffer];
	[p encodeWaitForEvent:pqEvent value:wait];
	MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
	rp.colorAttachments[0].texture = drawable.texture;
	rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
	rp.colorAttachments[0].storeAction = MTLStoreActionStore;
	id<MTLRenderCommandEncoder> r = [p renderCommandEncoderWithDescriptor:rp];
	[r setRenderPipelineState:ctx->present];
	[r setFragmentTexture:pqStaging[slot] atIndex:0];
	[r setFragmentSamplerState:ctx->presentSampler atIndex:0];
	[r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
	[r endEncoding];
	[p addCompletedHandler:^(id<MTLCommandBuffer> cb) {
		gpuLatency += (CACurrentMediaTime() - queuedAt - gpuLatency) * 0.1;
		atomic_store(&pqBusy[slot], 0);
	}];
	paceWatch(drawable);
	[p presentDrawable:drawable];
	[p commit];
}

int mc_present_queued(Enc *enc, id<CAMetalDrawable> drawable, id<MTLTexture> src) {
	int k = pqFill(enc, src);
	if (k < 0) return 0;
	if (pqDrawable) {  // a present encoded but not yet submitted (two in one frame): the newer one wins, free the older slot
		[pqDrawable release];
		atomic_store(&pqBusy[pqSlot], 0);
	}
	pqDrawable = [drawable retain];
	pqSlot = k;
	pqWait = pqValue;
	return 1;
}

// -Dmcopt.metal.presentQueue=acquire: the drawable is acquired on the present side too, so the render thread never waits in
// nextDrawable. The frame hands its filled slot to pqWorker (a serial queue at user-interactive QoS) after its commit; the
// worker acquires the drawable, registers the scanout probe and encodes the present. One hand-off is held at a time: a
// newer frame's replaces one the worker hasn't taken yet (the older slot is freed, counted in pqDropped).
static dispatch_queue_t pqWorker;
static _Atomic uint64_t pqHandoff;  // fill value << 2 | slot; 0 = none
static _Atomic int pqScheduled;
static _Atomic long pqDropped;
static CAMetalLayer *pqLayer;
static long pqCadence[PQ_SLOTS];
static double pqQueuedAt[PQ_SLOTS];
static uint64_t pqAcq;  // this frame's hand-off, published by pqSubmit after the commit
void mc_cadence_present(id<CAMetalDrawable> drawable, int slot);

int mc_present_queued_acquire(Enc *enc, CAMetalLayer *layer, id<MTLTexture> src, long cadence) {
	int k = pqFill(enc, src);
	if (k < 0) return 0;
	if (pqAcq) atomic_store(&pqBusy[pqAcq & 3], 0);  // two presents in one frame: the newer one wins
	pqLayer = layer;
	pqCadence[k] = cadence;
	pqQueuedAt[k] = CACurrentMediaTime();
	pqAcq = pqValue << 2 | (uint64_t) k;
	return 1;
}

static void pqWork(void) {
	for (;;) {
		atomic_store(&pqScheduled, 0);
		uint64_t h = atomic_exchange(&pqHandoff, 0);
		if (!h) return;
		int slot = (int) (h & 3);
		@autoreleasepool {
			id<CAMetalDrawable> drawable = [pqLayer nextDrawable];
			if (!drawable) {  // window hidden: drop this present
				atomic_store(&pqBusy[slot], 0);
				continue;
			}
			if (pqCadence[slot] >= 0) mc_cadence_present(drawable, (int) pqCadence[slot]);
			pqEncodePresent(drawable, slot, h >> 2, pqQueuedAt[slot]);
		}
	}
}

static void pqPublish(void) {
	uint64_t old = atomic_exchange(&pqHandoff, pqAcq);
	pqAcq = 0;
	if (old) {
		atomic_store(&pqBusy[old & 3], 0);
		atomic_fetch_add(&pqDropped, 1);
	}
	if (!atomic_exchange(&pqScheduled, 1)) {
		if (!pqWorker) pqWorker = dispatch_queue_create("mcopt.present", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
		dispatch_async(pqWorker, ^{ pqWork(); });
	}
}

long mc_present_dropped(void) { return atomic_load(&pqDropped); }

// After the frame's command buffer is committed: the present command buffer on pqQueue (or the hand-off to pqWorker).
static void pqSubmit(void) {
	if (pqAcq) pqPublish();
	if (!pqDrawable) return;
	@autoreleasepool {
		pqEncodePresent(pqDrawable, pqSlot, pqWait, CACurrentMediaTime());
	}
	[pqDrawable release];
	pqDrawable = nil;
}

long mc_present_skipped(void) { return atomic_load(&pqSkipped); }
