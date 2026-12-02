# Absorção: Distant Horizons (`distanthorizons`)

Status: fatia implementada (fade-in de seção no hand-off), atrás de `-Dmcopt.absorb.distanthorizons=true` (padrão OFF).
O resto do DH fica documentado no fim com tamanho estimado.

## 1. O que o mod faz

Distant Horizons é um mod de *far terrain* (LOD do mundo fora do render distance real), e a maior parte
do que ele faz o mcopt já refez por dentro com backend Metal nativo. Lendo a fonte decompilada
(`/tmp/absorb-studies/distanthorizons/src`), o DH é:

- **Geração de LOD sem carregar chunk do servidor**: o próprio pipeline (`core/generation`) roda o worldgen
  para colunas que nunca foram visitadas; guarda o resultado por mundo/dimensão num **banco SQLite** próprio
  (`core/sql`, `dh_sqlite` embutido, `core/sql/dto`, compressão LZ4/XZ embutida em `libraries/`).
- **Quadtree de seções** (`core/render/QuadTree`, `DhSectionPos`) com queda de qualidade por distância
  (`Config.Client.Advanced.Graphics.Quality`: `horizontalQuality`, `maxHorizontalResolution`,
  `verticalQuality`, `lodChunkRenderDistanceRadius`, e `increaseQualityWhenZoomedIn` para luneta/zoom).
- **Render próprio dos LODs** (`core/render/renderer/LodRenderer`) sobre o Blaze3D/renderpearl do jogo,
  com **fog próprio** (`FogRenderParamFactory` + `Config...Fog`: cor, `farFogStart/End/Min/Max`,
  falloff, **height fog** com 9 modos de mistura), **SSAO**, **anti-aliasing** e **textura de ruído** para
  fingir detalhe nos LODs.
- **Objetos distantes além do terreno** (`GenericRendering`): **feixes de beacon** (`BeaconRenderHandler`,
  posições/cores colhidas durante a geração e salvas no banco, `beaconRenderHeight`, largura maior no
  extremo — `expandDistantBeacons`) e **nuvens distantes** (`CloudRenderHandler`, 1 ou 3 camadas,
  por dimensão). É o `MixinChunkSectionsToRender`/`MixinLevelRenderer` que injetam esses passes.
- **Culling por GPU/CPU** (`Config...Culling`: `overdrawPrevention`, `enableCaveCulling`,
  `ignoredRenderBlockCsv`, `waterSurfaceBlockReplacementCsv`) e **curvatura da terra** (`earthCurveRatio`).
- **Multiplayer**: o servidor pode mandar os LODs prontos para o cliente (`core/multiplayer`, `core/network`).
- **Ajustes no vanilla** (`overrideVanillaGraphicsSettings`, padrão ligado): desliga nuvens do vanilla e
  **desliga o fade-in de seção** — `LodRenderer.java:97` → `MinecraftClientWrapper.disableVanillaChunkFadeIn()`
  → `MINECRAFT.options.chunkSectionFadeInTime().set(0.0)`.
- Fog do vanilla opcional (`enableVanillaFog`, padrão falso), mixins client em `FogRenderer`,
  `LevelRenderer`, `ClientLevel`, `ClientPacketListener`, `LightTexture`, `GameRenderer`, `OptionsScreen`.

## 2. O que o mcopt já cobre

Praticamente toda a função:

| Função do DH | No mcopt |
|---|---|
| Geração de mundo sem carregar chunk | `lod/LodNoise.java` (density router do jogo, interpolado), `lod/GenServerNoise.java`, `lod/LodField.java` (tiles, jobs, `verify`), `lod/LodChunks.java` (reescreve com o chunk real), `lod/LodForest.java`/`LodTrees`/`LodPalette`/`LodColors` (árvores, plantas, materiais) |
| Banco/armazenamento por mundo | `LodField.save/load` — cache por mundo em `mcopt-lod` (`-Dmcopt.lod.cacheDir`), sem SQLite |
| Quadtree/queda de qualidade | `lod/LodClip.java` (clipmap de N níveis, `switchDist`), `LodConfig.N`, `crownLevels`, `treeLevels`, `fineLevels`/`fineDensity` |
| Malha/render dos LODs | `lod/LodMesh.java` (mesh por tile + cull + arena), `lod/LodPk.java` (listas posicionais, bandas), `LodNative` + `mclod.m`/`lodmesh.c`/`lodnoise.c`/`columns.metal` |
| Fog/câmera | `Lod.adjustFog`, `mixin/lod/LodFogMixin.java`, `LodCameraMixin`, `LodConfig.FOG_START/HAZE` |
| Seams/hand-off | `Lod.updateMask*` (`HANDOFF_DRAWN`, `handoffFrames`, `handoffPush`, `handoffUnseen`, `chunkHold`), `own/OwnSeam.java` (máscara vinda do nosso near terrain), `lod/LodSeam.java` (sonda de flashes/pops/furos), `LodTaa`/`LodTaaTile` |
| Presets/tiers | `lod/LodConfig.SMALL` (preset medido para GPU pequena), `Profile` (`profiles/*.properties`, tier por cores de GPU/RAM) |
| Rodar junto do DH no Metal | `compat/DistantHorizons.java` + `mixin/compat/DhRenderApiMixin` (faz o DH escolher o renderer Blaze3D em vez de OpenGL) |

Lacunas reais (não reimplementadas): nuvens distantes, feixes de beacon fora do render distance, SSAO/AA
do terreno distante, qualidade por zoom, curvatura da terra, multiplayer. Tamanhos na seção 5.

## 3. O que foi implementado e por quê

**O fade-in de seção do vanilla no hand-off** — o único item do DH que é *barato, verificável e que faltava em
todas as configurações*.

O hand-off do mcopt solta o chunk quando a seção de superfície é **listada** por dois frames
(`Lod.HANDOFF_FRAMES`), ou seja, no frame em que ela **começa** a ser desenhada. O vanilla desenha essa seção
partindo da **cor do fog** e chegando na cor real ao longo de `chunkSectionFadeInTime` (0,75 s por padrão: slider 0 a 2 s).
Nesse meio segundo o terreno distante que mostrava o chão ali já foi mascarado (`Lod.updateMask`), então o que
aparece na faixa de hand-off é um trecho **pálido, cor de fog** — exatamente o que a sonda mede em
`seam.metal`: `S_FOG 28 // terrain nearer than the hand-off zone's end drawn in the fog's own color (a section
fading in)` (colunas `fogPx` e `fogHandoffPx` de `frames.csv`).

O DH trata isso desligando o fade do vanilla (`disableVanillaChunkFadeIn`). O mcopt só tinha a cura atrás de
**três** flags ao mesmo tempo (`-Dmcopt.own=true` + `-Dmcopt.own.int.seam=true` + `-Dmcopt.lod.fade=instant`,
`OwnSeam.ON`/`FADE_INSTANT`/`OwnSeam.fadeMs`), nenhuma delas ligada por padrão, e **nada** no caminho do
renderer vanilla. Com o preset `indie` (padrão) o fantasma pálido acontece em todo hand-off.

Implementado (1 mixin, 1 classe de decisão):

- `absorb/distanthorizons/mixin/SectionFadeMixin.java` — em `GameRenderer.extractOptions` (RETURN, logo
  depois de o jogo preencher o estado), zera `OptionsRenderState.chunkSectionFadeInTime` **só enquanto o terreno
  distante está desenhando**. Esse objeto é o mesmo que `GameRenderer.gameRenderState.optionsRenderState`,
  `LevelRenderer.optionsRenderState` e `OwnLevelRendererMixin` leem (verificado no bytecode: `LevelRenderer`
  copia a referência no construtor), então **um** write cobre o renderer vanilla, o nosso e o Sodium se um dia
  carregar. Nada do `options.txt` do jogador é escrito (o DH escreve e persiste) e nível sem terreno distante
  (nether/end) mantém o fade do vanilla.
- `absorb/distanthorizons/DistantHorizonsAbsorb.java` — a decisão (`sectionFade`), com `LodConfig.ENABLED`
  como filtro barato e `Lod.activeReach() > 0` como "está desenhando agora"; `main` com asserts é o check.
- `absorb/distanthorizons/DistantHorizonsMixinPlugin.java` — aplica só com a property, só no cliente e só se
  `distanthorizons` **não** está carregado; chama `Profile.apply()` antes (então `config/mcopt.properties`
  pode ligar a flag, como todas as outras).

Não editei nada existente: o ganho é automático para quem liga a flag, e `-Dmcopt.lod.fade` continua com o
significado antigo.

## 4. Como ligar

```
# config/mcopt.properties (ou -D no launcher)
mcopt.lod=true
mcopt.absorb.distanthorizons=true
```

- Exige o terreno distante ligado (`mcopt.lod` ou `mcopt.lod.radius`); sem ele nada muda (`activeReach` = 0).
- Só cliente; **inerte com o DH instalado** (o plugin recusa) e inerte sem a property.
- O lead precisa registrar `mcopt-absorb-distanthorizons.mixins.json` no `fabric.mod.json` (config:
  package `mcopt.metal.absorb.distanthorizons.mixin`, plugin `mcopt.metal.absorb.distanthorizons.DistantHorizonsMixinPlugin`).

## 5. Riscos e o que fica de fora

Riscos:

- É uma troca visual subjetiva: as seções passam a **aparecer inteiras** em vez de surgir do fog enquanto o
  terreno distante desenha — inclusive dentro do render distance, não só na borda. É o comportamento do DH
  (`overrideVanillaGraphicsSettings`) e o desligamento é a própria property.
- `defaultRequire: 0` no config de mixin: se o vanilla renomear `extractOptions` ou mover o fade, o hook
  **para em silêncio** (volta ao comportamento atual, não quebra).
- O write acontece na extração, antes do `renderLevel` do mesmo frame (`GameRenderer.extract` →
  `renderLevel`); no primeiro frame do mundo ainda vale o reach do frame anterior, então pode haver 1 frame
  com o fade antes de zerar (irrelevante frente aos ~45 frames do fantasma a 60 fps).
- Se `Lod` não iniciar, `activeReach` fica 0 e o fade do vanilla continua: falha é "não fazer nada".

Fora de escopo, com tamanho:

| Item do DH | Por que não cabe | Tamanho |
|---|---|---|
| Nuvens distantes (`CloudRenderHandler`, 1-3 camadas) | precisa de passe de desenho próprio (pipeline renderpearl + geometria de nuvem escalada com fade); o vanilla só desenha até `cloudRange` | ~350-500 linhas Java + 2 shaders |
| Feixes de beacon fora do RD (`BeaconRenderHandler`) | (a) o walk do LOD lê densidade/ruído, não block state: falta gravar beacons no cache (nativo, `columns.metal`/`LodField` + versão do cache); (b) passe translúcido próprio | ~250-400 linhas Java + ~50-100 nativo |
| SSAO do terreno distante | shader novo + integração na composição (`rec.m`/`columns.metal`); o mcopt só tem TAA | ~100-200 linhas de shader |
| Qualidade com zoom (`increaseQualityWhenZoomedIn`) | exigiria gerar níveis mais finos sob demanda (campo + chave de cache + memória) | semanas, não fatia |
| `earthCurveRatio` | deslocar y pelo quadrado da distância em TODO o LOD (`columns.metal` e `lodmesh`) | ~30-60 linhas de shader + orçamento de raio |
| Multiplayer (servidor manda LOD) | protocolo/estado próprio, fora do escopo de um mod cliente | grande |

Não vale absorver: o SQLite do DH (o cache por tile do `LodField` é mais simples e mais rápido aqui), a
textura de ruído (o mcopt tem textura real no nível 0) e o tier ladder do `Config` (`Profile` +
`LodConfig.SMALL` já fazem isso).

## 6. Plano de medição A/B (UM número)

Número: **`fogHandoffPx` médio por frame** (pixels da faixa de hand-off desenhados na cor do fog — o fantasma
de seção entrando), de `DIR/frames.csv` da sonda que já existe.

```
# mesmo mundo/semente, mesmo voo do bench, duas rodadas, só a property muda:
-Dmcopt.lod=true -Dmcopt.lod.seam=/tmp/ab-on  -Dmcopt.absorb.distanthorizons=true
-Dmcopt.lod=true -Dmcopt.lod.seam=/tmp/ab-off

awk -F, 'NR>1 {s+=$(NF-11); n++} END {printf "fogHandoffPx medio: %.1f (%d frames)\n", s/n, n}' /tmp/ab-off/frames.csv
awk -F, 'NR>1 {s+=$(NF-11); n++} END {printf "fogHandoffPx medio: %.1f (%d frames)\n", s/n, n}' /tmp/ab-on/frames.csv
```

(`fogHandoffPx` é a 11ª coluna a partir do fim — as 11 últimas são o bloco `EngineState`;
`fogPx` é a coluna imediatamente antes dela.)

Esperado: **OFF > 0 de forma consistente** (cada hand-off pinta a seção de cor de fog por até ~0,75 s) e **ON ≈ 0**
(só o fog real que encosta na borda). Conferir que `flash`, `pop` e `solidChange64` **não pioram** —
se `pop`/`solidChange` subirem, o fade estava escondendo um pop que agora aparece de imediato, e aí a
decisão é de gosto (documentar no perfil).
Para a checagem visual, `-Dmcopt.lod.seam.stripZ=0,4096,16,4` gera as mesmas vistas antes/depois.
