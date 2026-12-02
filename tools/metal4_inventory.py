#!/usr/bin/env python3
"""Gera docs/metal4-api-inventory.md: cada simbolo nativo mc_* e o destino no Metal 4.

  tools/metal4_inventory.py
"""
import glob, os, re, collections

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
native = os.path.join(root, 'metal/src/main/native')

symbols = set()
for path in glob.glob(os.path.join(native, '*.m')) + glob.glob(os.path.join(native, '*.h')):
    with open(path, encoding='utf-8', errors='replace') as f:
        for m in re.finditer(r'\bmc_[a-z0-9_]+\s*\(', f.read()):
            symbols.add(m.group(0).rstrip('( ').strip())

GROUPS = [
  ('Frame: command buffer e conclusao (etapa 2)', {'mc_enc_new','mc_enc_commit','mc_cmd_wait','mc_cmd_done','mc_cmd_gpu_us','mc_cmd_gpu_start','mc_cmd_gpu_end','mc_enc_empty','mc_frame_cmd','mc_enc_counters'},
   'MTL4CommandQueue + MTL4CommandAllocator + MTL4CommandBuffer; conclusao via MTL4CommitFeedback (MCFrameDone).'),
  ('Render pass e encoder (etapa 2)', {'mc_render_begin','mc_render_suspend','mc_render_resume','mc_pass_test','mc_tl_restart','mc_tl_restart_ok','mc_discard'},
   'MTL4RenderPassDescriptor + MTL4RenderCommandEncoder; suspend/resume com MTL4RenderEncoderOption.'),
  ('Bindings (etapa 2)', {'mc_r_pipeline','mc_r_buffer','mc_r_vertex_buffer','mc_r_bytes','mc_r_texture','mc_r_scissor','mc_r_use','mc_r_index'},
   'MTL4ArgumentTable (setAddress/attributeStride, setTexture, setSamplerState); bytes em staging buffer; use vira residency.'),
  ('Draws (etapa 2)', None,
   'Mesmos draws, com indexBuffer como MTLGPUAddress (drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferLength:).'),
  ('Blits e uploads (etapa 2)', None,
   'MTL4ComputeCommandEncoder (copyFromBuffer/copyFromTexture/fillBuffer). O pre do terreno entra na etapa 3.'),
  ('Apresentacao (etapa 1, feito)', None,
   'Feito: copia+present em CB MTL4 proprio, opt-in. No port completo o pass volta para o CB do frame + signalDrawable/present.'),
  ('Recursos (sem troca)', None,
   'Nenhuma: device, texturas, buffers, samplers, pipelines e pools nao mudam (PSO classico e aceito pelo encoder MTL4).'),
  ('Instrumentacao e flags (etapa 4)', None,
   'Counter heap (MTL4CounterHeap) ou desligado; gpuCount (proxy de encoder) precisa de reescrita.'),
]

def group_of(s):
    if s in GROUPS[0][1]: return 0
    if s in GROUPS[1][1]: return 1
    if s in GROUPS[2][1]: return 2
    if s.startswith('mc_r_draw') or s.startswith('mc_r_multi'): return 3
    if s.startswith('mc_blit') or s.startswith('mc_pre') or s == 'mc_clear_rect': return 4
    if s.startswith('mc_present') or s.startswith('mc_cadence') or s.startswith('mc_layer') or s.startswith('mc_pace') or s == 'mc_sleep_precise': return 5
    if s.startswith(('mc_buffer','mc_pool','mc_texture','mc_sampler','mc_library','mc_pipeline')) or s in {'mc_depth_state_new','mc_create','mc_release','mc_max_buffer_length','mc_device_allocated','mc_host_seconds'}: return 6
    if s.startswith(('mc_profile','mc_gpucount')) or s in {'mc_diag_enable','mc_set_rp_log','mc_cpu_flags','mc_last_compute_group','mc_metal4','mc_metal4_on','mc_metal4_off'}: return 7
    return 8

buckets = collections.defaultdict(list)
for s in sorted(symbols): buckets[group_of(s)].append(s)

out = ['# Inventario da API nativa e o destino no Metal 4', '',
       'Gerado por tools/metal4_inventory.py a partir de metal/src/main/native/. Cada simbolo mc_*',
       'exportado aparece uma vez, na etapa que o converte.', '']
for i, (name, _, note) in enumerate(GROUPS):
    syms = buckets[i]
    out += ['## %s (%d simbolos)' % (name, len(syms)), '', 'Destino: ' + note, ', '.join(syms), '']
if buckets[8]:
    out += ['## Outros (%d simbolos)' % len(buckets[8]), ', '.join(buckets[8]), '']
out += ['## Etapas do port', '',
        '1. Present em MTL4 (feito, opt-in): copia do drawable em CB proprio, ordenada por evento.',
        '2. Backend do jogo no MTL4 (flag mcopt.metal4.frame): queue/allocator/CB/encoders/argument tables/blits/commit.',
        '3. Renderer proprio e LOD: mcown.m (58 binds, mesh/object stage), mclod.m (57 binds), mc_pre (culling).',
        '4. Instrumentacao: perfil, gpuCount, diag (medem o resto; por ultimo).', '',
        'Cada etapa entra atras de uma flag, com A/B de pixel e de frame antes de virar default.']

p = os.path.join(root, 'docs/metal4-api-inventory.md')
with open(p, 'w', encoding='utf-8') as f: f.write('\n'.join(out))
print('%s: %d simbolos' % (p, len(symbols)))