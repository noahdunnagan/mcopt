#!/usr/bin/env python3
"""One jar that carries the other mods: mcopt-metal + META-INF/jars/<each mod>, nested through Fabric's jar-in-jar.

  tools/bundle_all.py --base metal.jar --out OUT.jar JAR...

Each nested jar is stored (not deflated), listed in the outer fabric.mod.json's "jars", and its licence files are copied
to META-INF/licenses/<slug>/. For a personal install only: some of these mods (GPL, protective licences) may not be
redistributed bundled like this, so do not publish the result.
"""
import argparse, io, json, os, re, zipfile

LIC = re.compile(r'^(META-INF/)?(LICEN[CS]E|COPYING|NOTICE)[^/]*$', re.I)


def slug(name):
    s = re.sub(r'[^a-z0-9]+', '-', name.lower()).strip('-')
    return s[:40]


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--base', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('jars', nargs='+')
    a = p.parse_args()

    nestled, licences = [], {}
    for path in a.jars:
        data = open(path, 'rb').read()
        with zipfile.ZipFile(path) as z:
            names = z.namelist()
            meta = json.loads(z.read('fabric.mod.json').decode('utf-8')) if 'fabric.mod.json' in names else {}
            for n in names:
                if LIC.match(n):
                    licences[f'META-INF/licenses/{slug(meta.get("id", os.path.basename(path)))}/{os.path.basename(n)}'] = z.read(n)
            nestled.append((os.path.basename(path), data, meta.get('id', '?')))

    with zipfile.ZipFile(a.base) as src:
        meta = json.loads(src.read('fabric.mod.json').decode('utf-8'))
        existing = meta.get('jars', [])
        meta['jars'] = existing + [{'file': f'META-INF/jars/{name}'} for name, _, _ in nestled]
        out = a.out + '.part'
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as o:
            for info in src.infolist():
                if info.filename == 'fabric.mod.json':
                    continue
                o.writestr(info, src.read(info.filename))
            o.writestr('fabric.mod.json', json.dumps(meta, indent='\t') + '\n')
            for name, data, _ in nestled:
                o.writestr(zipfile.ZipInfo(f'META-INF/jars/{name}', (1980, 2, 1, 0, 0, 0)), data, compress_type=zipfile.ZIP_STORED)
            for path, data in sorted(licences.items()):
                o.writestr(zipfile.ZipInfo(path, (1980, 2, 1, 0, 0, 0)), data, compress_type=zipfile.ZIP_DEFLATED)
        os.replace(out, a.out)
    print(a.out)
    for name, _, mid in nestled:
        print('  nested:', mid, '->', name)


if __name__ == '__main__':
    main()
