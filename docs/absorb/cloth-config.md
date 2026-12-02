# cloth-config (id `cloth-config`) — absorver? **não**

Decisão: **não absorver; nenhum código foi escrito**. O mod é uma biblioteca de _telas_ de config
(API que outros mods compilam contra), não uma feature. O mcopt não tem tela de config, e a config
dele — arquivo + perfis — cobre os casos sem um restart a mais. Evidência abaixo.

## O que o mod faz

`Cloth Config v26.3` (shedaniel, LGPL-3). Duas metades, ambas de biblioteca:

| parte | conteúdo |
|---|---|
| `me.shedaniel.clothconfig2.api` | toolkit de widgets para tela de config: `ConfigBuilder`, `ConfigEntryBuilder`, sliders, dropdowns, `TextField`, categorias, abas, scroll (`ScrollingContainer`), tooltips, `ConfigScreen` |
| `me.shedaniel.autoconfig` | config declarativa por anotação (`@Config`, `@ConfigEntry`) + serializadores (`GsonConfigSerializer`, `YamlConfigSerializer`, `Toml4jConfigSerializer`, `JanksonConfigSerializer`, `PartitioningSerializer`) e `GuiRegistry`/`DefaultGuiProviders`, que viram os campos em widgets |

Tamanho (fontes Vineflower em `/tmp/absorb-studies/cloth-config/src`): **324 arquivos, ~38k linhas** —
147 arquivos próprios (20.071 linhas) + 176 sombreados (`jankson`, `snakeyaml`, `toml4j`, 17.894
linhas); ~4 MB de classes extraídas. O `fabric.mod.json` declara `provides: ["cloth-config2"]` (o id que
os outros mods põem em `depends`), um `accessWidener` que abre `Button.onPress` e `KeyMapping.key`, e um
jar aninhado (`META-INF/jars/basic-math-0.6.1.jar`). **Não tem mixin nenhum**; o único entrypoint
`client` é demo (`ExampleInits::exampleCommonInit`, registra `ExampleConfig` com
`DummyConfigSerializer` — não escreve arquivo).

O produto é a **API**: um mod que depende de `cloth-config` chama `me.shedaniel.clothconfig2.api.*` e
espera o id `cloth-config2`.

## O que o mcopt já cobre

A config do mcopt **não é GUI** — é arquivo + perfis, em [Profile.java](../../metal/src/main/java/mcopt/metal/Profile.java):

- `Profile.apply()` ([Profile.java:37](../../metal/src/main/java/mcopt/metal/Profile.java)) roda no
  primeiro estágio de todo plugin de mixin, antes de qualquer classe nossa ler uma flag.
- `applyFlags()` (:82): carrega `/mcopt/profiles/<nome>.properties`
  ([indie](../../metal/src/main/resources/mcopt/profiles/indie.properties) é o default,
  [recommended](../../metal/src/main/resources/mcopt/profiles/recommended.properties),
  [alpha](../../metal/src/main/resources/mcopt/profiles/alpha.properties)), sobrepõe os `mcopt.*` de
  `config/mcopt.properties` (o usuário vence o perfil) e deixa `-D` da linha de comando vencer os dois;
  loga `set ...` e `kept from the command line: ...`.
- `writeDefault()` (:168) escreve o arquivo comentado no primeiro launch; o
  [README.md](../../README.md) (linha 34) e o RELEASE-README apontam para ele.
- `tier()` + `SMALL_OUT` (:31, :126): tira flags que não cabem em GPU/VRAM pequena.
- O cloth-config em si **já viaja como dependência separada**: [../one-jar.md](../one-jar.md) (linha 12) e
  [bundle_all.py](../../tools/bundle_all.py) embutem o jar dele (com a licença LGPL-3 copiada) para os
  mods que precisam dele.

Conferido que não existe GUI nossa hoje: `grep -rn 'Button\|setScreen\|OptionsScreen' metal/src/main/java`
só acha `PlatformCheck` (árvore de erro do Fabric) e mixins de `Options`/loading — nenhuma tela.

## Por que não absorver

1. **Não dá para fatiar.** O valor está na API pública e nos widgets. Absorver meia dúzia de classes
   para dentro de `mcopt.metal.absorb...` produz código morto: nenhum mod consegue chamar um pacote que
   não é `me.shedaniel.*`, e não temos tela que use os widgets.
2. **Absorver inteiro é manter um fork da lib, não absorver uma função**: 324 arquivos/38k linhas +
   accessWidener + o `basic-math` aninhado, e ainda assim teríamos de reproduzir a mesma API **e** o id
   `cloth-config2` para servir os mods que dependem dele.
3. **Licença.** É LGPL-3; copiar o fonte para dentro de um mod Apache-2.0 cria obra derivada. Manter o
   jar separado (como hoje) preserva a fronteira.
4. **Zero ganho de performance.** Sem mixins: nada a tirar do hot path. O custo real de embutir é o
   entrypoint demo no boot (medível, abaixo) e o tamanho do jar — não frame time.
5. **Uma tela de config não economizaria nada.** As flags são lidas em class-init/plugin de mixin
   (static final / `System.getProperty` no carregamento); mudar qualquer uma exige reiniciar o jogo de
   qualquer jeito — uma GUI que editasse o arquivo só adicionaria 200+ linhas de widget contra mappings
   que não dá para validar sem rodar o Minecraft.

## O que foi implementado

Nada — e **de propósito**. Não criei `mcopt-absorb-cloth-config.mixins.json` nem plugin: sem mixin não há
o que registrar, e [wire_absorb.py](../../tools/wire_absorb.py) não espera nada deste módulo. A flag
`-Dmcopt.absorb.cloth-config=true` **não é lida** (não existe plugin, nem comportamento atrás dela). Este
doc é a entrega.

## Como ligar

Não se liga. Config do mcopt continua em `config/mcopt.properties`
(`profile=indie|recommended|alpha|none`, ou `-Dmcopt.profile=...`), e o cloth-config continua como jar
separado (ou embutido pelo bundle) para os mods que dependem dele.

## Riscos e o que fica de fora

- **Embutir o cloth-config mantém o entrypoint demo** (registra `ExampleConfig` em memória no boot). Se a
  medição abaixo mostrar custo, o conserto é no bundle (`bundle_all.py`: tirar o `entrypoints` do jar
  embutido), não absorver.
- **Fora de escopo:** integrar uma tela de config (de qualquer origem) ao jogo. Não foi pedido, exigiria
  rodar o Minecraft para validar e/ou expor as flags como valores tipados — um refactor de `Profile` e
  de todos os leitores de flag, ordens de grandeza maior que este módulo.
- O brief dizia que o mcopt tem menu próprio de config: **não tem**; a config é o arquivo + perfis
  (evidência acima). Se um menu for criado depois, a peça reaproveitável do cloth-config é o
  `ConfigBuilder`/widgets — como dependência opcional de desenvolvimento, nunca copiado.

## Plano de medição A/B (um número)

**Número: Δ mediano (ms) do uptime da JVM no carregamento da tela de título, com `cloth-config` em
`mods/` (B) e sem ele (A).**

- Instrumento: `-Xlog:class+load=info:file=boot.txt:uptimemillis` nos argumentos da JVM (JDK 25; cada
  classe carregada vira uma linha com o uptime em ms). Por boot:
  `grep -m1 'net.minecraft.client.gui.screens.*Title' boot.txt` → o ms. Fallback de âncora se a classe
  mudar de nome: `net.minecraft.client.Minecraft` (mesmo grep nos dois lados).
- Instância `bench/mcopt` (a mesma do [../metal4-bench.md](../metal4-bench.md)), `profile=indie`,
  `config/mcopt.properties` congelado, mais nada mudando entre rodadas.
- A = `mods/` **sem** o jar do cloth-config, e sem os jars que declaram `depends: cloth-config` (para
  `mods-disabled/`, senão o Fabric aborta); B = com ele. **5 boots frios por lado, alternando** A/B/A/B…
  e a mediana de cada lado.
- Critério: **|Δ mediano| < 100 ms ⇒ nada a absorver** (confirma "sem mixins, sem custo de frame"); se
  vier ≥ 100 ms e o culpado for o entrypoint demo, o conserto é o bundle.

Previsão: ~0 ms de diferença no jogo — o único custo é o class-load do demo entrypoint (dezenas de ms no
pior caso, abaixo do critério). Se der um Δ grande, é sinal de que o entrypoint demo merece sair do jar
embutido.
