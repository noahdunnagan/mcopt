// tools/backend_ab.m — pixel-parity test of the backend's own API (no Minecraft). Each case renders into a 64x64 RGBA8
// target, reads it back and prints the centre pixel + checksum. tools/backend_ab.sh runs both paths and compares.
//
//   A  uniform buffer + draw
//   B  vertex buffer with a vertex descriptor (layout 27, stride 12, float3 — what the world meshes use)
//   C  texture binding + texture.read() (mc_r_texture through the argument table)
//   D  indexed draw (mc_r_index + mc_r_draw_indexed)
//   E  indirect indexed draw (the terrain path: mc_r_draw_indexed_indirect)
#import "mcmetal.h"
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <string.h>

extern void mc_metal4_frame_on(void);
extern Ctx *mc_create(char *name, int nameCap, char *err, int errCap);
extern Enc *mc_enc_new(Ctx *ctx);
extern id<MTLTexture> mc_texture_new(Ctx *ctx, int format, int width, int height, int layers, int mips, int usage, int cube);
extern id<MTLTexture> mc_texture_view(id<MTLTexture> texture, int baseMip, int mips);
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
extern void mc_r_vertex_buffer(Enc *enc, int index, id<MTLBuffer> buffer, uint64_t offset);
extern void mc_r_texture(Enc *enc, int index, id<MTLTexture> texture, id<MTLSamplerState> sampler);
extern void mc_r_index(Enc *enc, id<MTLBuffer> buffer, int intIndices);
extern void mc_r_draw(Enc *enc, int vertexCount, int instances, int firstVertex, int firstInstance);
extern void mc_r_draw_indexed(Enc *enc, int indexCount, int instances, int firstIndex, int baseVertex, int firstInstance);
extern void mc_r_draw_indexed_indirect(Enc *enc, id<MTLBuffer> buffer, uint64_t offset, int drawCount);
extern void *mc_enc_commit(Enc *enc);
extern void mc_cmd_wait(void *h);
extern void mc_release(id obj);
extern void mc_blit_texture_to_buffer(Enc *enc, id<MTLTexture> src, int mip, int x, int y, int w, int h,
	id<MTLBuffer> dst, uint64_t offset, int bytesPerRow);
extern void mc_blit_buffer_to_texture(Enc *enc, id<MTLBuffer> src, uint64_t offset, int bytesPerRow, int bytesPerImage,
	id<MTLTexture> dst, int slice, int mip, int x, int y, int w, int h);
extern id<MTLDepthStencilState> mc_depth_state_new(Ctx *ctx, int compare, int write);

static const char *kMSL =
	"#include <metal_stdlib>\n"
	"using namespace metal;\n"
	"struct VOut { float4 pos [[position]]; float2 uv; };\n"
	"vertex VOut vs_screen(uint vid [[vertex_id]]) {\n"
	"    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);\n"
	"    VOut o; o.pos = float4(p, 0.0, 1.0); o.uv = (p + 1.0) * 0.5; return o;\n"
	"}\n"
	"vertex VOut vs_vbuf(const device float3 *pos [[buffer(27)]], uint vid [[vertex_id]]) {\n"
	"    VOut o; o.pos = float4(pos[vid], 1.0); o.uv = pos[vid].xy * 0.5 + 0.5; return o;\n"
	"}\n"
	"struct Col { float4 c; };\n"
	"fragment float4 fs_uniform(constant Col &col [[buffer(0)]]) { return col.c; }\n"
	"fragment float4 fs_const() { return float4(0.2, 0.4, 0.6, 1.0); }\n"
	"fragment float4 fs_tex(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) { return tex.read(uint2(0, 0)); }\n"
	"fragment float4 fs_tex_uv(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) { return tex.read(uint2(in.uv * 64.0)); }\n"
	"fragment float4 fs_tex_2820(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) { return tex.read(uint2(28, 20)); }\n"
	"fragment float4 fs_tex_88(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) { return tex.read(uint2(8, 8)); }\n"
	"struct VIn { float3 pos [[attribute(0)]]; uchar4 col [[attribute(1)]]; float2 uv [[attribute(2)]]; };\n"
	"vertex VOut vs_multi(VIn in [[stage_in]]) { VOut o; o.pos = float4(in.pos, 1.0); o.uv = in.uv; return o; }\n"
	"fragment float4 fs_multi(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {\n"
	"    float4 t = tex.read(uint2(min(in.uv * 64.0, 63.0)));\n"
	"    return float4(t.rgb, 1.0);\n"
	"}\n";

static Ctx *ctx;
static id<MTLTexture> tex;
static id<MTLLibrary> lib;

static Enc *frame(float r, float g, float b) {
	Enc *enc = mc_enc_new(ctx);
	float clears[] = {1, r, g, b, 1};
	mc_render_begin(enc, 1, &tex, clears, nil, 0, 1, 64, 64);
	return enc;
}

static void finish(Enc *enc, const char *name) {
	void *d = mc_enc_commit(enc);
	mc_cmd_wait(d);
	mc_release(d);
	id<MTLBuffer> rb = mc_buffer_new(ctx, 64 * 64 * 4);
	Enc *e2 = mc_enc_new(ctx);
	mc_blit_texture_to_buffer(e2, tex, 0, 0, 0, 64, 64, rb, 0, 64 * 4);
	void *d2 = mc_enc_commit(e2);
	mc_cmd_wait(d2);
	mc_release(d2);
	const unsigned char *p = (const unsigned char *) mc_buffer_contents(rb);
	unsigned long sum = 0;
	for (int i = 0; i < 64 * 64 * 4; i++) sum = sum * 131 + p[i];
	int cx = (32 * 64 + 32) * 4;
	printf("%s: centre %d %d %d corner %d %d %d sum %lu\n", name, p[cx], p[cx + 1], p[cx + 2], p[0], p[1], p[2], sum);
}

static int colorDesc[] = {
	0, 0,
	1, 70, 15,
	0, 0, 0, 0, 0, 0, 0,
	0, 2,
};
static int vbufDesc[] = {
	1, 27, 12, 0,
	1, 0, 27, 0, 30,
	1, 70, 15,
	0, 0, 0, 0, 0, 0, 0,
	0, 2,
};

int main(int argc, char **argv) {
	const char *mode = argc > 1 ? argv[1] : "classic";
	@autoreleasepool {
		if (!strcmp(mode, "m4")) mc_metal4_frame_on();
		char err[4096] = {0};
		ctx = mc_create(NULL, 0, err, sizeof err);
		if (!ctx) { fprintf(stderr, "backend_ab: mc_create: %s\n", err); return 2; }
		tex = mc_texture_new(ctx, 70, 64, 64, 1, 1, 5, 0);
		lib = mc_library_new(ctx, kMSL, err, sizeof err);
		if (!lib) { fprintf(stderr, "backend_ab: shader: %s\n", err); return 2; }
		id<MTLRenderPipelineState> pUniform = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_uniform", colorDesc, err, sizeof err);
		id<MTLRenderPipelineState> pConst = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_const", colorDesc, err, sizeof err);
		id<MTLRenderPipelineState> pVbuf = mc_pipeline_new(ctx, lib, "vs_vbuf", lib, "fs_const", vbufDesc, err, sizeof err);
		id<MTLRenderPipelineState> pTex = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_tex", colorDesc, err, sizeof err);
		id<MTLRenderPipelineState> pTexUv = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_tex_uv", colorDesc, err, sizeof err);
		int multiDesc[] = {
			1, 27, 24, 0,        // interleaved: one layout, stride 24
			3, 0, 27, 0, 30,     // attribute 0: float3 position at offset 0
			1, 27, 12, 3,        // attribute 1: uchar4 colour at offset 12
			2, 27, 16, 29,       // attribute 2: float2 uv at offset 16
			1, 70, 15,
			0, 0, 0, 0, 0, 0, 0,
			0, 2,
		};
		id<MTLRenderPipelineState> pMulti = mc_pipeline_new(ctx, lib, "vs_multi", lib, "fs_multi", multiDesc, err, sizeof err);
		id<MTLRenderPipelineState> pFixed0 = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_tex_2820", colorDesc, err, sizeof err);
		id<MTLRenderPipelineState> pFixed1 = mc_pipeline_new(ctx, lib, "vs_screen", lib, "fs_tex_88", colorDesc, err, sizeof err);
		if (!pUniform || !pConst || !pVbuf || !pTex) { fprintf(stderr, "backend_ab: pipeline: %s\n", err); return 2; }
		(void) pConst;

		{
			Enc *enc = frame(0.05f, 0.1f, 0.2f);
			id<MTLBuffer> col = mc_buffer_new(ctx, 16);
			float *c = (float *) mc_buffer_contents(col);
			c[0] = 0.25f; c[1] = 0.5f; c[2] = 0.75f; c[3] = 1;
			mc_r_pipeline(enc, pUniform, nil, 0, 0, 0, 0, 3);
			mc_r_buffer(enc, 0, col, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "A-uniform");
		}
		{
			Enc *enc = frame(0.9f, 0.1f, 0.1f);
			id<MTLBuffer> vb = mc_buffer_new(ctx, 3 * 12);
			float *v = (float *) mc_buffer_contents(vb);
			float pos[9] = {-1, -1, 0, 3, -1, 0, -1, 3, 0};
			memcpy(v, pos, sizeof pos);
			mc_r_pipeline(enc, pVbuf, nil, 0, 0, 0, 0, 3);
			mc_r_vertex_buffer(enc, 27, vb, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "B-vbuf");
		}
		{
			id<MTLTexture> src = mc_texture_new(ctx, 70, 1, 1, 1, 1, 1, 0);
			id<MTLBuffer> px = mc_buffer_new(ctx, 4);
			unsigned char *q = (unsigned char *) mc_buffer_contents(px);
			q[0] = 20; q[1] = 200; q[2] = 90; q[3] = 255;
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, px, 0, 4, 4, src, 0, 0, 0, 0, 1, 1);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			Enc *enc = frame(0.1f, 0.9f, 0.1f);
			mc_r_pipeline(enc, pTex, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, src, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "C-texture");
		}
		{
			Enc *enc = frame(0.1f, 0.1f, 0.9f);
			id<MTLBuffer> vb = mc_buffer_new(ctx, 3 * 12);
			float *v = (float *) mc_buffer_contents(vb);
			float pos[9] = {-1, -1, 0, 3, -1, 0, -1, 3, 0};
			memcpy(v, pos, sizeof pos);
			id<MTLBuffer> ib = mc_buffer_new(ctx, 3 * 2);
			unsigned short *idx = (unsigned short *) mc_buffer_contents(ib);
			idx[0] = 0; idx[1] = 1; idx[2] = 2;
			mc_r_pipeline(enc, pVbuf, nil, 0, 0, 0, 0, 3);
			mc_r_vertex_buffer(enc, 27, vb, 0);
			mc_r_index(enc, ib, 0);
			mc_r_draw_indexed(enc, 3, 1, 0, 0, 0);
			finish(enc, "D-indexed");
		}
		// J: a 64x64 texture uploaded from a buffer with bytesPerRow 256, sampled by UV (the block-atlas path: sprite
		// uploads then mip/sampling).
		{
			id<MTLTexture> atlas = mc_texture_new(ctx, 70, 64, 64, 1, 1, 1, 0);
			id<MTLBuffer> src = mc_buffer_new(ctx, 64 * 64 * 4);
			unsigned char *p = (unsigned char *) mc_buffer_contents(src);
			for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
				unsigned char *q = p + (y * 64 + x) * 4;
				q[0] = (unsigned char) (x * 4); q[1] = (unsigned char) (y * 4); q[2] = 128; q[3] = 255;
			}
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, src, 0, 256, 64 * 256, atlas, 0, 0, 0, 0, 64, 64);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			Enc *enc = frame(0.5f, 0.5f, 0.5f);
			mc_r_pipeline(enc, pTexUv, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, atlas, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "J-upload-64x64");
		}
		// K: interleaved vertices (float3 position + uchar4 colour + float2 uv, stride 24) sampling a texture by UV —
		// the block-atlas vertex layout.
		{
			id<MTLTexture> atlas = mc_texture_new(ctx, 70, 64, 64, 1, 1, 1, 0);
			id<MTLBuffer> px = mc_buffer_new(ctx, 64 * 64 * 4);
			unsigned char *q = (unsigned char *) mc_buffer_contents(px);
			for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
				unsigned char *c = q + (y * 64 + x) * 4;
				c[0] = (unsigned char) (x * 4); c[1] = (unsigned char) (y * 4); c[2] = 200; c[3] = 255;
			}
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, px, 0, 256, 64 * 256, atlas, 0, 0, 0, 0, 64, 64);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			Enc *enc = frame(0.3f, 0.6f, 0.9f);
			id<MTLBuffer> vb = mc_buffer_new(ctx, 3 * 24);
			unsigned char *v = (unsigned char *) mc_buffer_contents(vb);
			float corners[3][2] = {{-1, -1}, {3, -1}, {-1, 3}};
			float uvs[3][2] = {{0, 0}, {1, 0}, {0, 1}};
			for (int i = 0; i < 3; i++) {
				unsigned char *s = v + i * 24;
				float pos[3] = {corners[i][0], corners[i][1], 0};
				memcpy(s, pos, 12);
				s[12] = (unsigned char) (i * 80 + 10); s[13] = 128; s[14] = 60; s[15] = 255;
				float uv[2] = {uvs[i][0], uvs[i][1]};
				memcpy(s + 16, uv, 8);
			}
			mc_r_pipeline(enc, pMulti, nil, 0, 0, 0, 0, 3);
			mc_r_vertex_buffer(enc, 27, vb, 0);
			mc_r_texture(enc, 0, atlas, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "K-interleaved");
		}
		// L: a mip view of the atlas bound through mc_r_texture (the game samples the block atlas through views).
		{
			id<MTLTexture> atlas = mc_texture_new(ctx, 70, 64, 64, 1, 1, 1, 0);
			id<MTLBuffer> px = mc_buffer_new(ctx, 64 * 64 * 4);
			unsigned char *q = (unsigned char *) mc_buffer_contents(px);
			for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
				unsigned char *c = q + (y * 64 + x) * 4;
				c[0] = (unsigned char) (x * 4); c[1] = (unsigned char) (y * 4); c[2] = 100; c[3] = 255;
			}
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, px, 0, 256, 64 * 256, atlas, 0, 0, 0, 0, 64, 64);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			id<MTLTexture> view = mc_texture_view(atlas, 0, 1);
			Enc *enc = frame(0.2f, 0.2f, 0.2f);
			mc_r_pipeline(enc, pTexUv, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, view ? view : atlas, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "L-view");
		}
		// M: a mipmapped texture, uploads to mip 0 and mip 1, then a view of mip 1 sampled directly (the block atlas
		// path: mips are uploaded separately and the atlas is read through views).
		{
			id<MTLTexture> mipTex = mc_texture_new(ctx, 70, 64, 64, 1, 4, 5, 0);
			id<MTLBuffer> p0 = mc_buffer_new(ctx, 64 * 64 * 4);
			unsigned char *a = (unsigned char *) mc_buffer_contents(p0);
			for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
				unsigned char *c = a + (y * 64 + x) * 4;
				c[0] = (unsigned char) (x * 4); c[1] = 0; c[2] = 0; c[3] = 255;
			}
			id<MTLBuffer> p1 = mc_buffer_new(ctx, 32 * 32 * 4);
			unsigned char *b = (unsigned char *) mc_buffer_contents(p1);
			for (int i = 0; i < 32 * 32; i++) { b[i * 4] = 7; b[i * 4 + 1] = 240; b[i * 4 + 2] = 33; b[i * 4 + 3] = 255; }
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, p0, 0, 256, 64 * 256, mipTex, 0, 0, 0, 0, 64, 64);
			mc_blit_buffer_to_texture(e0, p1, 0, 128, 32 * 128, mipTex, 0, 1, 0, 0, 32, 32);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			id<MTLTexture> mip1 = mc_texture_view(mipTex, 1, 1);
			Enc *enc = frame(0, 0, 0);
			mc_r_pipeline(enc, pTex, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, mip1 ? mip1 : mipTex, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "M-mip1-view");
		}
		// O: a small sprite upload (16x16, bytesPerRow 64) from an offset inside a staging arena, then sample it —
		// exactly how MetalEncoder.writeToTexture uploads block sprites.
		{
			id<MTLTexture> sprite = mc_texture_new(ctx, 70, 16, 16, 1, 1, 1, 0);
			id<MTLBuffer> arena = mc_buffer_new(ctx, 4096);
			unsigned char *a = (unsigned char *) mc_buffer_contents(arena);
			for (int y = 0; y < 16; y++) for (int x = 0; x < 16; x++) {
				unsigned char *c = a + 128 + (y * 64 + x) * 4;
				c[0] = 11; c[1] = 222; c[2] = 77; c[3] = 255;
			}
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, arena, 128, 64, 64 * 16, sprite, 0, 0, 0, 0, 16, 16);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			Enc *enc = frame(0, 0, 0);
			mc_r_pipeline(enc, pTex, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, sprite, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "O-sprite16");
		}
		// P: two draws in ONE pass with DIFFERENT textures bound to the same slot (the 26.3 terrain binds one sprite
		// texture per draw). The second draw must sample the second texture.
		{
			id<MTLTexture> tA = mc_texture_new(ctx, 70, 1, 1, 1, 1, 1, 0);
			id<MTLTexture> tB = mc_texture_new(ctx, 70, 1, 1, 1, 1, 1, 0);
			id<MTLBuffer> pA = mc_buffer_new(ctx, 4);
			unsigned char *a = (unsigned char *) mc_buffer_contents(pA);
			a[0] = 250; a[1] = 10; a[2] = 10; a[3] = 255;
			id<MTLBuffer> pB = mc_buffer_new(ctx, 4);
			unsigned char *b = (unsigned char *) mc_buffer_contents(pB);
			b[0] = 10; b[1] = 10; b[2] = 250; b[3] = 255;
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, pA, 0, 4, 4, tA, 0, 0, 0, 0, 1, 1);
			mc_blit_buffer_to_texture(e0, pB, 0, 4, 4, tB, 0, 0, 0, 0, 1, 1);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			Enc *enc = frame(0, 0, 0);
			mc_r_pipeline(enc, pTex, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, tA, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			mc_r_texture(enc, 0, tB, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "P-two-textures");
		}
		// Q: a sprite written into a REGION of a mipmapped private texture (destX/destY), then sampled through mip
		// views — exactly how the block atlas is built (sprites at arbitrary positions, mips 0..3).
		{
			id<MTLTexture> big = mc_texture_new(ctx, 70, 64, 64, 1, 3, 5, 0);
			id<MTLBuffer> spr = mc_buffer_new(ctx, 16 * 16 * 4);
			unsigned char *s = (unsigned char *) mc_buffer_contents(spr);
			for (int i = 0; i < 16 * 16; i++) { s[i * 4] = 240; s[i * 4 + 1] = 20; s[i * 4 + 2] = 90; s[i * 4 + 3] = 255; }
			id<MTLBuffer> spr1 = mc_buffer_new(ctx, 8 * 8 * 4);
			unsigned char *s1 = (unsigned char *) mc_buffer_contents(spr1);
			for (int i = 0; i < 8 * 8; i++) { s1[i * 4] = 15; s1[i * 4 + 1] = 60; s1[i * 4 + 2] = 250; s1[i * 4 + 3] = 255; }
			Enc *e0 = mc_enc_new(ctx);
			mc_blit_buffer_to_texture(e0, spr, 0, 64, 64 * 16, big, 0, 0, 20, 12, 16, 16);
			mc_blit_buffer_to_texture(e0, spr1, 0, 32, 32 * 8, big, 0, 1, 4, 4, 8, 8);
			void *d0 = mc_enc_commit(e0); mc_cmd_wait(d0); mc_release(d0);
			// mip 0: sample inside the sprite (28,20); mip 1: view and sample (8,8)
			Enc *enc = frame(0, 0, 0);
			mc_r_pipeline(enc, pFixed0, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc, 0, big, nil);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "Q-region-mip0");  // expect 240,20,90 (the sprite at 20,12..36,28)
			id<MTLTexture> v1 = mc_texture_view(big, 1, 1);
			Enc *enc1 = frame(0, 0, 0);
			mc_r_pipeline(enc1, pFixed1, nil, 0, 0, 0, 0, 3);
			mc_r_texture(enc1, 0, v1 ? v1 : big, nil);
			mc_r_draw(enc1, 3, 1, 0, 0);
			finish(enc1, "Q-region-mip1");  // expect 15,60,250 (the sprite at mip 1, 4,4..12,12)
		}
		// F: two draws in ONE pass with different uniforms: the second must win (argument-table snapshot per draw)
		{
			Enc *enc = frame(0.0f, 0.0f, 0.0f);
			id<MTLBuffer> colA = mc_buffer_new(ctx, 16);
			float *a = (float *) mc_buffer_contents(colA);
			a[0] = 1; a[1] = 0; a[2] = 0; a[3] = 1;
			id<MTLBuffer> colB = mc_buffer_new(ctx, 16);
			float *b = (float *) mc_buffer_contents(colB);
			b[0] = 0; b[1] = 1; b[2] = 0; b[3] = 1;
			mc_r_pipeline(enc, pUniform, nil, 0, 0, 0, 0, 3);
			mc_r_buffer(enc, 0, colA, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			mc_r_buffer(enc, 0, colB, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "F-two-draws");
		}
		// G: pass -> blit -> pass in ONE frame (texture uploads interleaved with render passes)
		{
			Enc *enc = mc_enc_new(ctx);
			float clears[] = {1, 0, 0, 0, 1};
			id<MTLBuffer> colA = mc_buffer_new(ctx, 16);
			float *a = (float *) mc_buffer_contents(colA);
			a[0] = 1; a[1] = 0; a[2] = 0; a[3] = 1;
			id<MTLBuffer> colB = mc_buffer_new(ctx, 16);
			float *b = (float *) mc_buffer_contents(colB);
			b[0] = 0; b[1] = 0; b[2] = 1; b[3] = 1;
			mc_render_begin(enc, 1, &tex, clears, nil, 0, 1, 64, 64);
			mc_r_pipeline(enc, pUniform, nil, 0, 0, 0, 0, 3);
			mc_r_buffer(enc, 0, colA, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			id<MTLBuffer> px = mc_buffer_new(ctx, 4);
			unsigned char *q = (unsigned char *) mc_buffer_contents(px);
			q[0] = 1; q[1] = 2; q[2] = 3; q[3] = 255;
			id<MTLTexture> small = mc_texture_new(ctx, 70, 1, 1, 1, 1, 1, 0);
			mc_blit_buffer_to_texture(enc, px, 0, 4, 4, small, 0, 0, 0, 0, 1, 1);
			mc_render_begin(enc, 1, &tex, clears, nil, 0, 1, 64, 64);
			mc_r_pipeline(enc, pUniform, nil, 0, 0, 0, 0, 3);
			mc_r_buffer(enc, 0, colB, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "G-pass-blit-pass");
		}
		// H: depth attachment + depth state
		{
			Enc *enc = mc_enc_new(ctx);
			id<MTLTexture> depth = mc_texture_new(ctx, 252 /*Depth32Float*/, 64, 64, 1, 1, 4 /*RenderTarget*/, 0);
			float clears[] = {1, 0.2f, 0.2f, 0.2f, 1};
			id<MTLBuffer> c = mc_buffer_new(ctx, 16);
			float *p = (float *) mc_buffer_contents(c);
			p[0] = 0.9f; p[1] = 0.3f; p[2] = 0.1f; p[3] = 1;
			mc_render_begin(enc, 1, &tex, clears, depth, 1, 1.0f, 64, 64);
			id<MTLDepthStencilState> ds = mc_depth_state_new(ctx, 7 /*always*/, 1);
			mc_r_pipeline(enc, pConst, ds, 0, 0, 0, 0, 3);
			mc_r_buffer(enc, 0, c, 0);
			mc_r_draw(enc, 3, 1, 0, 0);
			finish(enc, "H-depth");
		}
		// I: 8 frames committed without waiting (multiple frames in flight, like the game), then wait and read back.
		// If the Metal 4 allocator slot is reset while its command buffer is still executing, the last frame's draws
		// silently disappear.
		{
			int INF = argc > 2 ? atoi(argv[2]) : 8;
			if (INF > 16) INF = 16;
			void *dones[16];
			for (int i = 0; i < INF; i++) {
				Enc *enc = mc_enc_new(ctx);
				float clears[] = {1, 0, 0, 0, 1};
				mc_render_begin(enc, 1, &tex, clears, nil, 0, 1, 64, 64);
				id<MTLBuffer> col = mc_buffer_new(ctx, 16);
				float *c = (float *) mc_buffer_contents(col);
				c[0] = (float) (i + 1) / (INF + 1); c[1] = 0.2f; c[2] = 0.4f; c[3] = 1;
				mc_r_pipeline(enc, pUniform, nil, 0, 0, 0, 0, 3);
				mc_r_buffer(enc, 0, col, 0);
				mc_r_draw(enc, 3, 1, 0, 0);
				dones[i] = mc_enc_commit(enc);
			}
			for (int i = 0; i < INF; i++) { mc_cmd_wait(dones[i]); mc_release(dones[i]); }
			printf("INF=%d expected red %d\n", INF, (int) (255.0 * INF / (INF + 1)));
			finish(mc_enc_new(ctx), "I-in-flight");
		}
		{
			Enc *enc = frame(0.9f, 0.9f, 0.1f);
			id<MTLBuffer> vb = mc_buffer_new(ctx, 3 * 12);
			float *v = (float *) mc_buffer_contents(vb);
			float pos[9] = {-1, -1, 0, 3, -1, 0, -1, 3, 0};
			memcpy(v, pos, sizeof pos);
			id<MTLBuffer> ib = mc_buffer_new(ctx, 3 * 2);
			unsigned short *idx = (unsigned short *) mc_buffer_contents(ib);
			idx[0] = 0; idx[1] = 1; idx[2] = 2;
			id<MTLBuffer> args = mc_buffer_new(ctx, 20);
			unsigned int *a = (unsigned int *) mc_buffer_contents(args);
			a[0] = 3; a[1] = 1; a[2] = 0; a[3] = 0; a[4] = 0;
			mc_r_pipeline(enc, pVbuf, nil, 0, 0, 0, 0, 3);
			mc_r_vertex_buffer(enc, 27, vb, 0);
			mc_r_index(enc, ib, 0);
			mc_r_draw_indexed_indirect(enc, args, 0, 1);
			finish(enc, "E-indirect");
		}
	}
	return 0;
}
