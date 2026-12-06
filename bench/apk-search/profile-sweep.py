#!/usr/bin/env python3
"""What profile-sweep.sh measured: the lookup on each stage and each kind of
guest memory, and each ratio asked for.

usage: profile-sweep.py OUT NUM/DEN...     an arm is STAGE-KIND, e.g. p347-words64

A run's first lookup and the mean of its later two. Odd sweeps ran the arms in
the order given to the sweep and even sweeps backwards: a ratio is reported
for the sweeps where its denominator ran first and for the others.
"""
import glob
import os
import re
import statistics
import sys

out = sys.argv[1]
runs, loads, order = {}, [], []
for f in sorted(glob.glob(out + '/[0-9]*-*.txt')):
    i, arm = os.path.basename(f)[:-4].split('-', 1)
    t = open(f).read()
    look = [float(x) for x in re.findall(r'lookup \d ([\d.]+) s', t)]
    loads += [float(x) for x in re.findall(r'load_(?:start|end)=[\d.]+ ([\d.]+)', t)]
    ready = re.search(r'ready_ms=(\d+)', t)
    if len(look) == 3:
        runs[(int(i), arm)] = (look[0], statistics.mean(look[1:]), int(ready.group(1)))
        if int(i) == 1:
            order.append((os.path.getmtime(f), arm))
order = [a for _, a in sorted(order)]
print(f'5-minute load over all runs: {min(loads)} to {max(loads)}')
for arm in order:
    v = [r for (i, a), r in runs.items() if a == arm]
    print(f'{arm}: n={len(v)} first lookup {min(x[0] for x in v):.2f} to {max(x[0] for x in v):.2f} s, '
          f'later {min(x[1] for x in v):.2f} to {max(x[1] for x in v):.2f} s '
          f'(median {statistics.median(x[1] for x in v):.2f}), '
          f'ready {min(x[2] for x in v)} to {max(x[2] for x in v)} ms')
for pair in sys.argv[2:]:
    num, den = pair.split('/')
    sweeps = sorted({i for (i, a) in runs if a == num and (i, den) in runs})
    den_first = [i for i in sweeps if (order.index(den) < order.index(num)) == (i % 2 == 1)]
    num_first = [i for i in sweeps if i not in den_first]
    for name, k in (('first lookup', 0), ('later lookups', 1)):
        r = lambda idx: statistics.median(runs[(i, num)][k] / runs[(i, den)][k] for i in idx)
        print(f'{pair} {name}: {den} first {r(den_first):.3f} (n={len(den_first)}) / '
              f'{num} first {r(num_first):.3f} (n={len(num_first)})')
for f in sorted(glob.glob(out + '/load-*.txt')):
    ms = [float(x) for x in re.findall(r'unit_load_ms=([\d.]+)', open(f).read())]
    size = re.search(r'bytes=(\d+)', open(f).read())
    if ms:
        print(f'{os.path.basename(f)[5:-4]}: unit load {min(ms):.0f} to {max(ms):.0f} ms '
              f'(median {statistics.median(ms):.0f}), {size.group(1)} bytes')
