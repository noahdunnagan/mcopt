# ImmediatelyFast absorvido — batching de immediate mode

**Mod original:** `immediatelyfast` 1.17.1+26.3 (RaphiMC, LGPL-3.0-or-later), cliente Fabric 26.3.x.
**Fonte decompilada:** `/tmp/absorb-studies/immediatelyfast/src` (Vineflower; jar em `/tmp/absorb-studies/immediatelyfast/jar`).
**Neste fork:** feature `mcopt.absorb.immediatelyfast`, atrás de `-Dmcopt.absorb.immediatelyfast=true`, **default OFF**,
só no cliente e nunca junto do mod original.

## 1. O que o mod faz

O ImmediatelyFast existe para reduzir o custo de *immediate mode* (entidades, block entities, partículas, texto, GUI/HUD),
agrupando draws e uploads. Em 26.3 isso virou as features do fonte:

| feature | o que faz |
|---|---|
| `enhanced_batching` | grupos do feature renderer passam a poder reordenar e o `ScissorState` ganha igualdade por valor (2 mixins) |
| `batch_animated_item_updates` | atlas separado para itens animados da GUI (`AnimatedItemAtlas` + mixin no `GuiRenderer`) |
| `avoid_redundant_framebuffer_switching` | não desfaz o bind do framebuffer 0 no fim de cada `submitRenderPass`; desfaz antes do present (backend OpenGL) |
| `fix_slow_buffer_upload_on_apple_gpu` | `bufferData` em vez de `bufferSubData` quando a escrita cobre o buffer inteiro (OpenGL/Apple) |
| `fast_text_lookup` | cacheia `getVertexBuilder` por `RenderType` no `GlyphRenderer` (texto do mundo) |
| `skip_text_translucency_sorting` | tira `sortOnUpload` dos `RenderTypes` de texto |
| `font_atlas_resizing` | aumenta/dimensiona o atlas de fonte |
| `map_atlas_generation` | junta os mapas num atlas só, em vez de uma textura por mapa |
| `sign_text_buffering` | bufferiza texto de placa (experimental, off por default) |
| `print_additional_error_information`, `resource_pack_conflict_handling` | debug/diagnóstico, não performance |

26.3 trocou o antigo immediate-mode buffer por `StagedVertexBuffer` + feature renderers, e a GUI ganhou o `GuiRenderer`
com batching próprio: o que sobra especificamente de **GUI** no mod é o atlas de itens animados. O resto é o caminho de
feature renderer (mundo) e correções de backend.

## 2. O que o mcopt já cobre (e não foi duplicado)

| feature do ImmediatelyFast | equivalente no mcopt | decisão |
|---|---|---|
| `avoid_redundant_framebuffer_switching` | `MetalEncoder` funde passes com os mesmos attachments num único encoder nativo (`Native.renderBegin` devolve `continued`; o trace imprime "pass (merged)"), e `-Dmcopt.metal.lazyClears` adia clears — equivalente Metal, mais forte que só evitar o bind | N/A no Metal (o mixin do mod é do backend GL, `com.mojang.renderpearl.backend.opengl.GlCommandEncoder`) |
| `fix_slow_buffer_upload_on_apple_gpu` | uploads do mcopt passam por `MetalTransientMemory`/`MetalBuffer` (memcpy em buffer mapeado; não existe `DirectStateAccess`) | N/A no Metal |
| batching de GUI/HUD | vanilla 26.3 já funde elementos consecutivos da GUI num `Draw` (`GuiRenderer.addElementToMesh`: mesmo `RenderPipeline` + `ScreenRectangle` igual + `TextureSetup.equals`); o único corte de draw de HUD do mcopt é `OwnVignette`/`OwnVignetteMixin` (blit preto exato) | nada a absorver; não duplicar |
| atlas/animação | `AnimCopy`, `AnimOnePass`, `AtlasDouble`, `ResidentAnim` já cobrem o caminho de atlas animado do mcopt; `font_atlas_resizing`/`map_atlas_generation` são outros atlases | fora da fatia (ver §6) |
| batching de immediate mode (entidades, block entities, itens, texto do mundo) | **não havia nada** | fatia absorvida (§3) |

## 3. O que foi implementado e por quê

O alvo é a feature `enhanced_batching` do mod, que conserta um bug do vanilla:

1. `RenderType.prepare()` tira um *snapshot* do scissor com `new ScissorState(RenderSystem.getScissorStateForRenderTypeDraws())`.
2. `PreparedRenderType` é um record que inclui esse snapshot; o `equals` do record delega para `ScissorState.equals`.
3. `ScissorState` não sobrescreve `equals`/`hashCode` (só identidade). Logo, dois `prepare()` do mesmo `RenderType` **nunca**
   comparam iguais, e `RenderTypeFeatureRenderer$Group.getOrAddDraw` sempre erra o
   `drawRenderTypes.indexOf(prepared)` — o merge que o próprio vanilla tenta fazer nunca acontece.
4. O resto do record compara bem: `RenderPipeline` e `OitPipelineSet` são as mesmas instâncias, o transform dinâmico é
   deduplicado por conteúdo pelo `DynamicGpuDataStorageMapped.writeData` (mesma matriz de model view durante o frame), e as
   texturas são views/samplers cacheados pelo `AbstractTexture`/`SamplerCache`. Só o scissor quebrava a igualdade.

Além da igualdade, o vanilla passa `canReorder = !strictlyOrdered` em `prepareGroup`, então a fase translúcida (ordenada)
fica de fora do merge; o mod original força todos os grupos. Forçamos também, como o original.

Por que isso rende: a fase opaca (`SimpleFeatureRenderPhase`) separa os submits por feature type e embaralha a ordem de
propósito (`maybeShuffle`) — sem a deduplicação, cada alternância de `RenderType` na ordem embaralhada cria um `Draw` novo.
Com o scissor comparando por valor, todos os submits do mesmo tipo preparado caem no mesmo draw. A fase translúcida ordena
por distância e mantém `strictlyOrdered = true`; o segundo mixin é o que permite o merge dentro desses grupos.

Arquivos criados (todos novos, nada existente foi tocado):

- `metal/src/main/resources/mcopt-absorb-immediatelyfast.mixins.json` — config cliente, package
  `mcopt.metal.absorb.immediatelyfast.mixin`, plugin, `defaultRequire: 0`.
- [ImmediatelyFastMixinPlugin.java](../../metal/src/main/java/mcopt/metal/absorb/immediatelyfast/ImmediatelyFastMixinPlugin.java) —
  aplica só com a property ligada **e** `FabricLoader.isModLoaded("immediatelyfast") == false`; lê a property ele mesmo
  (nada do pacote carrega antes do jogo) e chama `Profile.apply()` como os outros plugins do mcopt.
- [RenderTypeGroupMixin.java](../../metal/src/main/java/mcopt/metal/absorb/immediatelyfast/mixin/RenderTypeGroupMixin.java) —
  `@ModifyVariable` no `<init>` de `RenderTypeFeatureRenderer$Group` para forçar `canReorder = true` (nome do parâmetro
  verificado no jar 26.3: `(StagedVertexBuffer, boolean canReorder)`).
- [ScissorStateMixin.java](../../metal/src/main/java/mcopt/metal/absorb/immediatelyfast/mixin/ScissorStateMixin.java) —
  `equals`/`hashCode` por valor nos 5 campos (`enabled, x, y, width, height`), comparando o outro objeto pelos getters
  públicos. Só é consultado dentro de `PreparedRenderType` (comparação em lista, não em `HashMap`).

Alcance: todo feature renderer que herda de `RenderTypeFeatureRenderer` em 26.3 — `ModelFeatureRenderer` (entidades),
`BlockModelFeatureRenderer`, `ItemFeatureRenderer`, `TextFeatureRenderer` (texto de mundo), `FlameFeatureRenderer`,
`LeashFeatureRenderer`, `MovingBlockFeatureRenderer`, `ShadowFeatureRenderer`, `ShapeOutlineFeatureRenderer`,
`GizmoFeatureRenderer`, `CustomFeatureRenderer`. Partículas (`QuadParticleFeatureRenderer`) têm batching próprio e **não**
passam por esse `Group`. A GUI também não passa: os elementos de GUI viram draws no `GuiRenderer`, então esta fatia não muda
draws de GUI (ver §2).

Ganho esperado, em draws: o número de draws de um grupo deixa de crescer com o número de *alternâncias* de `RenderType` e
passa a crescer com o número de *tipos preparados distintos*. Exemplo: 64 mobs iguais cujas camadas alternam dois render
types (corpo + armadura/glint) → vanilla emite ~2 draws por mob (128 no grupo); com o merge, 2 draws. Se não há alternância
(só corpo), o vanilla já funde e o ganho é 0.

## 4. Como ligar

- `-Dmcopt.absorb.immediatelyfast=true` na JVM, **ou** `mcopt.absorb.immediatelyfast=true` em `config/mcopt.properties`
  (o `Profile` aplica; linha de comando vence config, que vence profile).
- Default OFF: sem a property, nem os mixins nem o plugin mudam bytecode (o `shouldApplyMixin` devolve false).
- Com o mod `immediatelyfast` carregado, os mixins não aplicam (o plugin checa; o mod faz as mesmas duas edições).
- Só cliente: a config de mixin lista os mixins em `"client"` e o `fabric.mod.json` do mcopt declara `environment: client`.
- Falta **registrar** `mcopt-absorb-immediatelyfast.mixins.json` na lista `"mixins"` do `fabric.mod.json` (fora do escopo
  desta fatia; feito pelo lead).
- Confirmação no log: `mcopt-absorb immediatelyfast: enhanced batching on (value-equal scissor snapshots, reorderable
  feature-renderer groups)`.

## 5. Riscos

- **Ordem de translúcidos:** forçar `canReorder` em grupos que o vanilla marcou como estritamente ordenados pode mudar a
  ordem de blend de translúcidos sobrepostos (é o default do mod original). Aqui é opt-in; se aparecer artefato, desligar a
  property basta.
- **`equals` em classe mutável:** `ScissorState` é mutável, mas no caminho quente só é comparado dentro de
  `PreparedRenderType` (equals de record em lista); o snapshot não é mutado depois de criado. `hashCode` é consistente com
  `equals`. Os únicos usuários de `ScissorState` no jar 26.3 são `RenderType`, `PreparedRenderType`, `RenderSystem` e o
  backend GL, que não dependem de identidade.
- **Sem teste de runtime:** por regra do time o jogo não foi executado. Alvos validados com `javap` no jar 26.3
  (construtor do `Group` com LVT `canReorder`; campos privados do `ScissorState`) e o módulo compila
  (`./gradlew :metal:compileJava`, BUILD SUCCESSFUL). O bug também foi provado sem o jogo: duas instâncias de
  `ScissorState` com os mesmos cinco campos dão `a.equals(b) == false` no jar 26.3 (javac/java standalone contra o jar do
  loom).
- **Compatibilidade:** se outro mod mexer nos mesmos pontos, o efeito é o do ImmediatelyFast original (forçar true + igualdade
  por valor); não há `@Overwrite` nem acesso a campo de mod.

## 6. O que fica de fora (e tamanho)

| feature | tamanho no mod | por que ficou de fora |
|---|---|---|
| `batch_animated_item_updates` | `AnimatedItemAtlas` 55 linhas + mixin do `GuiRenderer` ~95 + interface | precisa de access widener para campos privados (`GuiItemAtlas.allocator/texture/depthTexture`, `DynamicAtlasAllocator.usedSlotByKey`, `Slot.fresh`), e o mcopt não tem access widener (não podemos tocar `fabric.mod.json`); além disso só age com ≥3 itens animados na tela. No vanilla cada item animado tem o slot liberado e limpo por frame; o mod põe esses itens num atlas pequeno, limpa o atlas inteiro uma vez por frame e deixa o atlas grande com os itens estáticos |
| `map_atlas_generation` | `MapAtlas` 72 + 4 mixins + 2 interfaces (~250 linhas) | ganho só com muitos mapas na tela; fatia própria |
| `font_atlas_resizing` | 1 mixin | muda memória do atlas de fonte, não draws |
| `skip_text_translucency_sorting` | 1 redirect em lambdas estáticas de `RenderTypes` | economia de CPU no sort de texto; alvo frágil (nomes de lambda) e risco de artefato em texto translúcido |
| `fast_text_lookup` | 1 mixin pequeno | CPU por glifo; cabe numa fatia de texto junto com `skip_text_translucency_sorting` |
| `sign_text_buffering` | `SignTextCache` 52 + `SignAtlasRenderTarget` 151 + 2 mixins + 1 interface | experimental e off no próprio mod |
| `avoid_redundant_framebuffer_switching`, `fix_slow_buffer_upload_on_apple_gpu` | 2 mixins + 2 mixins | backend OpenGL; o mcopt no Metal já cobre o primeiro e não tem o segundo caminho (§2) |
| `print_additional_error_information`, `resource_pack_conflict_handling` | 1 mixin; 2 arquivos + 1 mixin | diagnóstico/compatibilidade, sem ganho de frame |

## 7. Plano de medição A/B (um número)

**Número único: draws/frame do grupo de entidades, medido pelo `-Dmcopt.metal.gpuCount=true`.**

- Instância de bench do aluminium, mundo `bench/world-pristine`, câmera parada, noon, VSync off, 8 s de aquecimento +
  20 s medidos.
- Cena de estresse: 64 mobs iguais no campo de visão, com dois render types intercalados por mob (armadura ou glint), sem
  HUD extra. É a cena em que o merge tem o que fundir.
- Duas rodadas na mesma instância, mudando só `-Dmcopt.absorb.immediatelyfast=true` (o resto da linha de comando igual).
- `-Dmcopt.metal.gpuCount` grava `gpucount.jsonl` com draws por encoder/pipeline; somar os draws por frame e filtrar os
  pipelines do `ModelFeatureRenderer`.
- **Esperado: ~128 draws/frame (2 por mob) com OFF → 2 com ON, ou seja −126 draws/frame** no grupo de entidades (≈64× menos
  draws nesse grupo). Se a cena tiver só um render type por mob, o esperado é 0 e a property deve ficar OFF.
- Encode correspondente: o bench Metal mede ~0,28 µs por draw (~0,02 ms / 72 draws), então −126 draws ≈ **−0,035 ms de
  encode por frame** nessa cena de estresse (o encode não é o gargalo do jogo base; é a gordura que a cena densa cria).
- Limite honesto: o bench padrão do [docs/metal4-bench.md](../metal4-bench.md) tem 72 draws/frame e ~0,02 ms de encode num
  frame de 1,5 ms limitado pela GPU do terreno — lá esta fatia não mexe no fps. Ela vale em cena densa de entidades/texto,
  onde o número de draws do feature renderer é o que cresce; meça nessa cena, não na base.
