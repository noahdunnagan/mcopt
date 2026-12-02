#!/usr/bin/env python3
"""Registra os mixin configs do pacote absorb no fabric.mod.json (idempotente).

  tools/wire_absorb.py [--check]

Cada metal/src/main/resources/mcopt-absorb-*.mixins.json vira uma entrada na lista "mixins" do
fabric.mod.json. Rode depois de os subagentes entregarem; --check só reporta o que falta.
"""
import glob, json, os, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
meta_path = os.path.join(root, 'metal/src/main/resources/fabric.mod.json')
resource_dir = os.path.join(root, 'metal/src/main/resources')

with open(meta_path, encoding='utf-8') as f:
    meta = json.load(f)

configs = sorted(os.path.basename(p) for p in glob.glob(os.path.join(resource_dir, 'mcopt-absorb-*.mixins.json')))
mixins = [m for m in meta.get('mixins', []) if not (isinstance(m, str) and m.startswith('mcopt-absorb-'))]
missing = [c for c in configs if c not in mixins]
extra = [m for m in meta.get('mixins', []) if isinstance(m, str) and m.startswith('mcopt-absorb-') and m not in configs]

if '--check' in sys.argv:
    print(f'configs: {len(configs)}; a registrar: {missing or "nada"}; entradas órfãs: {extra or "nenhuma"}')
    raise SystemExit(0)

meta['mixins'] = mixins + configs
with open(meta_path, 'w', encoding='utf-8') as f:
    json.dump(meta, f, indent='\t', ensure_ascii=False)
    f.write('\n')
print(f'registrados {len(configs)} configs:', ', '.join(configs) or '(nenhum)')
