# krypton (id `krypton`) — absorver? **sim, uma fatia: receber sem cópia**

Decisão: absorver **só a parte de rede que é Java puro e ainda economiza uma cópia no caminho de recepção**
(2 redirects, ~40 linhas, atrás de `-Dmcopt.absorb.krypton=true`, default **off**). O que o Krypton tem de
ganho grande — zlib e AES nativos — fica de fora: é dependência nova (LGPL) + biblioteca JNI, e o ganho é do
*servidor*, não do cliente. O resto ou já está no vanilla 26.3, ou é micro-otimização de 1%.

## O que o mod faz

`krypton` 0.3.2 (tuxed, LGPL-3.0, environment `*`, `minecraft >=26.2`, `fabricloader >=0.18.4`). Cinco
grupos de mudança, 10 mixins + 5 classes de handler próprias:

| parte | conteúdo | vale para o cliente? |
|---|---|---|
| **compressão nativa** | `MinecraftCompressEncoder/Decoder` trocam `CompressionEncoder/Decoder` do vanilla e chamam `VelocityCompressor` (libdeflate/zlib nativo, jar aninhado `META-INF/jars/velocity-native-3.4.0-SNAPSHOT.jar`) | é o maior ganho do mod, mas em **servidor**; precisa do jar nativo (JNI, LGPL) |
| **cipher nativo** | `MinecraftCipherEncoder/Decoder` + `ServerLoginPacketListenerImplMixin` trocam o `Cipher` do vanilla por `VelocityCipher` (AES nativo) | idem, e o hook dele é no login do servidor |
| **pipeline** | `Varint21FrameDecoder` sobrescrito (lê o prefixo de 21 bits direto do buffer, entrega `readRetainedSlice`), prepender próprio, `LegacyQueryHandler` (limpa o buffer quando o canal morreu) | a parte do frame decoder sim; o resto é servidor/escrita |
| **micro** | `VarInt.getByteSize` por tabela + `VarInt.write` empacotado em short/int, `Utf8String.write` sem buffer temporário, `ServerEntity` com `ImmutableList.of()` | escrita de pacote (o cliente manda ~20/s) e servidor |
| **debug** | `ResourceLeakDetector.setLevel` só se a property não estiver setada | já é `DISABLED` no vanilla (abaixo) |

`KryptonSharedInitializer` ainda seta `io.netty.allocator.maxOrder=9` se ninguém setou (chunk do pool de 16 MB
para 4 MB: menos memória, não menos CPU).

## O que o mcopt já cobre

**Nada do pipeline de rede** — o mcopt não tem uma linha tocando netty ou `net.minecraft.network` além de
[`FastPalette.java`](metal/src/main/java/mcopt/metal/chunk/FastPalette.java), que usa `FriendlyByteBuf` para o
formato de chunk em **disco**. O que existe é adjacente:

- **flush por tick já é vanilla em 26.3** — não há o que absorver. `Connection.tick()` termina com
  `channel.flush()`, e `doSendPacket` usa `write()`/`writeAndFlush` conforme o flag `flush` do `send`. A
  interface `ConfigurableAutoFlush` que sobrou no jar do Krypton é herança da versão antiga, que **não** é usada
  por nenhum mixin desta versão.
- **detecção de vazamento já está desligada** — `SharedConstants.NETTY_LEAK_DETECTION` é `Level.DISABLED` em 26.3
  e o `<clinit>` aplica com `ResourceLeakDetector.setLevel`; o mixin `ResourceLeakDetectorDisableConditionalMixin`
  do Krypton não mudaria nada (ele só respeita `-Dio.netty.leakDetection.level`).
- **alocação** — [`mixin/alloc/LightMapMixin.java`](metal/src/main/java/mcopt/metal/mixin/alloc/LightMapMixin.java)
  e [`own/OwnAlloc.java`](metal/src/main/java/mcopt/metal/own/OwnAlloc.java) são do render/chunk, não do netty.
  Do lado do pacote de chunk, quem encurta é
  [`mixin/chunk/PalettedContainerFactoryMixin.java`](metal/src/main/java/mcopt/metal/mixin/chunk/PalettedContainerFactoryMixin.java)
  (as paletas/containers que o pacote de chunk instancia), não o transporte.

## O que foi implementado e por quê

Uma fatia: **frames de entrada sem cópia** (evento `mcopt.absorb.krypton`).

| arquivo | mudança |
|---|---|
| [`mixin/Varint21FrameDecoderMixin.java`](metal/src/main/java/mcopt/metal/absorb/krypton/mixin/Varint21FrameDecoderMixin.java) | `@Redirect` do `ByteBuf.readBytes(I)` no fim de `Varint21FrameDecoder.decode` → `readRetainedSlice(length)` |
| [`mixin/CompressionDecoderMixin.java`](metal/src/main/java/mcopt/metal/absorb/krypton/mixin/CompressionDecoderMixin.java) | mesmo redirect no ramo `i == 0` de `CompressionDecoder.decode` (frame abaixo do threshold, vai sem comprimir) |
| [`KryptonMixinPlugin.java`](metal/src/main/java/mcopt/metal/absorb/krypton/KryptonMixinPlugin.java) | o plugin: system property + `isModLoaded("krypton")` |
| [`mcopt-absorb-krypton.mixins.json`](metal/src/main/resources/mcopt-absorb-krypton.mixins.json) | config `client`, `defaultRequire: 0` |

Por quê essas duas e não outras:

- **É onde a cópia ainda existe.** No vanilla 26.3 o splitter termina com `out.add(in.readBytes(length))`, e
  `ByteBuf.readBytes(int)` (netty 4.2.16, `AbstractByteBuf`) **aloca** do alocador e **copia** o frame; o
  decompressor repete a mesma coisa no ramo "não comprimido" — que é o dos pacotes pequenos, ou seja, a maioria.
  Sobra: 1 alocação + 1 memcpy por frame de entrada, e pacotes de chunk são dezenas de KB.
- **É Java puro, sem dependência nova.** Prefixo de 21 bits, retenção de buffer e refcount são netty puro.
- **O que NÃO foi feito do mesmo pacote:** o `decode` inteiro do Krypton (que também lê o prefixo de 21 bits no
  lugar de copiá-lo por um `helperBuf` de 3 bytes). Os dois redirects removem a parte que escala com o tamanho do
  pacote; o prefixo são ~10 acessos em L1 por frame, ruído — trocar por um parser próprio seria mais risco que
  ganho.
- **O que continua vanilla em `decode`:** prefixo lido pelo mesmo caminho, frame incompleto dá rewind e espera,
  comprimento zero lança `CorruptedFrameException`, `BandwidthDebugMonitor.onReceive` recebe a mesma contagem.
  Nada de semântica muda, só quem é dono do buffer.

## Como ligar

1. A config precisa estar **registrada no `fabric.mod.json`** (`"mcopt-absorb-krypton.mixins.json"` na lista
   `mixins`); sem essa linha o arquivo é inerte.
2. `-Dmcopt.absorb.krypton=true` na JVM, **ou** `mcopt.absorb.krypton=true` em `config/mcopt.properties`
   (`Profile.apply()` roda no `onLoad` do plugin, então a linha do arquivo vale). Nenhum perfil liga isso.
3. Log esperado: `mcopt-krypton: inbound frames are handed over as retained slices ...`. Se aparecer
   `not applied: the krypton mod is loaded`, o mod original está no pack e ele fica com a tarefa (e com a
   compressão nativa).

`required: false` + `defaultRequire: 0`: se um redirect não casar (mudança de versão do netty/MC), o mixin é
pulado com aviso e o vanilla roda — não derruba o jogo.

## Riscos

- **Buffer compartilhado.** A slice retida aponta para o buffer cumulativo do `ByteToMessageDecoder`. Isso é
  correto porque o pipeline entrega, consome e **libera** o buffer dentro do mesmo passo do event loop
  (`fireChannelRead` acontece antes de `discardSomeReadBytes`/`release` do cumulador). Se algum handler futuro
  guardar o `ByteBuf` para usar depois (assíncrono), a cópia do vanilla é que era a proteção. Hoje nenhum
  handler vanilla faz isso — o decodificador de pacote transforma o buffer em objetos na hora.
- **Não foi rodado no jogo** (regra da tarefa): o que está provado é que compila, que os alvos existem no jar
  26.3 (`javap`) e que o bind é soft-fail. A verificação de verdade é a de medição abaixo.
- **Nenhum efeito em fps.** O ganho é alocação e CPU no thread do netty; a 60 fps isso não aparece em frame time.
- **Cliente só.** Servidor não ganha nada (e não carrega, `environment: client`).
- **Vazamento de buffer** é o modo de falha clássico dessa mudança; `-Dio.netty.leakDetection.level=paranoid`
  reporta com stack trace se acontecer (é `DISABLED` no default).

## O que fica de fora

| item | tamanho | por que não |
|---|---|---|
| compressão/cipher nativos (velocity-native) | ~500 linhas + 2 deps + dylib JNI, LGPL | dep nova e assinatura/universal binary; ganho é do servidor |
| `decode` inteiro do Krypton (prefixo no lugar) | ~90 linhas | micro (~10 acessos L1/frame); risco desnecessário |
| `VarInt.getByteSize` tabela + `write` empacotado | ~40 linhas | caminho de **escrita**; cliente manda ~20 pacotes/s |
| `Utf8String.write` sem buffer temporário | ~15 linhas | idem; strings de comando/chat |
| `ServerEntity` `ImmutableList.of()`, `LegacyQueryHandler`, prepender | ~30 linhas | servidor ou escrita |
| `io.netty.allocator.maxOrder=9` | 1 linha | memória, não CPU; e é global do processo |

## Plano de medição A/B — um número: **MB/s alocados nos threads Netty**

O número que esta fatia muda é alocação, não fps. Duas corridas por braço, alternando a flag, todo o resto igual
(mesmo mundo/posição/servidor, RD 16, `-Dmcopt.lod=false`, sem shaders, 30 s medidos depois de 10 s parado):

1. `-XX:StartFlightRecording=filename=net.jfr,settings=profile` e
   `jfr print --events jdk.ObjectAllocationSample net.jfr`, somar `allocationSize` dos threads
   `Netty NIO#*`/`Netty Epoll*` por segundo. Alternativa: `asprof -e alloc -d 30 -f out.html <pid>`.
2. Cenário único, escolhido para ter volume: **agachar no spawn de um servidor cheio** (pacotes pequenos, o ramo
   do decompressor) **ou** atravessar chunks carregando (pacotes de chunk, o ramo do splitter).
3. Critério de aceite: queda de alocação nos threads Netty igual ao volume de bytes de entrada (de ~1-5 MB/s no
   servidor cheio a picos de dezenas de MB/s carregando chunks), com **zero** avisos de `LEAK:` e nenhuma
   desconexão em 10 min.
4. Checagem de segurança do refcount (uma vez, à parte): `-Dio.netty.leakDetection.level=paranoid` com a fatia
   ligada por 10 min; qualquer `LEAK:` no log reprova a fatia.

Se a queda de alocação for menor que o volume de entrada, o redirect não pegou: conferir o aviso do mixin no log.
