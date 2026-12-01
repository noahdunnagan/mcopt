# Inventario da API nativa e o destino no Metal 4

Gerado por tools/metal4_inventory.py a partir de metal/src/main/native/. Cada simbolo mc_*
exportado aparece uma vez, na etapa que o converte.

## Frame: command buffer e conclusao (etapa 2) (10 simbolos)

Destino: MTL4CommandQueue + MTL4CommandAllocator + MTL4CommandBuffer; conclusao via MTL4CommitFeedback (MCFrameDone).
mc_cmd_done, mc_cmd_gpu_end, mc_cmd_gpu_start, mc_cmd_gpu_us, mc_cmd_wait, mc_enc_commit, mc_enc_counters, mc_enc_empty, mc_enc_new, mc_frame_cmd

## Render pass e encoder (etapa 2) (7 simbolos)

Destino: MTL4RenderPassDescriptor + MTL4RenderCommandEncoder; suspend/resume com MTL4RenderEncoderOption.
mc_discard, mc_pass_test, mc_render_begin, mc_render_resume, mc_render_suspend, mc_tl_restart, mc_tl_restart_ok

## Bindings (etapa 2) (8 simbolos)

Destino: MTL4ArgumentTable (setAddress/attributeStride, setTexture, setSamplerState); bytes em staging buffer; use vira residency.
mc_r_buffer, mc_r_bytes, mc_r_index, mc_r_pipeline, mc_r_scissor, mc_r_texture, mc_r_use, mc_r_vertex_buffer

## Draws (etapa 2) (8 simbolos)

Destino: Mesmos draws, com indexBuffer como MTLGPUAddress (drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferLength:).
mc_r_draw, mc_r_draw_indexed, mc_r_draw_indexed_indirect, mc_r_draw_indirect, mc_r_multi_draw, mc_r_multi_draw_indexed, mc_r_multi_draw_indexed_separate, mc_r_multi_draw_separate

## Blits e uploads (etapa 2) (17 simbolos)

Destino: MTL4ComputeCommandEncoder (copyFromBuffer/copyFromTexture/fillBuffer). O pre do terreno entra na etapa 3.
mc_blit, mc_blit_buffer, mc_blit_buffer_to_texture, mc_blit_fill, mc_blit_texture_to_buffer, mc_blit_texture_to_texture, mc_clear_rect, mc_pre, mc_pre_blit_buffer, mc_pre_compute, mc_pre_end_encoders, mc_pre_fill, mc_present, mc_present_dropped, mc_present_queued, mc_present_queued_acquire, mc_present_skipped

## Apresentacao (etapa 1, feito) (9 simbolos)

Destino: Feito: copia+present em CB MTL4 proprio, opt-in. No port completo o pass volta para o CB do frame + signalDrawable/present.
mc_cadence_handler, mc_cadence_present, mc_cadence_presented, mc_layer_configure, mc_layer_next, mc_pace, mc_pace_adapt, mc_pace_extra_ms, mc_sleep_precise

## Recursos (sem troca) (21 simbolos)

Destino: Nenhuma: device, texturas, buffers, samplers, pipelines e pools nao mudam (PSO classico e aceito pelo encoder MTL4).
mc_buffer_contents, mc_buffer_gpu_address, mc_buffer_length, mc_buffer_new, mc_buffer_private, mc_create, mc_depth_state_new, mc_device_allocated, mc_host_seconds, mc_library_new, mc_max_buffer_length, mc_pipeline_new, mc_pool_add, mc_pool_take, mc_release, mc_sampler_new, mc_texture_buffer, mc_texture_buffer_alignment, mc_texture_new, mc_texture_resident, mc_texture_view

## Instrumentacao e flags (etapa 4) (17 simbolos)

Destino: Counter heap (MTL4CounterHeap) ou desligado; gpuCount (proxy de encoder) precisa de reescrita.
mc_cpu_flags, mc_diag_enable, mc_gpucount_enable, mc_gpucount_label, mc_last_compute_group, mc_metal4, mc_metal4_off, mc_metal4_on, mc_profile_begin, mc_profile_count, mc_profile_end, mc_profile_labels, mc_profile_read, mc_profile_read_abs, mc_profiled_blit, mc_profiled_compute, mc_set_rp_log

## Outros (2 simbolos)
mc_r_debug_pop, mc_r_debug_push

## Etapas do port

1. Present em MTL4 (feito, opt-in): copia do drawable em CB proprio, ordenada por evento.
2. Backend do jogo no MTL4 (flag mcopt.metal4.frame): queue/allocator/CB/encoders/argument tables/blits/commit.
3. Renderer proprio e LOD: mcown.m (58 binds, mesh/object stage), mclod.m (57 binds), mc_pre (culling).
4. Instrumentacao: perfil, gpuCount, diag (medem o resto; por ultimo).

Cada etapa entra atras de uma flag, com A/B de pixel e de frame antes de virar default.