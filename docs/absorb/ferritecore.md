# ferritecore (id `ferritecore`) — dedupe do mapa de estados, absorvido em parte

**Veredito:** absorvi **um** dos recursos do FerriteCore, o que é um dedupe e não muda geometria:
o mapa de estados compartilhado por `StateDefinition` (as duas opções acopladas `replaceNeighborLookup`
+ `replacePropertyMap` do mod). Fica atrás de `-Dmcopt.absorb.ferritecore=true`, **default OFF**,
só no cliente, e o plugin recusa o mixin quando o mod `ferritecore` está carregado. As outras quatro
(fundamentalmente a dedupe de `VoxelShape` do cache de blockstate e o `SmallThreadingDetector`) ficam
de fora com o tamanho e o motivo anotados abaixo.

## O que o mod faz

`ferritecore` 9.0.0 (malte0811, MIT, `environment: *`, `minecraft: >=26.1 <27`), 40 arquivos e ~1.6k
linhas de fonte Vineflower em `/tmp/absorb-studies/ferritecore/src`. Cinco mixin configs
(`accessors`, `blockstatecache`, `fastmap`, `datacomponents`, `threaddetec`); seis opções em
`FerriteConfig`:

| opção | default | o que faz |
|---|---|---|
| `replaceNeighborLookup` | ligada | troca a tabela de vizinhos por estado (`StateHolder.neighbors`, um `S[][]` por estado em definições com 2+ propriedades) por um `FastMap` compartilhado; `setValue` vira aritmética de índice |
| `replacePropertyMap` | ligada | deixa de guardar `Comparable[] propertyValues` por estado e lê do mesmo `FastMap` |
| `blockstateCacheDeduplication` | ligada | interna as formas de colisão/render (`VoxelShape` de `BlockStateBase$Cache`) e os `boolean[] faceSturdy` iguais |
| `dataComponentPatch` | ligada | compartilha um map vazio quando o patch de data components de um `ItemStack` esvazia |
| `useSmallThreadingDetector` | **desligada** | troca o `ThreadingDetector` (`Semaphore` + `ReentrantLock`) de cada `PalettedContainer` por um byte |
| `compactFastMap` | **desligada** | representação mais compacta (e um pouco mais lenta) do `FastMap` |

O produto é memória residente: um cliente vanilla tem ~20 mil `BlockState` (mais `FluidState`)
vivos para sempre, cada um com os dois arrays acima. Num modpack com 100 mil estados a conta escala
linearmente.

## O que o mcopt já cobre

**Nada nessa camada.** Nenhum mixin do mcopt toca `StateHolder`/`StateDefinition`, e nenhum código
fora de `absorb/` lê `propertyValues`/`neighbors` (`grep -rn 'StateHolder' metal/src/main/java` sem
`absorb/`: nada). O único contato com `StateDefinition` é de leitura, no parse de paleta
(`FastPalette`, abaixo). O trabalho de chunk/paleta do mcopt é *decodificação*, não memória residente
de estado:

- [FastPalette.java](../../metal/src/main/java/mcopt/metal/chunk/FastPalette.java) +
  [PalettedContainerFactoryMixin.java](../../metal/src/main/java/mcopt/metal/mixin/chunk/PalettedContainerFactoryMixin.java):
  decodifica/encodifica paletas de seção sem DFU (tempo de parse, não tamanho de heap).
- [LayeredLightMap.java](../../metal/src/main/java/mcopt/metal/chunk/LayeredLightMap.java) e
  [LightSnapshots.java](../../metal/src/main/java/mcopt/metal/chunk/LightSnapshots.java): custo de
  propagação de luz.
- [CowLong2ObjectMap.java](../../metal/src/main/java/mcopt/metal/alloc/CowLong2ObjectMap.java) +
  [LightMapMixin.java](../../metal/src/main/java/mcopt/metal/mixin/alloc/LightMapMixin.java): o clone
  do mapa de luz por publicação (alocação, não estado).
- [ChunkIo.java](../../metal/src/main/java/mcopt/metal/chunkio/ChunkIo.java): IO de região.
- O que já serve de molde: [Profile.java](../../metal/src/main/java/mcopt/metal/Profile.java) aplica
  `mcopt.*` de `config/mcopt.properties` e dos perfis antes de qualquer flag ser lida;
  [ChunkMixinPlugin.java](../../metal/src/main/java/mcopt/metal/mixin/chunk/ChunkMixinPlugin.java)
  mostra o padrão de plugin que recusa o mixin quando outro mod é dono do mesmo método.

## O que foi implementado e por quê

**Um dedupe: um `FastMap` por `StateDefinition`, com `StateHolder` guardando só (mapa, índice).**
É a opção de maior valor que dá para entregar com segurança sem rodar o jogo: o resultado é o estado
que `setValue` devolve, que dá para conferir offline contra o próprio `StateHolder` vanilla (feito,
abaixo), e não muda geometria nem colisão.

Adaptação para 26.3: o `StateDefinition` desta versão foi refatorado (`StateDefinition$StateCollection`,
`createSinglePropertyStates(O, Factory, Map)`), então os pontos de redirect do FerriteCore 9.0 não
existem mais na forma decompilada. Ancorei no **fim do construtor de `StateDefinition`**, depois de
`states` estar preenchido e de o vanilla já ter montado as tabelas de vizinhos: um só ponto cobre
*todas* as definições (bloco e fluido, singleton, uma e várias propriedades). Para cada estado:

- `neighbors` = `null` (a tabela jagada que `setValueInternal` consultava);
- `propertyValues` = `null` (o array que `getNullableValue`/`getValues` liam);
- `mcopt$fastMap` + `mcopt$fastIndex` apontam para a tabela da definição.

`setValueInternal` passa a ser `índice + (valorNovo − valorVelho) × fator`; `getNullableValue` e
`getValues` resolvem `possibleValues.get(internalIndex)` na tabela. O índice é radix misto compacto
(o mesmo do `compactFastMap` do FerriteCore, sem a variante binária).

Gates, para não regredir memória: só definições com **2+ propriedades** (com uma propriedade o vanilla
já compartilha a tabela de vizinhos) e com ganho estimado maior que o custo de `FastMap` + arrays +
os 8 B dos dois campos novos por estado. Fora isso, a definição fica exatamente vanilla; uma definição
cujo número de estados não seja o produto cartesiano das propriedades também (nada é escrito nela).

| arquivo | papel |
|---|---|
| [FastMap.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/FastMap.java) | tabela compartilhada, gate, `attach` dos estados |
| [FastMapIndex.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/FastMapIndex.java) | radix misto + **auto-check executável** (`main`) |
| [FastMapState.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/FastMapState.java) | duck interface que o mixin de `StateHolder` implementa |
| [StateHolderMixin.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/mixin/StateHolderMixin.java) | `attach`, `setValueInternal`, `getNullableValue`, `getValues` |
| [StateDefinitionMixin.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/mixin/StateDefinitionMixin.java) | `attach` no TAIL do construtor |
| [FerriteCoreMixinPlugin.java](../../metal/src/main/java/mcopt/metal/absorb/ferritecore/FerriteCoreMixinPlugin.java) | flag + mod original + log |
| `mcopt-absorb-ferritecore.mixins.json` | config `client`, `defaultRequire: 0` |

Verificação feita (sem rodar o jogo):

- `:metal:compileJava` verde;
- `java -cp metal/build/classes/java/main mcopt.metal.absorb.ferritecore.FastMapIndex` →
  `self-check ok (80 states)` (índice, `valueAt` e `replace` contra as 80 combinações + produto/overflow);
- cross-check offline contra as classes reais de 26.3 (`StateHolder`, `IntegerProperty` com `min != 0`,
  `BooleanProperty`, `EnumProperty` com `ordinalToIndex`): montei as definições de 32 e 80 estados do
  mesmo jeito que `StateDefinition` (produto cartesiano + `initializeNeighbors`) e, para **todo**
  estado/propriedade/valor, `estado.setValue(...)` vanilla devolveu exatamente o estado que
  `FastMapIndex.replace` prevê. Isso também confirma que `getProperties()` vem na ordem de
  `propertyKeys` e que `possibleValues.get(internalIndex)` devolve a mesma instância (a premissa do
  caminho de leitura).

## Como ligar

- `-Dmcopt.absorb.ferritecore=true` na JVM, ou `mcopt.absorb.ferritecore=true` em
  `config/mcopt.properties` (o `Profile` aplica chaves `mcopt.*`), ou num perfil.
- O plugin só aplica com a flag ligada **e** sem o mod `ferritecore`; loga
  `mcopt-ferritecore: block/fluid state maps are shared` ou o motivo de não aplicar.
- O `mcopt-absorb-ferritecore.mixins.json` precisa estar na lista `mixins` do `fabric.mod.json`
  (`tools/wire_absorb.py` faz isso); este slice não editou o `fabric.mod.json`.

## Riscos e o que fica de fora

Riscos:

- **Conflito com o mod original**: com `ferritecore` carregado o plugin não aplica — os dois querem os
  mesmos dois campos privados, e os mixins não podem ambos ser certos.
- **8 B por estado não absorvido**: os dois campos novos existem em todo `StateHolder`; o gate acima
  garante que os absorvidos pagam isso com folga, e os não absorvidos (uma propriedade/singleton) somam
  ~8 B cada (ordem de dezenas de KB no vanilla).
- **`require = 1` nos quatro pontos essenciais**: é um mecanismo único (os arrays somem; um override
  que falte daria NPE em jogo). Se um update de MC renomear um alvo, o launch falha com erro de mixin
  claro em vez de corromper estados; sem a flag nada é aplicado.
- **Mods que leiam `propertyValues`/`neighbors`** por mixin ou reflexão. No vanilla só os dois
  métodos do `StateHolder` leem os campos; varri o jar de 26.3 e as outras ocorrências dos nomes são
  parâmetros de construtor no debug info, não acessos a campo.
- O estado devolvido é sempre o objeto registrado na definição; o que muda é só *onde* ele é achado.

Fica de fora, com o tamanho:

1. **Dedupe do cache de blockstate** (`blockstateCacheDeduplication`) — provavelmente o maior ganho do
   FerriteCore e o próximo slice óbvio: interna `VoxelShape` de colisão/render e `boolean[] faceSturdy`.
   Exige hash de conteúdo dos internos de `VoxelShape` (`ArrayVoxelShape.xs/ys/zs`, `DiscreteVoxelShape`
   em bitset, `SliceShape`) + `@Mutable` nos campos final de `BlockStateBase$Cache`: ~250–350 linhas e
   uma colisão de hash errada quebra colisão em jogo — precisa de teste jogado, que eu não posso rodar.
2. **`useSmallThreadingDetector`** — ~100–130 B por `PalettedContainer`, 2 por seção (blocos + biomas):
   na ordem de 6 MB a RD 16 e ~25 MB a RD 32. É a maior economia *por objeto*, mas o próprio FerriteCore
   a deixa **desligada por padrão** ("very rare and very hard-to-reproduce crashes") e ela mexe no
   detector de acesso concorrente a chunk; fora até haver um teste de estresse de chunk.
3. **`dataComponentPatch`** — ~20 linhas (um mixin em `PatchedDataComponentMap`), mas o ganho é de
   inventário/item, não de render; no 26.3 `clearPatch()` só faz `map.clear()` e mantém a tabela,
   então a ideia ainda vale — fica para quando houver um A/B de itens.
4. **`compactFastMap` binário** — o nosso índice já é o compacto; a variante binária só troca divisão
   por shifts (CPU), sem memória a mais a ganhar aqui.

## Plano de medição A/B (um número)

Setup: mesmo mundo/seed, criativo, mesmo ponto e distância de render (RD 16), single-player, sem o mod
`ferritecore`; duas execuções novas (flag OFF e ON), 60 s parado depois do mundo carregar.

Número: **bytes de `Comparable[]` + `StateHolder[][]` no heap**, medidos com

```
jcmd <pid> GC.run
jcmd <pid> GC.class_histogram | grep -E '\[\[Lnet\.minecraft\.world\.level\.block\.state\.StateHolder;|\[Ljava\.lang\.Comparable;'
```

O resultado é a soma das duas linhas (classe + `#bytes`) com a flag OFF menos a soma com a flag ON.
Esperado: ~50–90 B por estado absorvido — ordem de 1 MB num cliente vanilla (~20 mil estados) e
5–9 MB num modpack com ~100 mil; a linha `[L...properties.Property;` cresce pouco (um array por
definição absorvida) e serve de controle do que foi absorvido. RSS (`ps -o rss= -p <pid>`) como
secundária, só para checar que nada regrediu.

Comportamento mais valioso de testar com a flag ligada: **transição de estado de bloco** — escada
(`facing`/`half`/`shape`/`waterlogged`), linha de redstone mudando de potência/conexões, folhas
(`distance`/`persistent`), água corrente (definição de `FluidState`), e `/setblock` com propriedades;
o estado devolvido tem de ser o mesmo da execução com a flag OFF.