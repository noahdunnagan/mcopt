# badoptimizations (id `badoptimizations`) — absorver os fast paths exatos

**Veredito:** absorvidos **3 fast paths exatos** do BadOptimizations 3.0.1 — debug renderer vazio, toasts
vazios e FOV sem efeito — em `mcopt.metal.absorb.badoptimizations`, atrás de
`-Dmcopt.absorb.badoptimizations=true` (**default OFF**), só no cliente e só quando o mod original **não**
está carregado. O resto do mod (cache de lightmap, cache de renderer de entidade/block entity, tutorial)
fica de fora: inexato ou risco de compatibilidade desproporcional ao ganho. Compile: `:metal:compileJava`
passa; nada foi rodado no Minecraft (regra do lote).

## O que o mod faz

BadOptimizations 3.0.1 (Thosea, ISC, environment `client`, Minecraft `>=26.1`). Não é um renderer: é um
conjunto de **micro-cortes** em caminhos vanilla que já seriam no-op. São 35 arquivos Java, ~1.800 linhas
(fontes Vineflower em `/tmp/absorb-studies/badoptimizations/src`), 16 mixins client e um arquivo de config
com 17 opções (mais a versão). O `BOMixinPlugin` liga cada pacote de mixin pela opção correspondente e desliga features
quando um mod incompatível está presente (`ModIncompatibilities`).

| feature | como o mod faz | exato? | absorvido? |
|---|---|---|---|
| lightmap caching | `@Inject HEAD cancellable` em `LightmapRenderStateExtractor.tick`, com ~15 comparações de entrada (probe de atributos, efeitos, dimensão, gamma, end flash, boss overlay, hooks de outros mods) para decidir se cancela | **não** — o `tick` randomiza `blockLightFlicker` a cada tick (congelar o update congela o flicker) e a comparação não cobre os probes `BLOCK_LIGHT_TINT`, `AMBIENT_LIGHT_COLOR` e `NIGHT_VISION_COLOR`, então há transições de bioma/efeito em que o lightmap fica velho | não |
| sky color caching | opção e hooks existem, mas **não há mixin em 3.0.1** para 26.x; o próprio template diz "no effect in Minecraft 1.21.11+ as the sky color was made data-driven" | — | não (não existe) |
| debug renderer | `@Inject HEAD cancellable` em `DebugRenderer.emitGizmos` quando `renderers.isEmpty()` | sim | **sim**, com correção |
| particle manager | `@Inject HEAD cancellable` em `ParticleEngine.extract` quando `particles.isEmpty()` | sim | não (quase nunca dispara; ver abaixo) |
| toasts | `ModifyExpressionValue` em `hideGui`/`isHidden()` dentro de `ToastManager.extractRenderState`, forçando `true` quando não há toast visível, na fila, som pendente nem now-playing | sim | **sim**, mais exato |
| FOV | `@Inject HEAD cancellable` em `AbstractClientPlayer.getFieldOfViewModifier`; com `fovEffectScale == 0` devolve `0.1` para spyglass em primeira pessoa e `1.0` no resto | sim | **sim** |
| entity renderer caching | `@Overwrite` de `EntityRenderDispatcher.getRenderer` + campo injetado em `EntityType` + hook de reload; `MixinEntity` guarda o `EntityType` | sim, mas mexe no contrato de dispatch | não |
| block entity renderer caching | o mesmo para `BlockEntityRenderDispatcher.getRenderer`/`BlockEntityType` | sim, mesma superfície | não |
| tutorial | `@Inject HEAD cancellable` em `Tutorial.tick` quando `!minecraft.isDemo()` | **não** — o tutorial auto-inicia fora do demo (`Options.tutorialStep = MOVEMENT`) e pode mostrar toast após ~5 s parado; o mod só oferece como opção | não |
| debug HUD / config error | linha do mod no F3 e mensagem de config inválida no chat | não é performance | não |

O plugin de mixin do próprio mod também declara incompatibilidades embutidas para os caches: entity
renderer caching (twilightforest, bedrockskinutility, lazyyyyy), block entity renderer caching (lazyyyyy),
lightmap/sky color (polytone) e FOV (camera_lock_on) — evidência de que os caches de dispatch são frágeis a
outros mods, e por isso ficaram de fora aqui.

## O que o mcopt já cobre

O mcopt não tinha nenhum mixin em `DebugRenderer`, `ToastManager`, `ParticleEngine` nem em
`AbstractClientPlayer.getFieldOfViewModifier` (grep antes desta fatia), mas já cobre as **áreas vizinhas**:

- **Lightmap na GPU:** [LightmapDoubleMixin.java](../../metal/src/main/java/mcopt/metal/mixin/LightmapDoubleMixin.java)
  (`mcopt.metal.lightmapDouble`) faz o double-buffer do lightmap: a escrita de um tick não espera o frame
  anterior que ainda amostra a textura. É sobre **overlap**, não sobre pular o update — o mod original cacheia
  o update inteiro.
- **Light engine:** [alloc/LightMapMixin.java](../../metal/src/main/java/mcopt/metal/mixin/alloc/LightMapMixin.java)
  + [CowLong2ObjectMap.java](../../metal/src/main/java/mcopt/metal/alloc/CowLong2ObjectMap.java)
  (`mcopt.alloc.lightMap`) trocam o clone do mapa de seções por copy-on-write; não interfere no
  `LightmapRenderStateExtractor`.
- **Block entities:** [own/OwnIntBlockEntitiesMixin.java](../../metal/src/main/java/mcopt/metal/mixin/own/OwnIntBlockEntitiesMixin.java)
  (`mcopt.own.int.visible`, ligado no perfil `indie`) só extrai block entities das seções visíveis que têm
  alguma — é a **extração**, não o lookup de renderer do dispatcher.
- **Cortes de trabalho vazio já existentes:** [own/OwnIntListsMixin.java](../../metal/src/main/java/mcopt/metal/mixin/own/OwnIntListsMixin.java)
  (`mcopt.own.int.lists`) pula as listas de desenho vanilla quando os uber buffers estão vazios;
  [own/OwnVignetteMixin.java](../../metal/src/main/java/mcopt/metal/mixin/own/OwnVignetteMixin.java) pula o
  blit da vignette quando o blend é a identidade. É o mesmo padrão de "sair cedo quando o resultado vanilla já
  é no-op" que esta fatia usa.
- **Entidades:** [cpu/EntityBox.java](../../metal/src/main/java/mcopt/metal/cpu/EntityBox.java) +
  [cpu/EntityBoxVanillaMixin.java](../../metal/src/main/java/mcopt/metal/mixin/cpu/EntityBoxVanillaMixin.java)
  reutilizam a caixa do culling; `mcopt.cpu.model` reusa o compile dos modelos. Não há cache de
  `getRenderer`.
- **Atlas/animação:** [AtlasDouble.java](../../metal/src/main/java/mcopt/metal/AtlasDouble.java) e os mixins
  `OwnAnim*`/`OwnAtlasWriteMixin` já cobrem batching/overlap de atlas e animação; o BadOptimizations não tem
  nada nessa área (nem "evitar updates redundantes de textura" que o brief citava).
- **Flags/perfis:** nenhuma flag desta fatia aparece em
  [indie.properties](../../metal/src/main/resources/mcopt/profiles/indie.properties) ou
  [recommended.properties](../../metal/src/main/resources/mcopt/profiles/recommended.properties), então não
  há duplicação de perfil.

## O que foi implementado e por quê

Tudo em `metal/src/main/java/mcopt/metal/absorb/badoptimizations/`, com o config
`mcopt-absorb-badoptimizations.mixins.json` (package `mcopt.metal.absorb.badoptimizations.mixin`, plugin
`mcopt.metal.absorb.badoptimizations.BadOptimizationsMixinPlugin`).

| arquivo | alvo | o que pula |
|---|---|---|
| [DebugRendererMixin.java](../../metal/src/main/java/mcopt/metal/absorb/badoptimizations/mixin/DebugRendererMixin.java) | `DebugRenderer.emitGizmos` | chamada inteira quando não há debug renderer habilitado (o caso normal) |
| [ToastManagerMixin.java](../../metal/src/main/java/mcopt/metal/absorb/badoptimizations/mixin/ToastManagerMixin.java) | `ToastManager.extractRenderState` | chamada inteira quando não há toast visível e o music toast está desligado (default) |
| [AbstractClientPlayerMixin.java](../../metal/src/main/java/mcopt/metal/absorb/badoptimizations/mixin/AbstractClientPlayerMixin.java) | `AbstractClientPlayer.getFieldOfViewModifier` | cálculo de FOV quando `fovEffectScale == 0` |
| [BadOptimizationsMixinPlugin.java](../../metal/src/main/java/mcopt/metal/absorb/badoptimizations/BadOptimizationsMixinPlugin.java) | — | liga os três só com a flag, cliente, e sem o mod original |

**Por que esses três:**

1. **Debug renderer** é o único com trabalho real por frame que é sempre descartado no jogo normal.
   `emitGizmos` chama `Minecraft.getInstance()`, `getConnection().createDebugValueAccess()` (que **aloca**
   um `ClientDebugSubscriber$1` por frame) e itera a lista vazia. O fast path mantém a checagem de versão
   dos debug entries **antes** de sair: um `HEAD cancel` puro (o do mod original) pula o
   `refreshRendererList()` que a própria vanilla faz no método; se a lista está vazia e você habilita um
   renderer no customizador do F3, o original pode nunca refrescar. Aqui a lista é refrescada primeiro e o
   frame só termina se continuar vazia — o F3 continua funcionando.
2. **Toasts** é o mesmo raciocínio sem o campo privado `ToastManager.ToastInstance` (que é privado em 26.3,
   então não dá para espelhar `nowPlayingToast`): a condição usada é exatamente a condição de desenho do
   método — lista visível vazia e opção de music toast desligada (default `NEVER`). Com music toast ligado o
   caminho vanilla roda inteiro. `ToastManager.update()`, que envelhece e promove a fila, não é tocado.
3. **FOV** só age quando o jogador já desligou o efeito de FOV. É a prova pelo bytecode de 26.3: o valor
   devolvido é `lerp(fovEffectScale, 1.0, modifier)`, exceto o `return 0.1` do spyglass em primeira pessoa,
   que acontece **antes** do lerp. Com escala 0 o resultado é 1.0 (ou 0.1 no spyglass), sempre — não há
   pixel diferente. No default (`fovEffectScale = 1`) o mixin não faz nada.

**Não absorvido, e por quê:**

- **Lightmap caching** (o carro-chefe do mod, 137 linhas + 99 de `CacheHooks` + opções): parar o `tick()`
  congela o `blockLightFlicker` (o `tick` vanilla sorteia um delta de luz de bloco a cada tick) e a lista
  de entradas comparadas não inclui `BLOCK_LIGHT_TINT`, `AMBIENT_LIGHT_COLOR` nem `NIGHT_VISION_COLOR`
  (lidos no `extract`), então há biomas/efeitos em que o lightmap fica velho; é uma aproximação visual, não
  um no-op. O mcopt já resolve a espera de GPU do lightmap com `LightmapDoubleMixin`, e o update restante
  custa 20×/s (uma passada 16×16), então o ganho não paga a aproximação.
- **Particle manager:** em 26.3 o mapa `ParticleEngine.particles` **nunca remove** um grupo vazio (o
  `tick` só faz `forEach`; não há `remove`), então `particles.isEmpty()` só é verdade antes da primeira
  partícula existir na vida do nível. O corte do mod original é exato mas efetivamente morto depois disso;
  não vale um mixin.
- **Cache de renderer de entidade/block entity:** ~6 classes (overwrite do `getRenderer` + campo nos
  `Type` + reload hook) para economizar um `HashMap.get` por entidade/block entity por frame, mexendo no
  contrato que mods de renderer usam; o próprio mod declara incompatibilidades com três mods conhecidos.
  Ganho de nanossegundos contra superfície de compatibilidade real.
- **Tutorial:** pular o `tick` com `!isDemo()` muda comportamento fora do demo (o tutorial vanilla
  auto-inicia e pode mostrar os toasts de movimento/olhar). O mod vende isso como opção; não é um no-op.
- **Sky color caching / sky angle caching:** não existem mais em 26.3 (data-driven, sem mixin em 3.0.1).
- **F3 text e mensagem de config:** cosmético, não performance.

## Como ligar

Só existe comportamento com a flag; sem ela o jogo é byte-for-byte o de antes (o plugin devolve `false` para
todos os mixins):

```bash
# linha de comando
-Dmcopt.absorb.badoptimizations=true
# ou em <game dir>/config/mcopt.properties (o Profile aplica antes de qualquer flag ser lida)
mcopt.absorb.badoptimizations=true
```

Condições do plugin: lado **cliente** (`EnvType.CLIENT`) e `FabricLoader.isModLoaded("badoptimizations")`
falso — com o mod original carregado os mixins dele já fazem o mesmo e dois donos da mesma injeção não cabem.
O FOV ainda é pulado quando `camera_lock_on` está carregado (a mesma incompatibilidade que o mod declara).

O JSON `mcopt-absorb-badoptimizations.mixins.json` ainda **não está** no `fabric.mod.json` deste checkout; o
pai registra com `python3 tools/wire_absorb.py`. Antes disso a flag não tem efeito. Compile de verificação:

```bash
JAVA_HOME=/opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home ./gradlew :metal:compileJava --console=plain -q
```

## Riscos e o que fica de fora

- **O que mais merece teste manual:** com a flag ligada, abrir o customizador do F3 (F3 + F3) e habilitar
  um debug renderer (chunk borders, por exemplo) **no meio do jogo** — ele precisa aparecer no frame
  seguinte, com a lista vazia. Esse é o único caminho lógico não trivial desta fatia (o refresh de versão
  antes do cancel); um `HEAD cancel` puro falharia exatamente aí.
- **Toasts:** completar uma receita/avanço com a flag ligada e ver o toast normal (o fast path só sai com a
  lista visível vazia); com music toast ligado o caminho é o vanilla inteiro.
- **FOV:** com FOV Effects = 0%, entrar em primeira pessoa com spyglass (deve fechar em 0.1) e com
  sprint/fly/arco (deve ficar em 1.0); a câmera não pode mudar de comportamento.
- **`defaultRequire: 0`** significa que, se um alvo mudar de nome/assinatura num update do Minecraft, a
  injeção **some em silêncio** — a flag loga "on" mesmo sem efeito. Guarda: revisar os alvos com
  `javap -p` a cada bump de versão (os alvos e descritores estão na tabela acima) e rodar o A/B abaixo.
- **Fora de escopo:** cache de lightmap, cache de dispatch de renderers, partículas, tutorial, F3 text,
  mensagem de config — os tamanhos e os motivos estão na seção anterior.
- **Licença:** ISC, compatível; o código aqui é reescrito para a API de 26.3 (não é cópia do mixin).

## Medição A/B (um número)

**Número: CPU do render thread por frame, p50 em µs (`cpuUs` do `framelog.csv`).** É a métrica que
corresponde ao que esta fatia remove (chamadas/alocações no render thread); fps p50 fica como guarda de
não-regressão.

- Instância `bench/mcopt` (a mesma de [../metal4-bench.md](../metal4-bench.md)): mundo
  `bench/world-pristine`, câmera parada em `-24,80,61` (look `0,10`), noon, RD16, 1920×899, VSync off,
  `-Dmcopt.own.int.frameLog=true` (gera `framelog.csv` com `cpuUs`/`wallUs`), F3 fechado, sem toast na
  tela, `fovEffectScale` no default (o caminho de FOV fica inerte nesta rodada).
- **A** = flag off; **B** = flag on. 8 s de aquecimento + 20 s medidos por rodada, 3 pares alternando
  A/B/A/B/A/B (mesma câmera e semente de mundo entre os pares); uma segunda série curta com
  `fovEffectScale=0` para o caminho de FOV.
- Critério: **B < A em `cpuUs` p50 por ≥ 1 µs** em pelo menos 2 dos 3 pares ⇒ candidato a perfil; caso
  contrário fica **OFF** (é o esperado: os três cortes são sub-microssegundo por frame). Em qualquer caso
  **fps p50 B não pode cair mais de 1%** em relação a A — esse é o veto.
- Para provar que os caminhos realmente disparam (não só que não doem), um `jfr` de 30 s com
  `jdk.ExecutionSample` e período de 1 ms: em A `DebugRenderer.emitGizmos`/`ToastManager.extractRenderState`
  aparecem (poucas amostras), em B não; esse é o check estrutural, não o número do A/B.
