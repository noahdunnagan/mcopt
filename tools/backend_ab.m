// tools/backend_ab.m — pixel-parity test of the backend's own API (no Minecraft): render one full-screen triangle
// with a uniform colour into a 64x64 RGBA8 target, read it back and print the centre pixel + a checksum.
//
//   backend_ab classic   -> classic in-frame path
//   backend_ab m4        -> Metal 4 frame path (-Dmcopt.metal4.frame)
//
// The driver (tools/backend_ab.sh) runs both and compares the output: identical pixels mean the Metal 4 encoders/
// argument tables/bindings produce the same result as the classic path for this primitive set.
#import "mcmetal.h"
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <string.h>

extern void mc_metal4_frame_on(void);
extern Ctx *mc_create(char *name, int nameCap, char *err, int errCap);
extern Enc *mc_enc_new(Ctx *ctx);
extern id<MTLTexture> mc_texture_new(Ctx *ctx, int format, int width, int height, int layers, int mips, int usage, int cube);
extern id<MTLLibrary> mc_library_new(Ctx *ctx, const char *source, char *err, int errCap);
extern id<MTLRenderPipelineState> mc_pipeline_new(Ctx *ctx, id<MTLLibrary> vlib, const char *vname, id<MTLLibrary> flib,
	const char *fname, const int *desc, char *err, int errCap);
extern id<MTLBuffer> mc_buffer_new(Ctx *ctx, uint64_t size);
extern void *mc_buffer_contents(id<MTLBuffer> buffer);
extern int mc_render_begin(Enc *enc, int count, id<MTLTexture> const *colors, const float *clears, id<MTLTexture> depth,
	int clearDepth, float depthValue, int width, int height);
extern void mc_r_pipeline(Enc *enc, id<MTLRenderPipelineState> pso, id<MTLDepthStencilState> depth, int cull, int wireframe,
	float biasConstant, float biasSlope, int primitive);
extern void mc_r_buffer(Enc *enc, int index, id<MTLBuffer> buffer, uint64_t offset);
extern void mc_r_draw(Enc *enc, int vertexCount, int instances, int firstVertex, int firstInstance);
extern void *mc_enc_commit(Enc *enc);
extern void mc_cmd_wait(void *h);
extern void mc_release(id obj);
extern void mc_blit_texture_to_buffer(Enc *enc, id<MTLTexture> src, int mip, int x, int y, int w, int h,
	id<MTLBuffer> dst, uint64_t offset, int bytesPerRow);

static const char *kMSL =
	"#include <metal_stdlib>\n"
	"using namespace metal;\n"
	"struct VOut { float4 pos [[position]]; };\n"
	"vertex VOut vs_main(uint vid [[vertex_id]]) {\n"
	"    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);\n"
	"    VOut o; o.pos = float4(p, 0.0, 1.0); return o;\n"
	"}\n"
	"struct Col { float4 c; };\n"
	"fragment float4 fs_main(constant Col &col [[buffer(0)]]) { return col.c; }\n";

int main(int argc, char **argv) {
	const char *mode = argc > 1 ? argv[1] : "classic";
	@autoreleasepool {
		if (!strcmp(mode, "m4")) mc_metal4_frame_on();
		char err[4096] = {0};
		Ctx *ctx = mc_create(NULL, 0, err, sizeof err);
		if (!ctx) { fprintf(stderr, "backend_ab: mc_create failed: %s\n", err); return 2; }
		Enc *enc = mc_enc_new(ctx);
		id<MTLTexture> tex = mc_texture_new(ctx, 70 /*RGBA8Unorm*/, 64, 64, 1, 1, 5 /*ShaderRead|RenderTarget*/, 0);
		id<MTLLibrary> lib = mc_library_new(ctx, kMSL, err, sizeof err);
		if (!lib) { fprintf(stderr, "backend_ab: shader: %s\n", err); return 2; }
		int desc[] = {
			0,            // vertex buffer layouts
			0,            // vertex attributes
			1,            // colour attachments
			70, 15,       // pixel format, write mask (all)
			0, 0, 0, 0, 0, 0, 0,  // no blending
			0,            // depth format
			2,            // input topology: triangle
		};
		id<MTLRenderPipelineState> pso = mc_pipeline_new(ctx, lib, "vs_main", lib, "fs_main", desc, err, sizeof err);
		if (!pso) { fprintf(stderr, "backend_ab: pipeline: %s\n", err); return 2; }
		id<MTLBuffer> col = mc_buffer_new(ctx, 16);
		float *c = (float *) mc_buffer_contents(col);
		c[0] = 0.25f; c[1] = 0.5f; c[2] = 0.75f; c[3] = 1;
		id<MTLBuffer> read = mc_buffer_new(ctx, 64 * 64 * 4);
		float clears[] = {1, 0.05f, 0.1f, 0.2f, 1};  // mode 1 = clear
		int r = mc_render_begin(enc, 1, &tex, clears, nil, 0, 1, 64, 64);
		mc_r_pipeline(enc, pso, nil, 0, 0, 0, 0, 3 /*MTLPrimitiveTypeTriangle*/);
		mc_r_buffer(enc, 0, col, 0);
		mc_r_draw(enc, 3, 1, 0, 0);
		id<MTLTexture> dst = tex;
		(void) r;
		void *done = mc_enc_commit(enc);
		mc_cmd_wait(done);
		mc_release(done);
		// readback on a fresh encoder
		Enc *enc2 = mc_enc_new(ctx);
		mc_blit_texture_to_buffer(enc2, dst, 0, 0, 0, 64, 64, read, 0, 64 * 4);
		void *done2 = mc_enc_commit(enc2);
		mc_cmd_wait(done2);
		mc_release(done2);
		const unsigned char *p = (const unsigned char *) mc_buffer_contents(read);
		unsigned long sum = 0;
		for (int i = 0; i < 64 * 64 * 4; i++) sum = sum * 131 + p[i];
		int cx = (32 * 64 + 32) * 4;
		printf("%s: centre %d %d %d  corner %d %d %d  sum %lu\n", mode, p[cx], p[cx + 1], p[cx + 2], p[0], p[1], p[2], sum);
	}
	return 0;
}
