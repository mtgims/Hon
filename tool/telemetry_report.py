"""Summary of Hon Test telemetry files (JSON lines from lib/core/telemetry.dart)."""
import argparse
import collections
import json
import time

ap = argparse.ArgumentParser()
ap.add_argument('--since', type=float, default=0, help='only the last N minutes')
ap.add_argument('files', nargs='+')
a = ap.parse_args()
cut = (time.time() - a.since * 60) * 1000 if a.since else 0

rows = []
for f in a.files:
    for line in open(f, encoding='utf-8', errors='replace'):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if r.get('t', 0) >= cut:
            r['file'] = f.rsplit('/', 1)[-1]
            rows.append(r)
rows.sort(key=lambda r: r['t'])
if not rows:
    raise SystemExit('No telemetry yet.')


def when(r):
    return time.strftime('%H:%M:%S', time.localtime(r['t'] / 1000))


def where(r):
    return ' / '.join(x for x in (r.get('sec'), r.get('screen')) if x)


def pct(xs, q):
    xs = sorted(xs)
    return xs[round((len(xs) - 1) * q)] if xs else 0


by = collections.defaultdict(list)
for r in rows:
    by[r['type']].append(r)

starts = by['start']
print(f"{len(rows)} records, {when(rows[0])}–{when(rows[-1])}, {len(starts)} app starts"
      + (f", build {starts[-1].get('build')}" if starts else ''))

stalls = by['stall']
print(f"\n== UI thread stalls (≥40 ms): {len(stalls)}, {sum(s['ms'] for s in stalls) / 1000:.1f} s in all")
for s in sorted(stalls, key=lambda s: -s['ms'])[:15]:
    run = ', '.join(s.get('running', [])[:4]) + (f" +{len(s['running']) - 4}" if len(s.get('running', [])) > 4 else '')
    print(f"  {when(s)} {s['ms']:>5} ms  {where(s)}  after: {s.get('action', '')}" + (f"\n{'':>20}running: {run}" if run else ''))
ran = collections.Counter(x.rsplit(' ', 1)[0].split(' ')[0] for s in stalls for x in s.get('running', []))
if ran:
    print('  running during stalls:', ', '.join(f'{k} ×{v}' for k, v in ran.most_common(8)))
places = collections.Counter(where(s) for s in stalls)
if places:
    print('  stalls by page:', ', '.join(f'{k or "?"} ×{v}' for k, v in places.most_common(6)))

frames = by['frame']
print(f"\n== Slow frames (build or raster >16 ms): {len(frames)}")
pages = collections.defaultdict(list)
for f in frames:
    pages[where(f)].append(f)
for p, l in sorted(pages.items(), key=lambda x: -len(x[1]))[:8]:
    print(f"  {p or '?'}: {len(l)}, build p95 {pct([f['build'] for f in l], .95)} ms, raster p95 {pct([f['raster'] for f in l], .95)} ms, worst build {max(f['build'] for f in l)} ms")
secs = by['frames']
if secs:
    print('  worst seconds:')
    for s in sorted(secs, key=lambda s: -s['buildMax'])[:5]:
        print(f"    {when(s)} {where(s)}: {s['n']} frames, build p50 {s['build50']} / p95 {s['build95']} / max {s['buildMax']} ms, raster max {s['rasterMax']} ms")

print('\n== Work, by kind (ms)')
spans = collections.defaultdict(list)
for s in by['span']:
    spans[s['name']].append(s)
for n, l in sorted(spans.items(), key=lambda x: -sum(s['ms'] for s in x[1])):
    ms = [s['ms'] for s in l]
    errs = sum(1 for s in l if s.get('error'))
    print(f"  {n:<16} ×{len(l):<5} p50 {pct(ms, .5):>7.0f}  p95 {pct(ms, .95):>7.0f}  max {max(ms):>7.0f}" + (f"  {errs} failed" if errs else ''))
slow = sorted((s for s in by['span'] if s['name'].startswith('ext.')), key=lambda s: -s['ms'])[:8]
if slow:
    print('  slowest extension calls:')
    for s in slow:
        print(f"    {s['ms']:>7.0f}  {s['name']} {s.get('src')}" + (f"  ({s['error'][:60]})" if s.get('error') else ''))

print('\n== On the UI thread (≥2 ms), by kind (ms)')
syncs = collections.defaultdict(list)
for s in by['sync']:
    syncs[s['name']].append(s)
for n, l in sorted(syncs.items(), key=lambda x: -sum(s['ms'] for s in x[1])):
    ms = [s['ms'] for s in l]
    w = max(l, key=lambda s: s['ms'])
    extra = {k: v for k, v in w.items() if k not in ('t', 'us', 'type', 'sec', 'name', 'ms', 'file')}
    print(f"  {n:<10} ×{len(l):<5} total {sum(ms):>7.0f}  max {max(ms):>5.0f}  worst: {extra}")

mem = by['mem']
if mem:
    peak = max(mem, key=lambda m: m['rssMB'])
    print(f"\n== Memory: RSS {min(m['rssMB'] for m in mem)}–{peak['rssMB']} MB")
    print(f"  at the peak ({when(peak)}, {where(peak)}): images {peak['imagesMB']} MB / {peak['images']}")

if by['error']:
    print(f"\n== Errors: {len(by['error'])}")
    for e in by['error'][-8:]:
        print(f"  {when(e)} {where(e)}: {e['what'][:140]}")

print('\n== Pages visited:', ' → '.join(dict.fromkeys(f"{r.get('sec')}:{r['name']}" for r in by['screen']).keys()) or '-')
