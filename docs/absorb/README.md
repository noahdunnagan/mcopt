# Absorvidos dos mods (fatias dentro do mcopt)

Cada fatia vive em `metal/src/main/java/mcopt/metal/absorb/<mod>/`, com mixin config próprio
(`mcopt-absorb-<mod>.mixins.json`, já registrado no `fabric.mod.json`) e plugin que aplica **só** quando:

1. a flag `-Dmcopt.absorb.<mod>=true` está ligada (default OFF), **e**
2. o mod original **não** está carregado (`FabricLoader.isModLoaded`), **e**
3. é cliente.

Ou seja: com o mod instalado, a fatia fica inerte (o mod manda); sem o mod, a fatia é o substituto.

| mod | flag | o que entrou | risco | A/B |
|---|---|---|---|---|
| badoptimizations | `mcopt.absorb.badoptimizations` | debug renderer/toasts vazios + FOV effects off | baixo | p50 `cpuUs` |
| c2me | `mcopt.absorb.c2me` | update de luz em lote no início do tick (mesmo tick, sem reentrância) | médio | p99 do tick do servidor |
| distanthorizons | `mcopt.absorb.distanthorizons` | fade de seção do vanilla off enquanto o LOD do mcopt desenha (some o trecho pálido no hand-off) | baixo | `fogHandoffPx` |
| dynamic_fps | `mcopt.absorb.dynamic_fps` | cap 15 fps com janela desfocada; idle 300 s | baixo | fps focado não cai |
| entityculling | `mcopt.absorb.entityculling` | oclusão dentro da seção visível (block entity/entidade), raycast DDA | **alto** (popping) | block entity render states/frame |
| ferritecore | `mcopt.absorb.ferritecore` | mapa de estados compartilhado (FastMap) | médio | heap/RSS |
| immediatelyfast | `mcopt.absorb.immediatelyfast` | igualdade por valor do ScissorState (o batching do vanilla nunca merge) | baixo | draws/frame em cena de mobs |
| krypton | `mcopt.absorb.krypton` | frame de entrada vira slice retido (sem aloc+memcpy) | médio | MB/s alocados + `leakDetection=paranoid` |
| moreculling | `mcopt.absorb.moreculling` | chuva e texto de placa (16 rotações) | baixo | `extractUs` |

Doc-only (não se absorvem): `fabric-api` (contrato por id de módulo) e `cloth-config` (API de telas; o
mcopt **não** tem menu de config — é arquivo/perfil).

## Como ligar

`config/mcopt.properties` (vale no próximo launch) ou `-D` na instância:

```
mcopt.absorb.distanthorizons=true
mcopt.absorb.moreculling=true
```

## Ordem de recomendação (do mais seguro ao mais experimental)

1. `distanthorizons`, `moreculling`, `badoptimizations` — exatos ou inertes; só ganham.
2. `immediatelyfast` — corrige um bug do vanilla; vigiar z-order de translúcidos.
3. `dynamic_fps` — comportamento novo (15 fps desfocado); ok se você alterna de janela.
4. `entityculling` — testar com `=ab` (conta sem cullar), depois `=true` procurando popping;
   subir `mcopt.absorb.entityculling.beSlack` (0.5 → 1.0) antes de desligar.
5. `ferritecore`, `krypton`, `c2me` — precisam de teste específico (transições de estado,
   servidor com chunks, voo com geração) antes de virar default.

## Nuance importante (bundle de um jar)

O `mcopt-all-mods.jar` carrega os mods originais; com eles presentes, **toda fatia acima fica inerte**
por construção. Para usar as fatias no lugar dos mods é preciso um jar sem eles — mas as fatias não
substituem os mods inteiros (DH tem geração de chunks reais; c2me tem worldgen paralelo; ferritecore tem
mais dedupes). O caminho honesto é um bundle híbrido: manter DH/c2me e tirar só os mods cujas fatias já
cobrem o que é usado.
