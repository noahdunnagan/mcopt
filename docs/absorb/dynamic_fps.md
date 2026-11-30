# dynamic_fps (id `dynamic_fps`) — absorver? **sim, a parte de fps**

Decisão: absorver **só o comportamento de framerate** (janela desfocada e jogador idle), atrás de
`mcopt.absorb.dynamic_fps` (default **off**). Volume, estados gráficos, bateria, toasts, menu sem cap e
"ignore initial click" **não** foram absorvidos — são features de UI/config do mod original, não custo de frame
(detalhes em "Riscos e o que fica de fora").

A implementação são 3 classes Java + 1 config de mixin (nenhuma linha copiada do mod; escrito a partir do
bytecode e do comportamento observado). O mixin aplica **apenas** com a property ligada, **apenas** no cliente
e **apenas** se o `dynamic_fps` original não estiver carregado.

## O que o mod faz

Dynamic FPS 3.11.10 (juliand665/LostLuma, MIT, client-only, para MC 26.3) troca opções gráficas e de áudio
conforme o "estado de energia" da janela. Evidência: jar em
`/tmp/absorb-studies/dynamic_fps/src/META-INF/jars/dynamic-fps-3.11.10+minecraft-26.3.0-common.jar`; o
`fabric.mod.json` externo só tem o wrapper e o
`OptionsMixin`
(keybind), o resto está no jar comum. Os 5 fontes Vineflower do wrapper estão em
`/tmp/absorb-studies/dynamic_fps/src`; o jar comum foi lido com `javap`.

| estado | gatilho | default do `default_config.json` | fps efetivo |
|---|---|---|---|
| `FOCUSED` | janela focada, sem idle | — | limite do jogo |
| `HOVERED` | mouse sobre a janela, outro app focado | `frame_rate_target: 60` | 60 |
| `UNFOCUSED` | janela desfocada e visível | `frame_rate_target: 1` | 15 (piso do mixin) |
| `INVISIBLE` | janela minimizada/iconified | `frame_rate_target: 0` | 15 (piso) e **pula** desenho |
| `UNPLUGGED` | na bateria (opcional) | vsync on | vsync |
| `ABANDONED` | focado, sem atividade há `idle.timeout` (300 s) | `frame_rate_target: 10` | 15 (piso) |

O mecanismo de fps é um `@Inject` em `FramerateLimitTracker.getFramerateLimit` (RETURN): para qualquer
estado ≠ `FOCUSED`, devolve `max(frame_rate_target, 15)`; para `FOCUSED` com condição `VANILLA` deixa o
vanilla decidir (nos outros modos devolve o alvo do jogo/menu e implementa o "menu sem cap" opcional).
Além disso o `MinecraftMixin` pula quadros quando o alvo é < 15
(checa o render a cada 1/15 s, desenha na razão do alvo; 0 = nunca desenha) e chama
`FramerateLimiter.limitDisplayFPS(15)` para o loop acordar. Estados vêm de eventos SDL
(`SDL_GetWindowFlags` + `SDL_EVENT_WINDOW_*`); idle vem de eventos de input SDL + posição/olhar do
jogador a cada tick (`IdleHandler.checkPlayerActivity`).

O resto do mod: multiplicadores de volume (unfocused 0.25, invisible 0) com transição suave, estado gráfico
(`DEFAULT/REDUCED/MINIMAL` salva/restaura opções), integração com bateria (lib `battery`), indicador de
bateria no HUD, toasts, menu sem cap (até 250/260 fps), ignorar o primeiro clique ao focar, entrada FPS no
F3 e um bugfix de `BlockableEventLoop`.

### O que o mcopt já cobre

O caminho de fps do jogo é curto e o mcopt já pendura dois caps nele, além do próprio limiter:

1. `Minecraft.runTick` guarda `FramerateLimitTracker.getFramerateLimit()` em
   `GameRenderState.framerateLimit` e, depois do frame, se o limite < 260, chama
   `FramerateLimiter.limitDisplayFPS(limite)` (bytecode de 26.3).
2. [`FramerateLimiterMixin`](../../metal/src/main/java/mcopt/metal/mixin/FramerateLimiterMixin.java#L22)
   substitui o park-then-spin do vanilla por um único `FrameWait.sleep` preciso (macOS não atrasa o timer);
   vale para **todo** cap: opção de fps, menus, AFK e minimizado (ver
   [`FrameWait`](../../metal/src/main/java/mcopt/metal/FrameWait.java#L4)).
3. [`EdgeCap`](../../metal/src/main/java/mcopt/metal/EdgeCap.java#L58) e
   [`LoadingFpsMixin`](../../metal/src/main/java/mcopt/metal/mixin/cpu/LoadingFpsMixin.java#L19) já fazem
   `min()` no RETURN de `getFramerateLimit`; o nosso mixin é um terceiro. Qualquer combinação deles continua
   sendo o menor limite.

O vanilla 26.3 também já cobre parte do Dynamic FPS em `getThrottleReason()` (bytecode): 10 fps se a
janela está iconified **ou** (desfocada **e** fullscreen exclusivo); 60 fps fora de level (menu); e
`inactivityFpsLimit` (default **AFK** em 26.3) já dá `min(limite, 30)` após 60 s sem input, 10 após
10 min — inclusive com a janela desfocada mas visível. Ou seja: idle **não** é um buraco no default;
30 fps após 1 min e 10 após 10 min já acontecem sem mod nenhum.

O buraco real que o Dynamic FPS preenche é o **curto prazo do desfocado**: nos primeiros 60 s sem
input o vanilla ainda roda no limite cheio (tipicamente centenas de fps), e é exatamente aí que o
render de fundo queima GPU à toa. Depois disso o AFK do vanilla já cai para 30/10, e o nosso `min()`
não tem como baixar mais que 15 antes dos 10 min.

O mcopt não tinha nada de foco/idle: o único uso de estado de janela era
[`MetalDevice.createSurface`](../../metal/src/main/java/mcopt/metal/MetalDevice.java#L96), que ignora o
`BooleanSupplier isIconified` do backend. Não há hook de input, nem relógio de idle.

## O que foi implementado

| arquivo | papel |
|---|---|
| [`absorb/dynamic_fps/DynamicFps.java`](../../metal/src/main/java/mcopt/metal/absorb/dynamic_fps/DynamicFps.java) | decide o limite: foco, idle, min(), log |
| [`absorb/dynamic_fps/DynamicFpsMixinPlugin.java`](../../metal/src/main/java/mcopt/metal/absorb/dynamic_fps/DynamicFpsMixinPlugin.java) | gate: property + cliente + `dynamic_fps` ausente |
| [`absorb/dynamic_fps/mixin/DynamicFpsMixin.java`](../../metal/src/main/java/mcopt/metal/absorb/dynamic_fps/mixin/DynamicFpsMixin.java) | `getFramerateLimit` (RETURN) e `onInputReceived` (HEAD) |
| [`resources/mcopt-absorb-dynamic_fps.mixins.json`](../../metal/src/main/resources/mcopt-absorb-dynamic_fps.mixins.json) | config do mixin (registrar com `tools/wire_absorb.py`) |

### Comportamento (defaults)

- **Desfocado**: `min(limite do jogo, 15)`. Inclui menu, loading, multiplayer e singleplayer; se o
  vanilla já estiver em 10 (minimizado), continua 10 — nunca sobe.
- **Idle**: focado, dentro de um level, sem input e sem mudança de posição/olhar por 300 s →
  `min(limite, 15)`. Fora de level o idle não se aplica; o menu segue o vanilla (60 até 60 s, depois o AFK do vanilla). Como o vanilla já
  está em 30 fps nesse ponto (AFK, 60 s), o efeito prático do default é **15 fps entre 300 s e 600 s**;
  depois disso o LONG_AFK do vanilla (10) vence o nosso `min()` — de propósito: não levantamos o cap
  do jogo. Quem quiser idle mais cedo/forte ajusta `idleSeconds`/`idleFps`.
- **Restauração**: o limite é recalculado do zero a cada frame, então voltar o foco (ou mexer o
  mouse/tecla) devolve o limite normal já no próximo `getFramerateLimit`. O atraso máximo é um frame
  limitado — **66 ms** a 15 fps. Nada de timer, thread ou evento assíncrono.
- **Atividade**: o hook `onInputReceived` (tecla, mouse, scroll) do próprio jogo + comparação
  frame-a-frame de `getX/Y/Z` e `getYRot/getXRot` do jogador. Assim segurar W, cair ou ser levado por
  água **não** conta como idle; ficar parado e olhando fixo conta. Entrar/sair de um level, trocar de
  jogador e recuperar o foco zeram o relógio de idle.
- **Sem alocação** por frame: só leituras escalares e branches. Com a feature desligada (default) o mixin
  não é aplicado, então o custo é zero.
- A property é lida **uma vez** no class-init; mudar exige reiniciar o jogo.

## Como ligar

Na linha de comando do launcher:

```
-Dmcopt.absorb.dynamic_fps=true
```

Ou em `config/mcopt.properties` (o [`Profile.apply()`](../../metal/src/main/java/mcopt/metal/Profile.java#L37)
roda no class-init do plugin, então a chave no arquivo vale):

```properties
mcopt.absorb.dynamic_fps=true
# opcionais, estes são os defaults
mcopt.absorb.dynamic_fps.unfocusedFps=15   # 0 desliga o cap de desfocado
mcopt.absorb.dynamic_fps.idleFps=15        # 0 desliga o cap de idle
mcopt.absorb.dynamic_fps.idleSeconds=300   # 0 desliga o cap de idle
mcopt.absorb.dynamic_fps.log=true          # uma linha por transição de estado
```

O config `mcopt-absorb-dynamic_fps.mixins.json` precisa estar na lista `"mixins"` do
`fabric.mod.json`; **até o registro, nada disto roda**. O
[`tools/wire_absorb.py`](../../tools/wire_absorb.py) faz isso para todo `mcopt-absorb-*.mixins.json`
(idempotente; rode sem `--check` depois de todos os agentes entregarem).

Com `log=true`, cada mudança de estado imprime uma linha `mcopt-dynamicfps: ...`; se nenhuma linha
aparecer após desfocar a janela, o config não está registrado ou a flag não pegou.

Se o `dynamic_fps` original estiver em `mods/`, o plugin desliga o nosso e loga
`[mcopt] absorb: dynamic_fps is installed, mcopt's dynamic_fps stays off` — os dois juntos só
empilhariam dois `min()` e duas configurações para a mesma coisa. Client-only: o config está em
`"client"` e o plugin confere `EnvType.CLIENT` e `FabricLoader.isModLoaded("dynamic_fps")`.

## Riscos e o que fica de fora

- **Não foi rodado no jogo.** A validação desta entrega é `:metal:compileJava` + conferência do alvo
  contra o jar de 26.3 (`javap`: `getFramerateLimit()`, `onInputReceived()` e o campo
  `Window.focused`/`isFocused()` existem). O primeiro teste em jogo precisa confirmar os logs de
  transição; o comportamento de foco do macOS é o do SDL que o 26.3 usa (a superfície do Metal recebe o
  handle da janela em `createSurface(windowHandle, isIconified)`).
- `defaultRequire: 0`: se um update renomear `getFramerateLimit`/`onInputReceived`, o mixin não derruba
  o jogo; o pior caso é a feature não fazer nada (e o idle cair para "só mudança de pose"). O mixin do
  Dynamic FPS original usa `defaultRequire: 1` e quebraria; o nosso é deliberadamente tolerante.
- **Hovered não existe**: cursor sobre a janela com outro app focado = desfocado = 15 fps. É o default
  útil do Dynamic FPS efetivo (15), mas quem deixa a janela visível de canto enquanto trabalha pode
  preferir 30/60 — dá para setar `unfocusedFps`; distinguir hover exigiria `SDL_GetWindowFlags` por
  frame ou um observador de eventos, e não foi pedido.
- **Não há frame skip**: pagamos o cap com o render rodando a 15 fps, não com menos draws. O caminho do
  Dynamic FPS original (`frame_rate_target < 15` → pula desenho, chega a 1 fps/0 fps) só faz sentido com
  o `checkForRender` dele; não foi copiado. Para economizar mais, o próximo passo é pular frames, não
  baixar `unfocusedFps` abaixo de 5 (a resposta ao refocus vira ~200 ms a 5 fps).
- **Volume/áudio não muda** (o original abaixa master para 0.25/0.0 quando desfocado/invisível). Isso é
  feature de UX, não fps; e o mixer do mcopt não tem hook de volume.
- **Estados gráficos, bateria, toasts, menu sem cap, ignore-initial-click** ficam fora: dependem de
  config/UI/bateria que o mcopt não tem. O menu sem cap é o candidato mais fácil se alguém quiser (é só
  outro branch no mesmo mixin).
- **Idle depende de input/pose do cliente**: gamepad (se o 26.3 aceitar) provavelmente não chama
  `onInputReceived`, então o jogador de controle pode ser considerado idle; o vanilla AFK tem o mesmo
  ponto cego. Movimento sem input (esteira, barco, queda) conta como ativo de propósito.
- **O idle do vanilla já existe e é mais forte a longo prazo** (30 fps aos 60 s, 10 aos 10 min, default
  AFK em 26.3): o nosso default de 15 fps só ocupa a janela de 300-600 s, nunca *sobe* o limite do jogo e
  não toca na opção do usuário. Se o objetivo for economizar mais no idle, o caminho é `idleSeconds`
  menor / `idleFps` menor, ou desligar o AFK vanilla — não reimplementar o relógio dele. Na medição,
  os primeiros 60-300 s do desfocado são a janela útil; depois de 10 min o A/B tende a zero porque o
  vanilla já está em 10 fps.
- **Singleplayer pausa ao perder foco** (default do jogo): a medição de "desfocado" mistura o pause do
  SP com o cap; para isolar, use multiplayer/LAN ou `pauseOnLostFocus:false` no `options.txt`.
  O cap de idle só roda com o jogo focado, então o pause não interfere nele.
- **F3/fps HUD** mostram o fps limitado (é o valor real do frame), e o gráfico de debug fica limitado
  junto — esperado.
- **Licença**: o mod é MIT; aqui não há código copiado, só o comportamento (nomes de estado e defaults
  citados para comparação). Nenhum jar/asset do Dynamic FPS entra no mcopt.

## Plano de medição A/B

**Número: Δ mediano de potência de GPU (mW) com a janela desfocada por 60 s, A = feature off (default) vs
B = feature on, e o fps focado de A vs B (não pode cair).** Secundário: tempo de restauração ao focar
(≤ 1 frame limitado) e o idle após o timeout.

Setup (uma variável por rodada):

- Instância de bench do [docs/metal4-bench.md](../metal4-bench.md), `profile=indie`, VSync off, Max
  Framerate Unlimited, mesmo mundo/posição/hora, RD 16, sem outros mods; `log=true` nas duas rodadas
  (a linha de transição é a prova do estado; não muda o fps).
- **Para isolar o desfocado do pause do singleplayer**, use um mundo multiplayer/LAN ou
  `pauseOnLostFocus:false` no `options.txt`. Em singleplayer normal, perder foco pausa o jogo e a
  diferença A/B fica subestimada.
- A = `mcopt.absorb.dynamic_fps` ausente/false. B = true. Alternar A/B/A/B/A (3 amostras por lado), 60 s
  cada, janela desfocada por clique em outra janela do Finder (janela do jogo visível, não minimizada).
- Potência: `sudo powermetrics --samplers gpu_power,cpu_power -i 1000 -n 60 > /tmp/ab-A1.power` durante
  os 60 s; mediana de "GPU Power"/"CPU Power" das 60 amostras (primeiros 5 s descartados). Anote também
  `pmset -g` / energia do Activity Monitor como segunda opinião. **Meça os primeiros 60 s do desfocado**:
  depois disso o AFK do vanilla já está em 30 e o ganho do B encolhe (aos 10 min os dois chegam a 10).
  Para o idle, repita com `-Dmcopt.absorb.dynamic_fps.idleSeconds=15`, parado e sem tocar em nada por
  30 s (antes do AFK vanilla, então o log mostra o nosso cap).
- Focado: 60 s no mesmo ponto, fps do contador do mcopt (canto superior esquerdo; F1 esconde). A e B
  devem coincidir dentro do ruído (critério: |Δ mediano| ≤ 2%); a linha `focused, no cap` confirma que
  não há cap indevido.
- **Restauração**: com `log=true`, clicar de volta na janela e conferir na hora a linha
  `focused, no cap`; o fps do contador volta ao valor anterior. O limite superior teórico é 66 ms
  (um frame a 15 fps) + despacho do evento; se quiser medir, uma gravação de tela a 120 fps do contador
  ou marcar o timestamp no `latest.log` (System.out pode não ter timestamp; nesse caso use o vídeo).
- Idle (default 300 s é longo para teste): rode uma vez com `idleSeconds=15`, fique parado sem mover o
  mouse; após ~15 s o log deve dizer `idle, capped at 15 fps`; ande com W por 20 s **sem mexer o mouse**
  e confirme que **não** entra em idle (pose muda); pare e espere de novo para ver entrar. Sem
  `idleSeconds=15`, o teste honesto é comparar 60-300 s com o AFK vanilla (A já está em 30).
- Critério de aceite: B reduz a potência de GPU desfocado de forma clara (esperado: queda grande, já que
  o render cai de ~centenas de fps para 15; o limite prático é o custo fixo de tick/render do frame),
  **sem** regressão de fps focado; restauração dentro de um frame; idle entrando e saindo como acima.
  Se o focado cair, o suspeito é o custo do mixin (6 leituras + branches/frame) ou o cap de idle ativo
  por engano — o log mostra qual.