# c2me (id `c2me`) — absorver o *scheduling* do worldgen, não o worldgen

**Veredito:** absorvida **uma** fatia, o *coalescing* de updates de luz do módulo de scheduling do C2ME
(`opts-scheduling`), em `mcopt.metal.absorb.c2me` atrás de `-Dmcopt.absorb.c2me=true` (**default OFF**),
só no cliente e só quando o mod original **não** está carregado. O paralelismo de worldgen do C2ME em si
— o *chunk system* reescrito (flowsched) e a serialização assíncrona de chunk — **não** foi absorvido: é
de outra ordem de tamanho e de risco, e a estimativa está em §6. Compile: `:metal:compileJava` passa;
nada foi rodado no Minecraft (regra do lote), então a única coisa validada do mixin é alvo/assinatura
(`javap` na 26.3) — a injeção em si não foi exercitada em runtime.

## 1. O que o mod faz

C2ME 0.4.2-alpha.0.126 (ishland, LGPL-3.0) é um *mod de threading do chunk system*, não um mod de
render. O jar externo carrega 20 jars internos + 8 bibliotecas (asyncutil, caffeine, rxjava, jctools,
mixinsquared, toml, exp4j, core). As peças que interessam para "worldgen paralelo":

| módulo (jar interno) | classes | o que muda |
|---|---:|---|
| `base` | 199 | o scheduler próprio (`com.ishland.flowsched.scheduler.StatusAdvancingScheduler`, `ItemHolder`, `KeyStatusPair`, `TicketSet`), o executor (`BucketTaskPriorityQueue`, `WorkerThread`, `UrgentWorkerThread`), config, prioridade de thread (`ThreadPriorityPresets`), ~80 *accessors* de vanilla e os desvios de task do chunk builder do cliente |
| `rewrites-chunk-system` | 61 | **troca o chunk system vanilla inteiro**: `NewChunkHolderVanillaInterface`, `TheChunkSystem`, `ChunkLoadingContext`, `ChunkState`, statuses próprios (`Deferred`, `ReadFromDiskAsync`, `ServerAccessible`, `ServerBlockTicking`…), `async_chunkio/AsyncSerializationManager`, `VanillaWorldGenerationDelegate` |
| `rewrites-chunk-serializer`, `rewrites-chunkio` | — | serialização e IO de chunk fora da main thread (escrita/leitura assíncrona, `StorageIoWorker` próprio) |
| `threading-lighting` | 3 mixins | light engine em paralelo (3 mixins, mas acoplado ao chunk system novo) |
| `opts-scheduling` | 24 | **scheduling**: mid-tick chunk tasks (default **-1, desligado**), *coalescing* de updates de luz (default ligado), autosave periódico/adiado, shutdown, `unloadQueue.size()` sem limite no `processUnloads`, executor main-thread no `EntityStorage.loadEntities` |
| `opts-worldgen-vanilla` | 9 | aquifer com posições pré-calculadas (`@Overwrite` de `computeSubstance`, ~400 linhas), `fillCell` da interpolação de densidade desenrolado (~200 linhas), `Beardifier` com arrays em vez de `List`, cache thread-local de `Block.isShapeFullBlock` |
| `opts-worldgen-general` | 7 | cache fraco de samplers no `DensityFunctionCompiler`, `LegacyRandomSource` → versão sem `AtomicLong`, randoms thread-local |
| `fixes-worldgen-threading-issues` | ~50 mixins | torna o worldgen vanilla seguro sob concorrência: transformador ASM que põe `volatile` em campos, `CheckedThreadLocalRandom`, trava de estruturas, deadlocks |
| `fixes-worldgen-vanilla-bugs` | 2 | `ensureChunkStatusBeforeCallback`: só avisa `ChunkMap.onFullChunkStatusChange` se o future daquele status realmente completou |
| `opts-chunkio`, `opts-allocs`, `opts-math`, `opts-natives-math`, `notickvd`, `client-uncapvd`, `server-utils` | — | IO/alocação/matemática nativa (4,6 MB de `.so`/`.dylib`), "não tickar VDs distantes", uncap de VD no cliente |

Resumo: o ganho grande do C2ME vem de **substituir o chunk system** (tarefas por status, pool próprio,
IO assíncrono) e de **reescrever a matemática do worldgen** (aquifer/interpolação). Nada disso é uma
"otimização de 200 linhas"; é um runtime paralelo de geração.

## 2. O que o mcopt já cobre

O mcopt não tem chunk system próprio — quem gera chunk é o vanilla, com as otimizações locais do mcopt em
volta. O que já existe e conversa com o C2ME:

- **Chunk IO / save:** [ChunkIo.java](../../metal/src/main/java/mcopt/metal/chunkio/ChunkIo.java) +
  [RegionFileStorageMixin.java](../../metal/src/main/java/mcopt/metal/mixin/chunkio/RegionFileStorageMixin.java)
  (`mcopt.chunk.saveSkip`) pulam a escrita cujos bytes já estão no region file. O
  [ChunkIoMixinPlugin.java](../../metal/src/main/java/mcopt/metal/mixin/chunkio/ChunkIoMixinPlugin.java) já
  **se retira quando `c2me` está carregado** — o C2ME escreve por storage próprio.
- **Pipeline de chunk:** [ChunkOpt.java](../../metal/src/main/java/mcopt/metal/chunk/ChunkOpt.java) cobre
  parse/serialize de paleta sem DFU ([FastPalette.java](../../metal/src/main/java/mcopt/metal/chunk/FastPalette.java)),
  POI ([PoiScan.java](../../metal/src/main/java/mcopt/metal/chunk/PoiScan.java)), random ticks por chunk,
  `chunkGet`; [LightSnapshots.java](../../metal/src/main/java/mcopt/metal/chunk/LightSnapshots.java) e
  [CowLong2ObjectMap.java](../../metal/src/main/java/mcopt/metal/alloc/CowLong2ObjectMap.java) trocam clone
  de mapa de luz por copy-on-write/snapshot base+delta.
- **Onde o C2ME também mexe, o mcopt se retira:** [ChunkMixinPlugin.java](../../metal/src/main/java/mcopt/metal/mixin/chunk/ChunkMixinPlugin.java)
  tem `YIELDS_TO` para `c2me` em `ChunkAccessSectionMixin` e `PalettedContainerFactoryMixin`.
- **Worldgen — amostragem de ruído nativa:** [GenNoiseChunkMixin.java](../../metal/src/main/java/mcopt/metal/mixin/gen/GenNoiseChunkMixin.java)
  + [GenServerNoise.java](../../metal/src/main/java/mcopt/metal/lod/GenServerNoise.java) +
  [LodNativeNoise.java](../../metal/src/main/java/mcopt/metal/lod/LodNativeNoise.java)
  (`mcopt.gen.nativeNoise`) fazem o `NoiseChunk` amostrar por cópias nativas — é a resposta do mcopt ao
  mesmo custo que o C2ME ataca com aquifer/interpolação, por outro caminho (e opt-in).
- **Worldgen — prioridade de thread:** [GenWorldgenQosMixin.java](../../metal/src/main/java/mcopt/metal/mixin/gen/GenWorldgenQosMixin.java)
  + [LodGenQos.java](../../metal/src/main/java/mcopt/metal/lod/LodGenQos.java) (`mcopt.gen.worldgenQos`)
  põem cada thread que preenche chunk numa classe de QoS do macOS; [mixin/qos/WorkerQosMixin.java](../../metal/src/main/java/mcopt/metal/mixin/qos/WorkerQosMixin.java)
  faz o mesmo para as threads `Worker-Main`. É o equivalente local do `ThreadPriorityPresets` do C2ME, mas
  por outro mecanismo: o mcopt usa `pthread_set_qos_class_self_np` (classe de QoS do macOS), enquanto o C2ME no
  macOS usa `pthread_setschedparam` (e `sched_setscheduler`/nice no Linux).
- **Sinal por passo de geração:** [GenSignalMixin.java](../../metal/src/main/java/mcopt/metal/mixin/edge/GenSignalMixin.java)
  + [EdgeCap.java](../../metal/src/main/java/mcopt/metal/EdgeCap.java) marcam cada `ChunkStatusTasks` — não é
  scheduling, mas é o único ponto do mcopt que olha status de chunk.
- **Cache de block state em paralelo no boot:** [Startup.java](../../metal/src/main/java/mcopt/metal/Startup.java)
  (`mcopt.startup.blockCache=parallel`) — worldgen depende desses caches; o C2ME não tem equivalente.

Nenhuma flag desta fatia aparece em `indie.properties`/`alpha.properties`, então nada muda de perfil.

## 3. O que foi implementado e por quê

**Fatia:** *coalescing* de updates de luz, a ideia do
`opts-scheduling/mixin/task_scheduling/{MixinServerChunkManager,MixinChunkHolder}` do C2ME — com uma
mudança de mecanismo.

O que o vanilla faz (26.3, verificado no jar decompilado):

1. O storage do light engine (`LayerLightSectionStorage`, rodando nas threads de
   `ThreadedLevelLightEngine`) chama `LightChunkGetter.onLightUpdate(LightLayer, SectionPos)` — implementado por
   `ServerChunkCache` — **de uma thread do light engine**, uma vez por update de seção (e também da main thread em
   `tryScheduleUpdate`).
2. O corpo vanilla só enfileira `mainThreadProcessor.execute(() -> …)` — **uma task por update**.
3. Cada task, quando roda, faz `getVisibleChunkIfPresent(pos.chunk().pack())`, depois
   `ChunkHolder.sectionLightChanged(layer, pos.y())` (que só liga um bit num `BitSet` por camada) e, se
   mudou, `chunkHoldersToBroadcast.add(holder)`.
4. E — o custo escondido — `ServerChunkCache$MainThreadExecutor.pollTask()` roda
   `runDistanceManagerUpdates()` (propagação de tickets + `chunkMap.promoteChunkMap()` +
   `chunkMap.runGenerationTasks()`) **antes de cada task**, e ainda `lightEngine.tryScheduleUpdate()`.
   N tasks de luz = N passadas de distance manager.

O que o C2ME faz: troca o passo 2 por marcação de seções sujas num par de `AtomicIntegerArray` por
`ChunkHolder` e **uma** task por chunk holder; ainda paga uma task (e um `pollTask`/`runDistanceManagerUpdates`)
por holder, e faz o lookup do holder **fora** da main thread (leitura de mapa não concorrente a partir da
thread do light engine).

O que esta fatia faz ([ServerChunkCacheLightMixin.java](../../metal/src/main/java/mcopt/metal/absorb/c2me/mixin/ServerChunkCacheLightMixin.java)):

- `onLightUpdate` (HEAD, cancellable): em vez de enfileirar task, joga o `SectionPos` numa
  `ConcurrentLinkedQueue` por camada, **por level**. Nada de mapa de chunk fora da main thread.
- `ServerChunkCache.tick` (HEAD): drena as duas filas na main thread e roda exatamente o corpo da task
  vanilla — `getVisibleChunkIfPresent`, `sectionLightChanged`, `chunkHoldersToBroadcast.add`. Zero tasks
  submetidas, zero `runDistanceManagerUpdates` extra.
- A fila é por instância de `ServerChunkCache`, então trocar de mundo não leva update pendente de um level
  para outro.

Por que **este** recorte:

- É **equivalente por construção**: o único estado tocado é o `BitSet` de seções sujas do `ChunkHolder`
  (idempotente — update repetido da mesma seção só re-liga o bit) e o `Set` de broadcast, na main thread.
  O tick de broadcast não muda: o vanilla enfileira durante o tick N, a task roda no ócio depois do tick N e
  o `broadcastChangedChunks` do tick N+1 envia; aqui o lote é aplicado no **início** do tick N+1 e o mesmo
  `broadcastChangedChunks` envia. Sob MSPT alto o nosso caminho é até mais cedo (a task vanilla pode cair
  no ócio depois do tick N+1).
- É a parte do C2ME que é **default-on e sem reentrância**: não executa task arbitrária no meio do tick
  (o que o `midTickChunkTasks` faz, e o C2ME o deixa desligado por default).
- É onde o mcopt não tinha nada: grep antes da fatia não achava `onLightUpdate` nem `runDistanceManagerUpdates`
  em `metal/src/main/java`.

## 4. Como ligar

```text
-Dmcopt.absorb.c2me=true                 # liga a fatia (default OFF; só cliente; só sem o mod c2me)
-Dmcopt.absorb.c2me.stats=true           # opcional: 1 linha por minuto com contadores + p50/p99 do tick
```

Ou, via `config/mcopt.properties`, as mesmas chaves (`mcopt.absorb.c2me=true`). O JSON de mixin é
`metal/src/main/resources/mcopt-absorb-c2me.mixins.json` (package `mcopt.metal.absorb.c2me.mixin`,
plugin `mcopt.metal.absorb.c2me.C2meMixinPlugin`, `client`, `defaultRequire: 0`) — **falta registrar no
`fabric.mod.json`**, o que o lote faz depois.

Se o mixin de `tick` não aplicar (é o que `defaultRequire: 0` permite acontecer em silêncio), o campo
`mcopt$batching` nunca vira `true` e o `onLightUpdate` deixa o vanilla rodar: **o pior caso é o
comportamento vanilla, nunca update de luz perdido**.

## 5. Riscos

- **Ordem/timing da luz no cliente:** updates aplicados no início do tick seguinte, não no ócio do tick
  anterior. O tick de *broadcast* é o mesmo (§3), mas um outro mod que misture `onLightUpdate` (ou espere a
  task dele rodar no mesmo tick) veria a ordem mudar. Mitigação: a fatia é opt-in e o plugin não a aplica
  com `c2me` carregado.
- **Dois mixins no mesmo ponto:** um mod estilo Starlight que reescreva `ServerChunkCache.onLightUpdate`
  brigaria com o `HEAD cancellable`. O mcopt já se retira do light engine para `scalablelux` no plugin de
  chunk; se aparecer um mod desses, adicionar a mesma linha aqui (1 linha em `C2meMixinPlugin`).
- **Fila sem limite** se o level parar de tickar (pausa/erro) enquanto o light engine trabalha. Cada entrada
  é só um `SectionPos` (objeto pequeno); o volume é o mesmo que o vanilla enfileiraria em
  `mainThreadProcessor`.
- **Nada foi rodado no jogo.** O que está verificado: alvos e assinaturas existem em 26.3
  (`onLightUpdate`, `tick(BooleanSupplier,boolean)`, `chunkHoldersToBroadcast`, `getVisibleChunkIfPresent`,
  `ChunkHolder.sectionLightChanged(LightLayer,int)`), e `:metal:compileJava` passa.

## 6. O que fica de fora (e quanto custa)

| peça do C2ME | tamanho medido | por que fica de fora | esforço p/ absorver |
|---|---|---|---|
| chunk system (flowsched + `rewrites-chunk-system`) | 199 + 61 classes, ~8–10k linhas, scheduler próprio | é outro runtime de geração; reescrever o chunk system vanilla é exatamente o que o brief proíbe. O certo é *usar* o c2me, não reimplementá-lo | meses |
| serialização/IO assíncrona de chunk | ~2k linhas | mexe no caminho de save (risco de perda de dado); o mcopt só tem `saveSkip` | semanas |
| mid-tick chunk tasks | ~100 linhas | simples de escrever, **difícil de provar**: rodar task no meio de `LevelTicks.tick` / `entityTickList.forEach` pode mutar coleção em iteração (o próprio C2ME deixa off por default) | ~1 dia + auditoria de reentrância |
| aquifer com posições pré-calculadas | ~400 linhas, `@Overwrite` de `computeSubstance` + 3 privados | precisa de teste de paridade (mesmo seed, N chunks) antes de ligar; erro = água/ar errado silencioso | 2–3 dias |
| `fillCell` da interpolação de densidade | ~200 linhas, `@Overwrite` | mesmo problema de paridade, em float | 1–2 dias |
| `Beardifier` com arrays / `Block.isShapeFullBlock` TL | 40 + 30 linhas | baixo risco, ganho pequeno; bom candidato para um próximo lote | ~3 h |
| `ensureChunkStatusBeforeCallback` | 40 linhas | usa `@WrapWithCondition` (MixinExtras) e alvo é lambda (`lambda$scheduleFullChunkPromotion$0`); precisa decidir entre pular ou adiar o callback | ~meio dia |
| `fixes-worldgen-threading-issues`, `threading-lighting` | ~50 mixins | só fazem sentido se o worldgen vanilla passar a rodar concorrente; o mcopt não acrescenta paralelismo de worldgen | — |

## 7. Plano de medição A/B — **um número**

**Número: p99 do tempo de tick do servidor integrado (ms).**

Instrumento (já nesta fatia): com `-Dmcopt.absorb.c2me=true -Dmcopt.absorb.c2me.stats=true`, a cada 1200
ticks (1 min) o mod imprime

```text
mcopt-absorb-c2me: <N> light updates applied (<N> main-thread tasks not submitted), <x> per tick;
server tick p50 <a> ms, p99 <b> ms
```

onde `a`/`b` vêm de `MinecraftServer.getTickTimesNanos()` — os últimos 100 ticks (5 s), ordenados e lidos
em p50/p99. `<x> per tick` é o *sanity check*: tem que ser > 0 e subir durante o carregamento, senão a
fatia não está pegando nada.

Protocolo (as duas pernas idênticas, só a flag muda):

1. Mundo/seed fixos, RD 16, simulação 12, voo reto a 192 blocos/s por **2 minutos** a partir de chunks já
   gerados, atravessando terreno novo (é o cenário em que `runDistanceManagerUpdates` por task pesa).
2. 10 s de aquecimento; a rota cobre pelo menos **um** print. Ler o `p99` do print que cai no meio da rota.
3. 3 rodadas por perna; número final = mediana dos 3 p99.
4. Critério: a fatia só fica ligada em perfil se `p99` cair de forma consistente; se ficar dentro da
   variação (o repo documenta ~5–10% entre rodadas, ver [metal4-bench.md](../metal4-bench.md)), a flag não
   entra em perfil e a fatia fica só como opt-in documentado.
