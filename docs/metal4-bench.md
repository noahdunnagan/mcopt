# Metal 4 vs Metal 3 — vale a pena no mcopt?

Medido em 2026-11-30, Apple M4 (10 núcleos de GPU, 24 GB), macOS 27.2.1, SDK 27.2, Metal 4
suportado (`MTLGPUFamilyMetal4` = 1). Mundo: `bench/world-pristine` do aluminium, câmera parada em
`-24,80,61` (look 0,10), noon, RD16, 1920x899, VSync off, 8 s de aquecimento + 20 s medidos.

**Resumo: Metal 4 não é alavanca de fps neste renderer.** O frame é limitado pela GPU (~1,5 ms) e o
encode de todos os draws custa ~0,02 ms. Portar o backend para argument tables (obrigatório no
`MTL4RenderCommandEncoder`) traz cauda de encode melhor e **nenhum** ganho de vazão — não vale o
refactor. O fps mora na geometria da GPU, não na API.

## 1. O jogo: onde o frame vai

Instância `bench/mcopt` com o jar do fork, `-Dmcopt.own.int.frameLog=true` +
`-Dmcopt.metal.gpuCount=true` (instrumentação; o fps abaixo é medido **com** ela, então vale como
estrutura, não como número de release — ver §2).

| grandeza (p50/frame) | valor |
|---|---|
| wall do frame | 1,499 ms |
| CPU do render thread | 0,492 ms |
| região `render` | 0,339 ms |
| espera de command buffer em voo | **0,927 ms** |
| espera de drawable / pacer / fence | ~0 |
| passes por frame | 4 |
| command buffers (main + pre) | 1 + 1 |
| draws por frame | **72** (p95 77) |
| encoders | 3 |

Leitura: o render thread entrega o frame em ~0,5 ms de CPU e **espera a GPU** o resto. Com 72 draws
por frame, o encode inteiro é ~0,1% do frame. Não há CPU a economizar na API.

Geometria por frame (3 frames amostrados, prims por pipeline):

| pipeline | prims/frame |
|---|---:|
| `own translucent` | ~281k |
| `own solid` | ~65k |
| `minecraft:pipeline/clouds` | ~19,6k |
| `own cutout` | ~8,4k |

O peso está no terreno translúcido + sólido e nas nuvens, como draw/estado de GPU — exatamente o que
Metal 4 **não** muda.

## 2. O build do fork rende o mesmo que o jar do autor

Mesma cena, sem instrumentação, 20 s:

| jar | fps | p50 | p99 | 1% low |
|---|---:|---:|---:|---:|
| `mcopt-0.3.0-alpha.2.jar` (release) | 799,1 | 1,100 ms | 4,831 ms | 207,0 |
| fork compilado local (`tools/release`) | 780,7 | 1,123 ms | 4,907 ms | 203,8 |

Diferença dentro da variação entre rodadas (~5–10%, documentada no BENCHMARKS do aluminium). O build
local é fiel; as medições abaixo valem para o fork.

## 3. Metal 4 x Metal 3 no encode (caso de estresse)

Como 72 draws é pouco para separar as APIs, o bench isolado usa **8 passes × 180 draws = 1440
draws/frame** (20× o jogo), com o bind por draw que o mcopt faz: vertex buffer com offset, uniform
com offset, atlas, sampler. Metal 3 = 4 chamadas de encoder por draw; Metal 4 = 4 escritas numa
`MTL4ArgumentTable` ligada uma vez por pass e mutada entre draws (o padrão recomendado pela Apple,
não uma tabela por draw), com o index buffer virando `MTLGPUAddress` na chamada.

`tools/metal4_bench.m`, 3 rodadas, mesmo binário:

| caminho | p50 | p95 | p99 | média |
|---|---|---|---|---|
| Metal 3 | 0,19 / 0,19 / 0,20 ms | 0,48 / 0,43 / 0,39 ms | 0,91 / 0,66 / 0,48 ms | 0,22 / 0,23 / 0,23 ms |
| Metal 4 | 0,21 / 0,21 / 0,21 ms | 0,23 / 0,24 / 0,22 ms | 0,38 / 0,39 / 0,23 ms | 0,22 / 0,22 / 0,22 ms |

- **Vazão: empate** (média 0,22–0,23 ms/frame). p50 do Metal 4 é ~0,01–0,02 ms pior.
- **Cauda: Metal 4 leva** — p95 ~0,23 ms contra ~0,4 ms e p99 0,23–0,39 contra 0,48–0,91 ms.
- **Pixels: idênticos** (0 bytes diferentes em 8.294.400 nas três rodadas).
- **GPU: não comparável.** `MTL4CommitFeedback.GPUStartTime/GPUEndTime` e o par do command buffer
  clássico não medem a mesma janela (0,05 ms × 0,28 ms com saída idêntica). Não usar como ganho.
- Variante sem `attributeStride` (stride assado no pipeline): 0,22 ms, mesma ordem.

## 4. Veredito

1. **Não** portar o backend para Metal 4 agora. O custo é reescrever todo bind (backend, terreno
   próprio, LOD, rec) para argument tables; o retorno medido é zero de fps e cauda de encode menor
   num caminho que já não é gargalo.
2. Se a cauda do render thread aparecer como problema (frameLog com `renderUs`/`inflightUs` altos),
   aí sim o caminho Metal 4 tem argumento — com número na mão, não por antecipação.
3. Do Metal 4, sem tocar em encoder, sobra: `MTL4PipelineDataSetSerializer` (startup, não fps) e os
   encoders suspensos/retomados entre command buffers (só junto com o port).

## 5. Onde o fps realmente está

Pelas próprias medições: GPU por frame ~1,5 ms, dominada por `own translucent` (~281k prims/frame),
`own solid` (~65k) e nuvens (~19,6k prims). Os ângulos com retorno, em ordem de custo/benefício:

- oclusão/unidade do translúcido (já existe `uocc`; medir o que sobrou com `-Dmcopt.metal.trace`);
- as 4 passes por frame (store/load de cor e profundidade — `loadAction/storeAction` por pass);
- nuvens (19,6k prims/frame num mundo sem nuvem dinâmica necessária — custo fixo);
- far terrain (`mcopt.lod=true`) deslocando o custo de near terrain para mesh LOD.

## Reproduzir

```bash
# microbench (não entra no jar)
clang -fno-objc-arc -O2 -Wall -arch arm64 -mmacosx-version-min=26.0 \
  -framework Metal -framework Foundation -framework CoreVideo -framework QuartzCore \
  -o /tmp/m4bench tools/metal4_bench.m
/tmp/m4bench       # os dois caminhos + comparação de pixel
/tmp/m4bench 1     # só Metal 3
/tmp/m4bench 2     # só Metal 4
/tmp/m4bench 3     # só Metal 4 sem attributeStride

# jogo (instância do aluminium)
cd ~/Documents/aluminium
cp "<fork>/dist/mcopt-0.3.0-alpha.2.jar" bench/mcopt/mods/mcopt.jar
rm -rf "bench/mcopt/saves/Bench World" && cp -R bench/world-pristine "bench/mcopt/saves/Bench World"
caffeinate -dims tools/bench_lock.sh python3 tools/launch.py --dir bench/mcopt \
  --label mcopt-fork --world "Bench World" --width 1920 --height 1080 \
  --jvm-arg=-Daluminium.backend.disabled=true --jvm-arg=-Daluminium.bench.still=true \
  --jvm-arg=-Daluminium.bench.pos=-24,80,61 --jvm-arg=-Daluminium.bench.look=0,10 \
  --jvm-arg=-Daluminium.bench.time=noon --jvm-arg=-Daluminium.bench.clean=true \
  --jvm-arg=-Daluminium.bench.seconds=12
```

## 6. O caminho vanilla (o caso de muitos draws)

Com `-Dmcopt.profile=none` o jogo usa o renderer vanilla sobre o backend Metal — o cenário de **muitos
draws**, onde argument tables deveriam render. Mesma cena, instrumentado (`frameLog` + `gpuCount`):

| grandeza (p50/frame) | valor |
|---|---|
| fps | 370,2 (p50 2,43 ms; 1% low 192) |
| CPU do render thread | 1,227 ms |
| espera de fence (GPU) | **1,213 ms** |
| draws por frame | **1402** (p95 1529) |
| passes | 4 (p95 11) |
| command buffers | 1 |

Comparação direta com o microbench: 1402 draws/frame no jogo × 1440 draws/frame no bench.

| caminho | p50 | média |
|---|---|---|
| Metal 3 (1440 draws) | 0,19–0,20 ms | 0,22–0,23 ms |
| Metal 4 (1440 draws) | 0,21 ms | 0,22 ms |

Ou seja: **no número de draws real do caminho mais pesado (1402), o Metal 4 não reduz o encode** — no
jogo esse encode já é 0,2 ms de um frame de 2,5 ms, e o render thread passa 1,2 ms parado esperando
a GPU. O argument table não compra vazão porque a validação que ele tira não é o custo.

Os dois renderers, medidos:

| perfil | fps | draws/frame | onde o tempo vai |
|---|---:|---:|---|
| `indie` (renderer próprio, padrão) | 780,7 | 72 | GPU ~1,5 ms; espera de in-flight 0,93 ms |
| `none` (vanilla no backend Metal) | 370,2 | 1402 | CPU 1,23 ms; espera de fence 1,21 ms |

Em ambos, o Metal 4 não tem onde ganhar: um é limitado pela GPU, o outro pela GPU no fence.

## 7. Etapa 1 do swap: present no Metal 4 (branch `metal4`)

Primeira fatia do swap que fecha um frame inteiro e é verificável: o **copy+present do drawable** sai do
command buffer do frame e vira um `MTL4CommandBuffer` numa `MTL4CommandQueue`.

- o command buffer do frame codifica um `MTLSharedEvent`; a fila MTL4 espera por esse valor, então a cópia só
  amostra o frame depois que ele terminou;
- o pass usa `MTL4RenderCommandEncoder` + `MTL4ArgumentTable` (textura do frame + sampler) e o draw de 3
  vértices do pipeline de present que já existia;
- a textura de origem entra num `MTLResidencySet` da fila (residência explícita, que no Metal 4 é
  responsabilidade da aplicação);
- depois do commit: `signalDrawable` + `present`; o `gpuLatency` que o pacer usa sai do feedback do commit;
- `MCOPT_METAL4=0` volta ao caminho clássico (A/B). Deployment target do nativo foi para 26.0 (o mod já
  exigia macOS 26).

### Resultado (mesma cena, 2 rodadas válidas por lado; as rodadas 3 saíram do protocolo)

| build | fps | p50 | p99 | 1% low |
|---|---:|---:|---:|---:|
| present MTL4 | 791,4 / 774,9 | 1,200 / 1,222 ms | **2,90 / 2,90 ms** | **345 / 345 fps** |
| clássico (na mesma CB) | 774,9 / 776,6 | 1,125 / 1,127 ms | 4,96 / 4,84 ms | 202 / 207 fps |

- vazão: igual dentro da variação (~±1%);
- **cauda: p99 −41% e 1% low +69%**;
- p50 paga ~0,08 ms (o commit extra na fila MTL4 + o evento).

Ressalva honesta: o ganho vem de **tirar a cópia+present do command buffer do frame**, não da API em si —
separar o present numa CB clássica própria provavelmente daria o mesmo. Para separar "arquitetura" de
"API" falta o terceiro braço (split em MTL3); é o próximo experimento natural.

### O que falta para o swap inteiro

| etapa | escopo | tamanho |
|---|---|---|
| **2** | passes/binds/draws/blits do frame no MTL4 (backend) | ~250 pontos de contato: 51 CBs, 87 binds clássicos, 23 blits |
| **3** | renderer próprio + LOD + capture/rec (mesh/object stage, 17 binds) | mesma ordem de grandeza |

Até lá, o perfil padrão (`indie`) continua desenhando o terreno no encoder clássico; o present já é Metal 4.

### Correção pós-teste: manchas com VSync off e crash no retire

Duas falhas apareceram no teste de jogo real (VSync off), ambas no contrato de fim de frame:

1. **Manchas roxas / frame corrompido.** O Java libera o drawable e devolve a textura do frame ao jogo
   quando o command buffer do frame termina (`MetalSurface.blitFromTexture` -> `afterGpuFinishes`,
   `MetalEncoder.retire`). Com a cópia em outra fila, ela terminava *depois* disso: o jogo reescrevia a
   textura enquanto a cópia lia. Correção: o handle que `mc_enc_commit` devolve (`MCFrameDone`) só
   completa quando o command buffer do frame **e** o da cópia terminaram (`dispatch_group`), então
   `cmdWait`/`cmdDone` e o retire carregam os dois.
2. **SIGSEGV no `Native.release` durante o retire.** O handle virou um slot de ring (struct de C), mas o
   `retire` do Java chama `mc_release` no handle -- `objc_msgSend` em memória crua. Correção: o handle é
   um objeto ObjC (`MCFrameDone`), alocado por submit e liberado pelo próprio Java.

Números depois das duas correções (mesma cena, MTL4 on x off, 1 rodada cada, sem hs_err):

| build | fps | p50 | p99 | 1% low |
|---|---:|---:|---:|---:|
| MTL4 | 862,2 | 1,120 ms | 2,33 ms | 429,3 |
| clássico | 845,1 | 1,125 ms | 3,38 ms | 295,5 |

Jar instalado em `profiles/mcopt/mods/mcopt-0.3.0-alpha.2-metal4.jar`, sha256 `cd9fe11e…`.

### O bug das manchas: diagnóstico final

O vídeo do usuário resolveu: extraí 137 quadros (`ffmpeg -vf fps=20`), scaneei por magenta e o padrão
apareceu — **regiões grandes de magenta puro (255,0,255) com ruído arco-íris** por cima do frame correto,
também nas bordas de blocos e no hotbar. Isso é memória não inicializada sendo apresentada, não textura do jogo.

Causa: a cópia do present (fila MTL4) lê a textura do frame enquanto o **frame seguinte** já a reescreve na
fila clássica. No caminho clássico a cópia vive no mesmo command buffer, então a ordem é garantida; com a
cópia em outra fila, nada ordenava as duas. Correção: a fila MTL4 sinaliza um `MTLSharedEvent` ao fim de cada
cópia (`signalEvent` após o commit) e o command buffer do frame seguinte espera esse valor
(`encodeWaitForEvent`, só quando ainda não foi sinalizado).

Correções da mesma família que entraram junto: o handle de fim de frame cobre frame+cópia (retire do Java),
o handle é objeto ObjC (o `mc_release` do Java), a textura do drawable entra no residency set, o command
buffer da cópia só é liberado no feedback, e tabelas/options giram 4× (sem espera).

Validação: **50 capturas de janela em 3 rodadas, 0 pixel magenta** (antes ~1 a cada 15). Hipóteses
descartadas por teste: allocator novo por present, `own.int.animOnePass=false` + `own.int.atlasWrite=false`,
e residência do drawable sozinha. O caminho clássico (`-Dmcopt.metal4=false`) serviu de controle: 20/20 capturas limpas.
