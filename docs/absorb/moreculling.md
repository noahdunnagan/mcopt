# Absorção: MoreCulling (`moreculling`) → mcopt

Estado: **2 fatias implementadas** (chuva e texto de placa), ambas exatas, atrás de `-Dmcopt.absorb.moreculling=true` (default OFF).
Compila (`:metal:compileJava` OK) e tem um auto-teste rodável sem o jogo. O núcleo do mod (culling de blockstate/modelo),
folhas, item frames, pinturas e mapas **não** foram absorvidos — motivos e tamanho abaixo.

Arquivos desta absorção (nada fora daqui foi editado):

- `metal/src/main/java/mcopt/metal/absorb/moreculling/MoreCulling.java` — as duas decisões de cull (chuva, placa)
- `.../moreculling/SignSide.java` — geometria pura do lado do texto da placa + `main` de auto-teste
- `.../moreculling/MoreCullingMixinPlugin.java` — o plugin que liga os mixins
- `.../moreculling/mixin/WeatherRainMixin.java`, `.../mixin/SignTextMixin.java`
- `metal/src/main/resources/mcopt-absorb-moreculling.mixins.json` (nome do config de mixin; ainda **não** registrado no `fabric.mod.json` — registro é do time)

## O que o mod faz

MoreCulling 1.9.2 (Fabric, MC 26.3, `environment: client`) culla geometria que o vanilla desenha e não é vista:

1. **Faces de bloco por blockstate/modelo** (o núcleo): guarda, por `BlockState`, quais lados têm quad e qual a forma de
   culling de cada lado (`StateCullingShapeCache`, `BakedOpacity`, `CullShapeElement`), e substitui o teste de face do
   `ModelBlockRenderer` (`BlockModelRenderState_cullMixin`, `FeatureRenderDispatcher_cullMixin`) para cullar mesmo quando o
   vizinho não é um cubo cheio (escada, slab), quando o modelo do bloco não tem quad naquele lado, e com formas de culling
   custom declaradas em JSON (tocha, fogueira, vela, placa, end rod, suporte de poção, etc.). Isso também alimenta o
   `Block.shouldRenderFace` e o `getFaceOcclusionShape` do próprio vanilla.
2. **Folhas**: modos FAST / VERTICAL / STATE / CHECK / GAP / DEPTH / RANDOM, cullando face de folha contra folha (aproximado).
3. **Chuva/neve**: cull de colunas fora do frustum.
4. **Texto de placa**: não renderiza o texto que dá as costas para a câmera.
5. **Item frames**: renderer próprio (3 faces, LOD do item, face do mapa), pinturas (face de trás), mapas, item stack.
6. Menus de config (Cloth/Sodium), mapa de compatibilidade por mod, `dontCull` etc.

## O que o mcopt já cobre

- **Geometria de terreno por face**: o mcopt desenha o terreno com o próprio mesher/renderer, mas gera os quads com o
  **mesmo teste de face do vanilla**. `own/OwnMesher` restata o `SectionCompiler.compile` e chama o `ModelBlockRenderer`
  (ou `own/OwnBlockRenderer`, o restatement do `tesselateBlock` com AO/luz/tint), que culla por
  `Block.shouldRenderFace(state, vizinho, direção)` → `BlockState.skipRendering`; `OwnBlockRenderer.shouldRenderFace`
  chama literalmente `Block.shouldRenderFace`. Ou seja, qualquer regra extra de culling que entrasse nesse caminho já
  valeria para o renderer próprio, mas o *núcleo de blockstate/modelo* do MoreCulling exige enganchar o carregamento de
  modelos e o render-state (não só esse teste) e não foi absorvido (ver "Fora").
- **Culling de seção**: `own/OwnVisGraph` (VisGraph restatado), `own/OwnSolid` (grid de oclusão na GPU),
  `own/OwnTerrain` (cull de todas as seções compiladas na GPU, frustum + distância + buckets traseiros), `chunk/VisSweep`,
  `own/OwnVisible` (seções visíveis por frame). O `LevelExtractor_frustumMixin` do MoreCulling só acelera a extração de
  seções do vanilla; aqui quem decide seção visível é a GPU — redundante.
- **Folhas**: o caso **exato** já é vanilla: `LeavesBlock.skipRendering` culla folha-contra-folha quando a opção
  `cutoutLeaves` está desligada, e `ModelBlockRenderer.forceOpaque(cutoutLeaves, state)` desenha folhas opacas nesse modo
  (o `OwnMesher` chama esse mesmo `forceOpaque`). O que o MoreCulling adiciona é cullar **no modo fancy**, ao custo de
  buracos na copa.
- **Block entities**: a extração é acelerada (`mixin/own/OwnIntBlockEntitiesMixin`, `OwnVisible`), mas os renderers
  (baú, placa, banner, sino) são os do vanilla: **não há** culling de conteúdo de block entity no mcopt.
- **Chuva, item frames, pinturas, mapas**: antes desta absorção o mcopt não tinha código nenhum para eles (grep vazio
  em `metal/src/main/java`); são 100% vanilla. É exatamente aí que esta absorção entra.

## O que foi implementado e por quê

Duas fatias que **não mudam a imagem** (culling exato, não troca de visual), pequenas e no caminho que o mcopt não
substitui. Ambas só rodam com a flag e **sem** o mod original instalado.

### 1. Colunas de chuva/neve fora do frustum — `WeatherRainMixin`

`WeatherEffectRenderer.extractRenderState` percorre todas as colunas dentro de `Options.weatherRadius` (default **10
chunks** → até 21×21 = 441 colunas), e por coluna faz `getHeight(MOTION_BLOCKING)`, pergunta a precipitação do bioma
(`ClientLevel.getPrecipitationAt`) e, se chove/neva, monta a instância da coluna (RandomSource setado, luz, vértices).
O wrap responde `Precipitation.NONE` para coluna cuja caixa (heightmap até o topo do level — a extensão real da coluna)
não está no frustum de cull do frame; a partir daí o vanilla não monta nada para ela. O frustum é o mesmo que cullou as
seções/entidades do frame (`Camera.getCullFrustum`, preparado em `Camera.update` antes do extract); sem frustum (primeiro
frame, mundo saindo) nada é cullado. Renderer, buffer de vértices e passe translúcido ficam intactos.

Ganho esperado: tipicamente ~2/3 das colunas ficam fora do frustum num FOV normal; cada uma custa um lookup de bioma,
um `RandomSource`, uma posição de luz e os vértices da coluna. Com `weatherRadius=10` é trabalho por frame durante
chuva, que é justamente quando o frame já está mais carregado.

### 2. Texto de placa que dá as costas para a câmera — `SignTextMixin`

A fonte da placa é um plano de **face única**. `AbstractSignRenderer.extractRenderState` lê os dois textos
(`SignBlockEntity.getText(FRONT)` / `(BACK)`) para o render-state; o `submit` vanilla testa `frontText`/`backText` por
null e pula o texto null. O wrap devolve null para o lado que não pode ser lido, então a geometria de fonte, os quads de
glifo e o upload nunca são feitos para ele (conomiza no extract e no draw). O modelo da placa, o contorno de texto brilhante
e os dados dos dois textos não são tocados.

Cobre as quatro classes de placa de uma vez (wall sign, standing, ceiling hanging, wall hanging) porque todas herdam esse
`extractRenderState` e usam `HORIZONTAL_FACING` (parede) ou `ROTATION_16` (em pé/teto). A geometria está em
`SignSide`: normal do texto = `(-sin(rotation·22.5°), cos(...))` para `ROTATION`, e o step do `FACING` para placa de
parede; a câmera está no lado do texto quando o produto escalar (câmera − centro) · normal é positivo, e o outro texto
quando é negativo.

**Melhoria sobre o mod original**: o MoreCulling compara `atan2(...) − ângulo > π` sem wrap, então culla cada vez
menos conforme a rotação cresce e **nenhuma** rotação de 8 a 15 (perda de ganho, não bug visual). Aqui o produto escalar
culla as 16 rotações.

## Como ligar

```
-Dmcopt.absorb.moreculling=true
```

ou, sem tocar no launcher, em `config/mcopt.properties`:

```
mcopt.absorb.moreculling=true
```

(O `Profile.apply()` do plugin aplica esse arquivo, como nos outros absorbs.) Default **desligado**. Só cliente, e só
quando o mod `moreculling` **não** está carregado — com os dois instalados o original é dono do comportamento e o plugin
devolve false (loga `[mcopt] absorb: moreculling is installed, mcopt's moreculling stays off`). Ligado, loga
`[mcopt] absorb: moreculling rain and sign-text culling on` no início da transformação de classes. O config de mixin
`mcopt-absorb-moreculling.mixins.json` precisa estar listado em `mixins` no `fabric.mod.json` (o time registra; **não**
editei esse arquivo).

Auto-teste da geometria da placa, sem o jogo:

```
java metal/src/main/java/mcopt/metal/absorb/moreculling/SignSide.java   # imprime "SignSide OK"
```

## Riscos e o que fica de fora

Riscos aceitos, pequenos:

- **Frustum da chuva**: usa o `Camera.getCullFrustum` do frame. Se algum mod trocar/limpar esse frustum, a coluna pode
  ser cullada indevidamente; frustum null desliga o cull (comportamento vanilla). Não há shader/iris neste build.
- **Placa**: a conta usa o **centro** do bloco da placa, enquanto o plano do texto fica ~0.39 atrás do centro (parede) e
  ~0.31 (pendurada). A diferença só importa com a câmera *dentro* do bloco da placa — spectator/noclip. Fora disso é exato.
- **Placas de todas as rotações**: como a versão daqui culla mais que o original, vale olhar uma placa de cada uma das 16
  rotações no A/B (e as quatro classes), e não só uma de parede.

Fora desta absorção (nada disso foi escrito):

- **Culling de blockstate/modelo** (o núcleo, ~60 classes no original): precisaria enganchar o carregamento de modelos
  (`BakedModel`/`CullShapeElement`), o render-state (`BlockModelRenderState`, `FeatureRenderDispatcher`) e um cache por
  `BlockState`, e mudaria a imagem (formas de culling declaradas em JSON). Estimativa: **1.500+ linhas** e alto risco sem
  rodar o jogo. O caminho barato para o mcopt não é portar isso: é ligar o **mesmo teste** que o `OwnMesher`/
  `OwnBlockRenderer` já usam (`Block.shouldRenderFace`) e cullar contra a forma de oclusão do vizinho — vanilla já faz;
  ganho extra exigiria a tabela de formas do mod.
- **Folhas** (~20 linhas, 1 mixin em `LeavesBlock.skipRendering` HEAD): funcionaria no renderer próprio (o mesher usa
  `Block.shouldRenderFace`), mas é **aproximado** (buraco na copa) e o vanilla já cobre o caso exato via `cutoutLeaves`.
  Se for para fazer, fazer como sub-flag própria (`mcopt.absorb.moreculling.leaves=true`), nunca no default da flag.
- **Item frames** (renderer próprio, 3 faces, LOD do item, face do mapa), **pinturas** (face de trás), **mapas** e
  **item stack**: dependem da API de render-state estendida do mod (submit sem face / por faces, opacidade por sprite,
  cull shapes) — grande e aproximado; não valem o risco agora.
- **Menus de config, Cloth/Sodium, mapa de compat por mod, `dontCull`**: não fazem sentido neste fork (a flag é a config).

## Plano de medição A/B (um número)

Número: **`extractUs` médio por frame com chuva**, lido do `framelog.csv` (`-Dmcopt.own.int.frameLog=true`, coluna
`extractUs`; o clima e o texto de placa rodam dentro do extract). Cena fixa: mesmo mundo, mesmo ponto, câmera parada e
depois um giro de 360° lento, `/weather rain 1000000`, 2×60 s com a flag desligada e 2×60 s ligada (mesma cena, mesma
câmera, só a flag muda). Esperado: `extractUs` médio cair no giro com chuva (as colunas fora do frustum deixam de custar
lookup+vértices; a estimativa de ordem de grandeza é ~2/3 das ≤441 colunas). Controle de não-regressão: sem chuva e parado
o número não deve mudar, o giro não pode mostrar coluna de chuva aparecendo/sumindo, e o texto de placa de cada lado não
pode desaparecer quando a câmera cruza o plano dele.
