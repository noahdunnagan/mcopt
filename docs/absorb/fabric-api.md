# Fabric API — absorver? Não.

**Veredito:** nenhuma linha de código. O `fabric-api` é a camada de contrato dos mods Fabric (44 módulos com ids,
mixins e entrypoints próprios), não uma feature de performance. Absorvê-lo custaria reescrever a biblioteca inteira e
travaria a atualização dos outros mods do perfil; o mcopt continua com a integração **opcional** que já tem.

## O que o mod faz

- Id `fabric-api`, versão `0.166.2+26.3`, Apache-2.0, environment `*`, loader `>=0.19.3`, Java `>=25`,
  Minecraft `~26.3-`. O jar do mod é só o guarda-chuva: `META-INF/jars/` traz **44 módulos**, cada um um mod Fabric
  separado (`fabric-lifecycle-events-v1`, `fabric-networking-api-v1`, `fabric-resource-loader-v0`,
  `fabric-renderer-api-v1`, `fabric-renderer-indigo`, etc.), com id, versão, mixins e entrypoints próprios.
- Fornece o contrato que os outros mods usam: eventos de ciclo de vida (cliente/servidor), rede e payloads, comandos,
  registro/biomas/dimensões, tags e receitas, resource/model loading, renderer API (FRAPI) e Indigo, telas e keybinds,
  data attachments, transfer/lookup, relatório de crash, acesso ampliado transitivo.
- Não tem comportamento de jogo próprio: é a API que os mods declaram em `depends` e chamam em tempo de execução.
  Sem ela, os mods que dependem de qualquer módulo não carregam.

## O que o mcopt já cobre

O mcopt **usa** a Fabric API, não a substitui. O contato é um só e é opcional:

- `metal/src/main/java/mcopt/metal/own/OwnApi.java`: `FRAPI = isModLoaded("fabric-renderer-api-v1")`; com a API
  presente, o mesher do mcopt delega ao renderer ativo.
- `metal/src/main/java/mcopt/metal/own/OwnFrapi.java` (única classe que toca tipos FRAPI): usa
  `Renderer.get().quadEmitter()` e `altModelBlockRenderer` para tessellar os modelos de bloco direto no formato
  compacto do mcopt (sólido/cutout em `OwnQuads`, translúcido no `BufferBuilder`), com o layer vindo do quad.
- `metal/build.gradle`: `fabric-renderer-api-v1` e `fabric-api-base` são **compileOnly** — nunca entram no jar.
  Sem a API, `OwnApi.mesher()` devolve `null` e o caminho é o `ModelBlockRenderer` vanilla.
  `-Dmcopt.own.api=false` desliga o caminho FRAPI mesmo com a API carregada.
- O renderer/mesher próprio (`own/**`, `MetalTerrain`, `MetalPipeline`, `MetalRenderPass`) e as otimizações de
  chunk/CPU (`chunk/ChunkOpt.java`, `chunk/LayeredLightMap.java`, `chunk/LightSnapshots.java`, `cpu/Cpu.java`,
  `lod/Lod.java`) são ortogonais: cobrem desenho e custo de frame, não o contrato de eventos/registro/rede.
- O padrão de compatibilidade do mcopt é detecção em runtime, não reimplementação:
  `mixin/compat/CompatMixinPlugin.java` (Distant Horizons), `mixin/chunkio/ChunkIoMixinPlugin.java` (c2me),
  `Profile.java` (DH/OpenGL). É o modelo que uma fatia absorvida seguiria — e não há fatia aqui.
- O README já diz “Fabric API isn't required; keep it if your other mods need it”, e `docs/one-jar.md` registra a
  fabric-api embutida no bundle do perfil (97 mods carregando sem ids duplicados).

## O que foi implementado e por quê

**Nada, de propósito.** Não criei mixin config, plugin, flag funcional nem arquivo Java. `-Dmcopt.absorb.fabric-api=true`
não tem efeito — não existe plugin para ela. Os motivos:

1. **O contrato é por id de módulo.** O Fabric Loader resolve ids como `fabric-lifecycle-events-v1`; o guarda-chuva
   `fabric-api` é só um contêiner. Ou o mcopt fornece os 44 ids com as APIs e mixins compatíveis (reescrever a
   biblioteca), ou os mods do perfil continuam dependendo do jar externo. Meia absorção não satisfaz `depends` nenhum
   e só cria risco de conflito de id — no limite, não existe fatia pequena.
2. **Atualização independente.** A Fabric API acompanha cada snapshot (0.166.2+26.3 hoje); o próprio jar do Distant
   Horizons embute uma cópia inteira 0.160.5 + 44 módulos e o loader resolve uma cópia por id. Congelar isso no mcopt
   transformaria toda atualização do Minecraft num port da API completa.
3. **Não há fps a ganhar.** O frame do mcopt é limitado pela GPU (~1,5 ms) e o encode de 72 draws custa ~0,02 ms
   (`docs/metal4-bench.md`); a FRAPI só roda na compilação de seção. Absorver a biblioteca não mexe no gargalo.
4. **O mcopt funciona sem ela.** É requisito de design (README) e o caminho vanilla continua sempre disponível; uma
   absorção viraria dependência dura de uma API de terceiros.

## Dependências dos outros mods do perfil

Mods do bundle (`dist/mcopt-all-mods.jar`, ver `docs/one-jar.md`), pelo `fabric.mod.json` de cada um:

| mod (versão) | declara | usa no fonte decompilado | observação |
|---|---|---|---|
| Distant Horizons 3.3.4 | `fabric-api-base`, `fabric-lifecycle-events-v1`, `fabric-resource-loader-v0` | lifecycle (cliente/servidor), networking, command-api-v2, entity-events, events-interaction (player) | na prática precisa do guarda-chuva completo; o jar universal embute a Fabric API 0.160.5 inteira |
| Dynamic FPS 3.11.10 | `fabric-lifecycle-events-v1`, `fabric-resource-loader-v0` | `ClientTickEvents` (start tick) em `FabricPlatform` | — |
| EntityCulling 1.12.2 | `fabric-api` (`*`) | não importa API diretamente no fonte; `transition`/`trender` embutidos também declaram `fabric-api` | exige o guarda-chuva |
| More Culling 1.9.2 | nada (só `suggests` `fabric-api >=0.145.3`; `breaks <=0.145.2`) | `fabric-renderer-api-v1` (mesh/quad emitter), `fabric-model-loading-api-v1` wrapper e `fabric-renderer-indigo` (impl) | mixins condicionais via `@Restriction(require = @Condition("fabric-renderer-api-v1"))` — soft |
| mcopt 0.3.0-alpha.2 | nada em runtime; `compileOnly` `fabric-renderer-api-v1` + `fabric-api-base` | `OwnFrapi` (FRAPI) | opcional; guard de runtime |
| BadOptimizations, c2me (+ submódulos), cloth-config, FerriteCore, ImmediatelyFast, Krypton, fpshud | só `fabricloader`/Minecraft | — | não dependem da Fabric API |

Resumo: **3 mods exigem a Fabric API em runtime** (DH, Dynamic FPS, EntityCulling), **1 usa como soft compat**
(MoreCulling) e o **mcopt usa opcionalmente** a FRAPI. É essa a lista que qualquer absorção teria de satisfazer.

## Como ligar

Não há o que ligar. Não existe `mcopt-metal-absorb-fabric-api.mixins.json`, então `tools/wire_absorb.py` não tem
nada a registrar; a flag de convenção `-Dmcopt.absorb.fabric-api=true` não tem efeito. Fabric API continua sendo um
mod separado, como o README e o bundle já assumem.

## Riscos e o que fica de fora

- **Fora do escopo:** os 44 módulos inteiros — eventos, rede, comandos, registro, resource/model loading, Indigo,
  telas, tags, transfer etc. Nada disso foi tocado.
- **Risco de absorver:** quebrar o contrato de ids (mods deixam de carregar), conflitar com as cópias aninhadas
  (DH) e herdar a manutenção da API a cada snapshot — risco muito maior que qualquer ganho.
- **Risco de não absorver:** o `OwnFrapi` depende do formato atual da FRAPI; se a Fabric API mudar a API do renderer,
  o build `compileOnly` quebra (o jogo sem ela não quebra, pelo guard de runtime). Mitigação: versão pinada no build e
  caminho vanilla sempre disponível. Licença Apache-2.0 permitiria a cópia; não é o impedimento — o custo de contrato é.

## Medição A/B (um número: fps p50)

Como não há mudança de código, o A/B mede a única decisão tocável hoje: **o caminho FRAPI vale algo?**

- Instância só com mcopt (+Fabric API 0.166.2); mesmo mundo/câmera do `docs/metal4-bench.md`
  (`bench/world-pristine`, `-24,80,61` look `0,10`, noon, RD16, 1920×899, VSync off), 8 s de aquecimento + 20 s
  medidos, 2 rodadas alternando A/B.
- **A:** padrão com Fabric API (`mcopt.own.api=true`, mesher FRAPI). **B:** `-Dmcopt.own.api=false`
  (`ModelBlockRenderer` vanilla, mesmo com a API carregada).
- **Número: fps p50.** Hipótese: diferença dentro da variação entre rodadas (5–10%, documentada no
  `docs/metal4-bench.md`). Se passar disso, é regressão do `OwnFrapi` a investigar — não motivo para absorver a
  Fabric API.
