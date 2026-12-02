# Um jar só: mcopt + os mods que você usaria ao lado

`tools/bundle_all.py` embute outros mods dentro do jar do mcopt pelo jar-in-jar do Fabric: o jogo carrega
97 mods a partir de **um** arquivo (testado nesta máquina: "Loading 97 mods", sem ids duplicados).

```bash
python3 tools/bundle_all.py --base dist/mcopt-0.3.0-alpha.2.jar --out dist/mcopt-all-mods.jar \
  <cada mod.jar>
```

O que vai dentro (licenças copiadas para `META-INF/licenses/<id>/`): BadOptimizations (ISC), DistantHorizons
(LGPL-3), ImmediatelyFast (LGPL-3), c2me (LGPL-3), cloth-config (LGPL-3), dynamic-fps (MIT), EntityCulling
(tr7zw Protective License), fabric-api (Apache-2.0), FerriteCore (MIT), Krypton (LGPL-3), MoreCulling (GPL-3).

**Não publique este bundle.** Várias dessas licenças (GPL-3, protective) não permitem redistribuir assim; ele
existe para instalação pessoal. Para publicação, distribua só o mcopt e deixe os outros como jars separados.

Fabric API vai embutido: um `fabric-api.jar` solto na pasta `mods` junto do bundle é id duplicado.

Para reverter: mova de volta o conteúdo de `mods-disabled/` para `mods/` e remova o bundle.
