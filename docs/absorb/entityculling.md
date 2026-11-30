# Absorção: EntityCulling (oclusão de entidades e block entities)

Moda absorvida: **EntityCulling** de tr7zw (`entityculling`), decompilado em `/tmp/absorb-studies/entityculling/src`.
Escopo desta fatia: pular a *extração* (e portanto o desenho) de entidades e block entities que só podem estar atrás de terreno
sólido, olhando a caixa que cada um desenha, não a seção de 16 blocos em que ele está.

## 1. O que o mod original faz

- Uma thread própria (`CullTask`) percorre entidades e block entities e faz *raycast* contra a opacidade do terreno com a
  biblioteca `versionless/occlusionculling` (bitmap de opacos por seção de chunk, `LevelChunkSectionMixin`/`ChunkSectionAccess`).
  O resultado é guardado no objeto (`Cullable.isCulled`), portanto defasado em relação ao frame.
- `WorldRendererMixin`/entidades: entidade marcada como ocluída não é renderizada; `BlockEntityRenderDispatcherMixin` devolve
  `null` em `tryExtractRenderState` quando a caixa do block entity não passa no frustum (`blockEntityFrustumCulling`) ou está
  marcada como ocluída.
- Extras: whitelists por tipo, *tick culling* (entidade fora da tela nem ticka), entradas no F3 (`DebugScreenEntries`),
  tela de config/ModMenu, contadores (`renderedEntities`, `skippedBlockEntities`, ...).

## 2. O que o mcopt já cobre

- `metal/src/main/java/mcopt/metal/cpu/EntityBox.java` (+ `mixin/cpu/EntityBoxVanillaMixin.java`, `EntityRendererBoxInvoker.java`):
  reaproveita a caixa de culling que o Sodium calcula, para o teste de frustum do vanilla não calcular duas vezes. É deduplicação
  de cálculo, **não** é oclusão.
- `metal/src/main/java/mcopt/metal/own/OwnVisible.java` + `mixin/own/OwnIntVisibleMixin.java`: carimba por geração as seções que o
  vanilla põe na lista visível (`SectionOcclusionGraph.addSectionsInFrustum`), usado pelo renderer próprio para o fast-path das
  block entities internas (`OwnIntBlockEntitiesMixin`). É a mesma infra de "seção visível" que o vanilla usa; não filtra
  entidade nem block entity por caixa.
- `metal/src/main/java/mcopt/metal/chunk/VisSweep.java` e `own/OwnVisGraph.java`: visibilidade *dentro* da seção (faces que se
  veem), para o mesher. Não serve para caixas em coordenadas de mundo.
- `MetalTerrain`/`MetalOccPick`: oclusão no lado GPU (split com depth reload e hi-Z). Não dá para consultar da CPU sem readback
  assíncrono, então não foi usada.
- O **próprio vanilla 26.3** já faz a maior parte do que o mod fazia em entidades: `LevelExtractor.extractVisibleEntities` chama
  `LevelExtractor.isEntityVisible` → `EntityRenderDispatcher.shouldRender` (frustum) **e**
  `LevelRenderer.isSectionCompiledAndVisible(BlockPos, long)` (a seção do block position da entidade está na lista visível do
  `SectionOcclusionGraph`). Block entities: `LevelExtractor.extractVisibleBlockEntities` só percorre
  `LevelRenderer.visibleSections()`; `BlockEntityRenderDispatcher.tryExtractRenderState` não testa frustum nem oclusão da caixa
  do BE (só `shouldRenderOffScreen` e `BlockEntityRenderer.shouldRender(be, cameraPos)`).

## 3. O que foi implementado e por quê

O que sobra, e é onde esta fatia atua: **dentro de uma seção visível** ninguém olha. Um baú atrás da parede da mesma seção, uma
vaca atrás do canto mais próximo, ainda ganham render state todo frame. O grosso do ganho é em block entity (o vanilla não tem
nenhum teste por caixa ali); em entidade o residual é menor porque o teste de seção do vanilla já pega o caso "atrás do morro".
A pergunta feita por caixa:

> todos os nove pontos amostrados da caixa (centro primeiro, depois os oito cantos) só podem ser vistos atravessando um bloco que
> `BlockState.isSolidRender()` diz desenhar como cubo opaco cheio?

Vidro, água, folhas, cerca e slab não são occluders, então nada é culled através deles.

Arquivos (todos novos, só dentro do escopo):

| arquivo | papel |
|---|---|
| `absorb/entityculling/EntityCulling.java` | flags, frustum do frame, contadores, orçamento, regras de exclusão |
| `absorb/entityculling/VoxelRay.java` | caminhada de Amanatides-Woo na grade de blocos, 9 amostras, células isentas, auto-teste `main` |
| `absorb/entityculling/EntityCullingMixinPlugin.java` | aplica só com a property ligada, só cliente, só sem o mod `entityculling` |
| `absorb/entityculling/mixin/LevelExtractorMixin.java` | início/fim do frame e o `Frustum` do frame (o da própria `Camera`) |
| `absorb/entityculling/mixin/BlockEntityExtractMixin.java` | `HEAD` de `tryExtractRenderState`, devolve `null` (o único caller já trata) |
| `absorb/entityculling/mixin/EntityRendererCullMixin.java` | `RETURN` de `EntityRenderer.shouldRender`: só transforma `true` em `false` |

Decisões:

- **Sem thread e sem defasagem**: o teste é síncrono, na extração, com o frustum *deste* frame. Ele é tomado de
  `Camera.getCullFrustum()` no início de `LevelExtractor.extract` (é o mesmo objeto que o vanilla lê alguns bytecodes depois),
  e **não** de `LevelExtractor.applyFrustum`, que só roda nos frames em que a câmera virou ou o grafo pediu update — usá-lo
  deixaria o culling parado com a câmera imóvel, que é justamente quando se mede. O frustum só é aceito quando a posição de câmera
  dele bate com `Camera.position()`; se não bater (frustum ainda não preparado), nada é culled naquele frame. Não há estado por
  entidade a invalidar, nem resultado velho a descartar.
- **Custo limitado**: centro primeiro ⇒ caixa visível (a resposta comum) gasta 1 raio; orçamento de leituras de bloco por frame
  (`mcopt.absorb.entityculling.budget`, 32768) e, quando estoura, **desenha** (fail open). Nada alocado por entidade: um único
  `Occluder` lambda e um `BlockPos.MutableBlockPos` estáticos.
- **Regras de segurança**: block entities do conjunto global do vanilla (`isGloballyRendered`: beacon, end portal, structure void)
  nunca são culled; a entidade da câmera, entidades brilhando (`shouldEntityAppearGlowing`, contorno desenhado através de parede),
  entidades presas por coleira (`Leashable`) e qualquer coisa a menos de 4 blocos do olho também não.
- **Caixa do block entity**: a `VoxelShape` do bloco quando ela passa da célula, senão a própria célula; cresce `beSlack` (0.5)
  antes do teste de oclusão e `1 + beSlack` antes do teste de frustum, para modelos que passam do bloco (estandarte, sino).

## 4. Como ligar

```properties
# config/mcopt.properties (o Profile aplica qualquer chave mcopt.*), ou -D no launcher
mcopt.absorb.entityculling=true
# alterna por frame entre cull/nao-cull e imprime os dois braços (para A/B no mesmo run)
#mcopt.absorb.entityculling=ab
# orçamento de leituras de bloco por frame (default 32768)
#mcopt.absorb.entityculling.budget=32768
# folga da caixa do block entity, em blocos (default 0.5)
#mcopt.absorb.entityculling.beSlack=0.5
```

Default **desligado**: sem a property o plugin não aplica nenhum dos três mixins e o jogo é byte a byte o mesmo.
O JSON de mixin é `metal/src/main/resources/mcopt-absorb-entityculling.mixins.json` e **precisa ser registrado no
`fabric.mod.json`** (fora do meu escopo de escrita).

## 5. Riscos e o que fica de fora

Riscos:

- **Popping**: nove pontos não são um teste exato de caixa. Um vão visível entre dois pontos amostrados pode fazer o objeto
  desaparecer por um frame. Para reduzir: aumentar `beSlack`, ou baixar o orçamento (menos caixas testadas por frame).
- **Modelo maior que a caixa**: block entity cujo modelo passa do bloco (estandarte/sino) depende de `beSlack`. Se aparecer
  pop, é o primeiro knob.
- **Custo**: `getShape` por block entity e até 9 DDA por caixa. O orçamento corta o pior caso, mas o número de `us/frame` impresso
  é a evidência de que o teste se paga.
- **Só a camada de extração**: culling aqui não economiza *tick* nem animação de entidade, só render state + submissão + draw.

Fora (e o tamanho aproximado):

- Raycast assíncrono com bitmap de opacidade por seção e cache por entidade: é o núcleo do mod original (~600 linhas em
  `versionless/occlusionculling` + `CullTask`); trocado aqui pelo teste síncrono com orçamento, que é 20× menor e não tem
  resultado defasado.
- Whitelists por tipo de entidade/BE e tela de config/ModMenu (~200 linhas + config).
- *Tick culling* (entidade fora da tela não ticka): mexe no tick, não no render, e o risco de quebrar IA/redstone é grande.
- Entradas próprias no F3: os contadores vão para o stdout no estilo do mcopt (linha a cada 5 s), não para o HUD.
- Consulta à pirâmide de depth do renderer próprio (precisaria de readback GPU assíncrono; hoje é só GPU).

## 6. Medição A/B (UM número)

**Número: block entity render states por frame** — `LevelRenderState.blockEntityRenderStates.size()` no fim da extração, que é
exatamente o que o culling remove.

1. Rodar com `-Dmcopt.absorb.entityculling=ab` e ficar parado 30 s num ponto fixo com muitas block entities parcialmente
   escondidas (fileira de baús/hoppers atrás de uma parede, dentro da mesma seção) e algumas entidades atrás de quina.
2. A linha de 5 s imprime os dois braços do **mesmo run**:
   `block entity render states/frame off X on Y (%)`, mais `us/frame` do teste, `block reads/frame` e a taxa de cull.
3. Critério: a mudança entra no perfil quando **Y < X** de forma consistente e o `us/frame` do teste for menor que a diferença
   de trabalho de extração que ele economiza (comparar o FPS do mesmo ponto com `=true` e `=false`).

O teste unitário da caminhada roda sem Minecraft:
```
java -cp metal/build/classes/java/main mcopt.metal.absorb.entityculling.VoxelRay
```
(8 casos: parede culla, buraco no raio central não culla, células do olho e do alvo isentas, orçamento estourado devolve
`STARVED` = desenha.)
