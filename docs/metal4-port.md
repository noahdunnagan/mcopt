# Port do mcopt para Metal 4 — estado e mapa

## Situação

| etapa | estado | como ligar |
|---|---|---|
| 1. Present em MTL4 (cópia do drawable em CB próprio) | **funciona**, opt-in | `-Dmcopt.metal4=true` |
| 2. Frame do backend em MTL4 (queue/allocator/CB/encoders/tabelas/blits/present) | **funciona com um defeito** (atlas de blocos), opt-in | `-Dmcopt.metal4.frame=true` |
| 3. Renderer próprio e LOD no MTL4 | **não portado** | — |

Com `mcopt.metal4.frame=true` o mcopt força o renderer vanilla (`Profile.metal4FrameRenderer`),
porque o renderer próprio e o LOD ainda usam o encoder clássico.

## O que funciona

- o jogo entra no mundo e **renderiza** nele: terreno, céu, água, mão, HUD e GUI;
- F3 mostra `Metal 4 (mcopt)`;
- **~650–800 fps** no cenário de bench (cena ainda, 1280×720/1920×1080), sem crash;
- present: `commit → signalDrawable → present`;
- conclusão de frame pelo commit feedback, com fencing para o jogo (`mc_cmd_wait/done`).

## Defeito conhecido

O **atlas de blocos** (`2048x2048x4`) é lido como memória não inicializada (magenta) no caminho
MTL4, apesar de o backend receber **exatamente** os mesmos uploads do clássico (11.000 escritas,
8.848.239 pixels medidos com `MCOPT_BLITLOG=1`) e de o mecanismo de cópia funcionar por região e
por mip no harness. Suspeitas restantes (nenhuma confirmada):

1. identidade do destino: views/lifetime — o upload grava numa textura/view e o draw do terreno lê outra;
2. ordem GPU entre o blit (compute encoder) e o draw que lê o atlas no jogo real (o harness sempre
   espera entre upload e draw; o jogo não).

## Bugs reais encontrados e corrigidos no caminho

| problema | correção |
|---|---|
| encoder MTL4 não herda **scissor** (tudo clipado → drawable magenta) | scissor explícito no passe |
| viewport 0×0 em passes com `width/height` 0 (tela vermelha uniforme) | viewport pelo primeiro attachment |
| `signalDrawable` sem present imediato: janela sem atualizar; present sem signal: SIGSEGV em `signalOnCommandQueue:` | `commit → signal → present` |
| slot do allocator resetado com a GPU ainda executando (frame perdia os draws) | grupo de conclusão por slot |
| cap de residência em 1024 recursos (o jogo usa >12 mil) → drawables/texturas fora do set, janela congelada | cap 65536 + varredura de idade >64 frames, idade renovada a cada uso |
| residência compartilhada sem lock entre render e upload | `os_unfair_lock`; view registra a textura-mãe |
| rotação de slot sem lock entre threads de upload (sprites perdidos) | lock na escolha do slot |
| `mc_enc_empty` sempre `true` no MTL4 (quebrava fences do jogo) | considera `cb4`/encoders do MTL4 |

## Ferramentas

- **`tools/backend_ab.sh`** — paridade do backend sem Minecraft: 19 casos (uniform, vertex buffer com
  descriptor, texturas, views, mips, região, indexado, indireto, dois draws com uniforms/texturas
  diferentes, passe→blit→passe, depth, 8 frames em voo, vértice intercalado, sprite 16×16). Todos
  `PARIDADE: sim`.
- envs de diagnóstico: `MCOPT_METAL4_LOG=1|2`, `MCOPT_METAL4_READBACK=1|2`, `MCOPT_BINDLOG=1`,
  `MCOPT_BLITLOG=1`, `MCOPT_METAL4_TEXLOG=1`, `MCOPT_METAL4_TESTDRAW=1|2|3`,
  `MCOPT_METAL4_PRESENT_DEFER=1`, `MCOPT_METAL4_SYNC=1`, `-Dmcopt.debug.screen=true`,
  `-Dmcopt.debug.present=true`.

## Próximos passos

1. resolver o atlas (identidade do destino / ordem GPU blit→draw);
2. com a imagem correta, rodar o A/B de frame contra o caminho clássico;
3. portar o renderer próprio (`mcown.m`, 58 binds, mesh/object stage) e o LOD (`mclod.m`, 57 binds,
   `mc_pre`), etapa 3 — só então `mcopt.metal4.frame` pode virar default.
