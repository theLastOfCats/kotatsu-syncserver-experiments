#!/usr/bin/env python3
"""Summarize complete, comparable matrix runs without averaging percentiles together."""
import argparse
from collections import defaultdict
import json
from statistics import median


from matrix import APPS, DEFAULT_APPS

DISPLAY = {
    'go': 'Go · `net/http`',
    'csharp': 'C# · ASP.NET Core JIT',
    'csharp-aot': 'C# · ASP.NET Core NativeAOT',
    'kotlin': 'Kotlin · Ktor Netty JIT',
    'kotlin-aot': 'Kotlin · Ktor Netty Native Image',
    'kotlin-cio': 'Kotlin · Ktor CIO JIT',
    'kotlin-cio-aot': 'Kotlin · Ktor CIO Native Image',
    'axum': 'Rust · Axum',
    'crystal': 'Crystal · `HTTP::Server`',
    'elixir': 'Elixir · Plug/Bandit',
}
ORDER = [app for app in DISPLAY if app in APPS]


def report(paths, apps):
    groups = defaultdict(list)
    profile = None
    trials = set()
    for path in paths:
        with open(path) as inp:
            for line in inp:
                row = json.loads(line)
                mode = row['mode']
                if mode not in ('load', 'memory'):
                    raise ValueError(f'{path}: expected load or memory results')
                settings = row['load']['settings']
                # The ephemeral listening port is not part of the workload.
                settings = {k: v for k, v in settings.items() if k != 'base_url'}
                affinity = row['cpu_affinity'].copy()
                db_cpu_key = 'mariadb' if row['database'] == 'mariadb' else 'mysql'
                affinity['database'] = affinity.pop(db_cpu_key)
                current = (mode, settings, affinity, row.get('sample_interval_ms'),
                           row.get('idle_seconds'), row.get('after_sync_seconds'))
                if profile is not None and current != profile:
                    raise ValueError('cannot mix load profiles or affinity settings')
                profile = current
                key = row['app'], row['database']
                stamp = (*key, row['trial'])
                if stamp in trials:
                    raise ValueError(f'duplicate trial {stamp}')
                trials.add(stamp)
                groups[key].append(row)
    expected = {(app, db) for app in apps for db in (('mariadb',) if app == 'reference' else ('sqlite', 'mysql'))}
    if set(groups) != expected:
        raise ValueError(f'unexpected or missing app/database pairs: {sorted(expected ^ set(groups))} (select with --apps)')
    if len({tuple(sorted(r['trial'] for r in rows)) for rows in groups.values()}) != 1:
        raise ValueError('different sets of trials')
    if profile[0] == 'memory':
        print('Process RSS in MiB, median across trials. Sync peaks are sampled, not lifetime high-water marks.')
        print('| App | DB | App idle | App sync peak | App after sync | DB idle | DB sync peak | DB after sync |')
        print('|---|---|---:|---:|---:|---:|---:|---:|')
        for (app, db), rows in sorted(groups.items()):
            cells = [app, db]
            for name in ('app', db):
                for phase in ('idle', 'sync_sampled_peak', 'after_sync'):
                    if name == 'sqlite':
                        cells.append('—')
                    else:
                        cells.append(f'{median(r["rss_kib"][phase][name] for r in rows) / 1024:.1f}')
            print('| ' + ' | '.join(cells) + ' |')
        return
    print('Operations/s and p95 milliseconds: median of independent trial statistics, not pooled p95.')
    print('| App | DB | History changed ops/s · p95 ms | History replay ops/s · p95 ms | Favourites GET+POST ops/s · p95 ms | App peak RSS MiB | DB peak RSS MiB |')
    print('|---|---|---:|---:|---:|---:|---:|')
    for (app, db), rows in sorted(groups.items()):
        cells = [app, db]
        for name in ('history_changed', 'history_replay', 'favourites_exchange'):
            operations = [r['load']['operations'][name] for r in rows]
            rps = median(o['throughput_ops_per_sec'] for o in operations)
            p95 = median(o['p95_ms'] for o in operations)
            cells.append(f'{rps:.1f} · {p95:.1f}')
        mem = [r['sampled_peak_rss_kib'] for r in rows]
        cells.extend(f'{median(m[p] for m in mem) / 1024:.0f}' if p != 'sqlite' else '—' for p in ('app', db))
        print('| ' + ' | '.join(cells) + ' |')


def report_scaling(paths, apps):
    """README scaling tables: same rows grouped by app core count."""
    groups = defaultdict(list)
    trials = set()
    profile = None
    for path in paths:
        with open(path) as inp:
            for line in inp:
                row = json.loads(line)
                if 'app_cores' not in row:
                    raise ValueError(f'{path}: expected scaling results with app_cores')
                settings = {k: v for k, v in row['load']['settings'].items() if k != 'base_url'}
                affinity = row['cpu_affinity'].copy()
                affinity['database'] = affinity.pop('mariadb' if row['database'] == 'mariadb' else 'mysql')
                affinity.pop('app')
                current = (settings, affinity)
                if profile is not None and current != profile:
                    raise ValueError('cannot mix scaling profiles')
                profile = current
                stamp = (row['app'], row['database'], row['app_cores'], row['trial'])
                if stamp in trials:
                    raise ValueError(f'duplicate trial {stamp}')
                trials.add(stamp)
                groups[row['app'], row['database'], row['app_cores']].append(row)
    for database in ('sqlite', 'mysql'):
        print(f'### {database}')
        print('| Stack and build | 1 core, ops/s ↑ | 2 cores, ops/s ↑ | 4 cores, ops/s ↑ | 4-core speedup ↑ | 4-core efficiency ↑ | Update p99 1 → 4, ms ↓ | App CPU 1 → 4, ms/op ↓ |')
        print('|---|---:|---:|---:|---:|---:|---:|---:|')
        for app in ORDER:
            if app not in apps:
                continue
            cells = [DISPLAY[app], '', '', '']
            throughput, p99, cpu = {}, {}, {}
            for cores in (1, 2, 4):
                rows = groups.get((app, database, cores), [])
                if not rows:
                    continue
                changed = [r['load']['operations']['history_changed'] for r in rows]
                throughput[cores] = median(o['throughput_ops_per_sec'] for o in changed)
                p99[cores] = median(o['p99_ms'] for o in changed)
                cpu[cores] = median(
                    r['process_metrics']['cpu_ms']['app'] / sum(o['n'] for o in r['load']['operations'].values())
                    for r in rows)
                cells[{1: 1, 2: 2, 4: 3}[cores]] = f'{throughput[cores]:.1f}'
            speedup = throughput[4] / throughput[1]
            cells += [f'{speedup:.2f}×', f'{speedup / 4 * 100:.0f}%',
                      f'{p99[1]:.1f} → {p99[4]:.1f}', f'{cpu[1]:.2f} → {cpu[4]:.2f}']
            print('| ' + ' | '.join(cells) + ' |')


def report_current(paths, apps):
    """README comparison tables from post-restart memory-profile rows."""
    groups = defaultdict(list)
    trials = set()
    for path in paths:
        with open(path) as inp:
            for line in inp:
                row = json.loads(line)
                if row.get('mode') != 'memory':
                    raise ValueError(f'{path}: expected memory-mode results')
                stamp = (row['app'], row['database'], row['trial'])
                if stamp in trials:
                    raise ValueError(f'duplicate trial {stamp}')
                trials.add(stamp)
                groups[row['app'], row['database']].append(row)
    for database, extra in (('sqlite', False), ('mysql', True)):
        print(f'### {database}')
        print('| Stack and build | History update, ops/s ↑ | Update p95, ms ↓ | History replay, ops/s ↑ | Favourites exchanges/s ↑ | App idle RSS, MiB ↓ | App peak RSS, MiB ↓ |' + (' DB peak RSS, MiB ↓ |' if extra else ''))
        print('|---|---:|---:|---:|---:|---:|---:|---:|---:|' + ('---:|' if extra else ''))
        for app in ORDER:
            if app not in apps:
                continue
            rows = groups.get((app, database), [])
            if not rows:
                continue
            changed = [r['load']['operations']['history_changed'] for r in rows]
            replay = [r['load']['operations']['history_replay'] for r in rows]
            favourites = [r['load']['operations']['favourites_exchange'] for r in rows]
            cells = [DISPLAY[app],
                     f"{median(o['throughput_ops_per_sec'] for o in changed):.1f}",
                     f"{median(o['p95_ms'] for o in changed):.1f}",
                     f"{median(o['throughput_ops_per_sec'] for o in replay):.1f}",
                     f"{median(o['throughput_ops_per_sec'] for o in favourites):.1f}",
                     f"{median(r['rss_kib']['idle']['app'] for r in rows) / 1024:.1f}",
                     f"{median(r['rss_kib']['sync_sampled_peak']['app'] for r in rows) / 1024:.1f}"]
            if extra:
                cells.append(f"{median(r['rss_kib']['sync_sampled_peak']['mysql'] for r in rows) / 1024:.1f}")
            print('| ' + ' | '.join(cells) + ' |')


def human_bytes(size):
    if size >= 1024 * 1024:
        return f'{size / 1024 / 1024:.1f} MiB'
    return f'{size / 1024:.1f} KiB'


def report_startup(paths):
    """README startup table from the 1-core and 4-core startup files, in order."""
    per_file = []
    for path in paths:
        inventory, samples, runtime = {}, defaultdict(list), {}
        for line in open(path):
            row = json.loads(line)
            if row.get('type') == 'inventory':
                inventory[row['app']] = row
            elif row.get('type') == 'sample':
                samples[row['app'], row['database_state']].append(row)
            elif row.get('type') == 'runtime':
                runtime[row['app']] = row.get('external_runtime')
        per_file.append((inventory, samples, runtime))
    if len(per_file) != 2:
        raise ValueError('startup report needs the 1-core and 4-core files')
    print('| Stack and build | Entrypoint | App payload, MiB ↓ | New DB · 1 core, ms ↓ | Restart · 1 core, ms ↓ | New DB · 4 cores, ms ↓ | Restart · 4 cores, ms ↓ | Restart RSS · 1 core, MiB ↓ |')
    print('|---|---|---:|---:|---:|---:|---:|---:|')
    for app in ORDER:
        inv = per_file[0][0].get(app)
        if inv is None:
            continue
        cells = [DISPLAY[app], human_bytes(inv['entrypoint_bytes']), f"{inv['payload']['bytes'] / 1024 / 1024:.1f}"]
        for inventory, samples, _ in per_file:
            for state in ('new', 'existing'):
                top = samples.get((app, state), [])
                cells.append(f"{median(s['spawn_to_ready_ms'] for s in top):.1f}" if top else '—')
        restart_rss = per_file[0][1].get((app, 'existing'), [])
        cells.append(f"{median(s['readiness_rss_kib'] for s in restart_rss) / 1024:.1f}" if restart_rss else '—')
        print('| ' + ' | '.join(cells) + ' |')
    for app in ORDER:
        external = per_file[0][2].get(app)
        if external:
            total = sum(f['footprint']['bytes'] for f in external['footprints'])
            print(f"External runtime for {app}: {total / 1024 / 1024:.1f} MiB ({external['kind']})")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('files', nargs='+')
    parser.add_argument('--apps', nargs='+', choices=[*APPS, 'reference'], default=DEFAULT_APPS)
    parser.add_argument('--current', action='store_true', help='render memory-profile rows as the README comparison tables')
    parser.add_argument('--scaling', action='store_true', help='render scaling rows (with app_cores) as the README scaling tables')
    parser.add_argument('--startup', action='store_true', help='render startup files (1-core then 4-core) as the README startup table')
    args = parser.parse_args()
    # The README tables this script renders list every build, including the
    # AOT variants; the base five are only the default for plain load/memory.
    apps = tuple(APPS) if args.apps == DEFAULT_APPS and (args.current or args.scaling) else args.apps
    if args.current:
        report_current(args.files, apps)
    elif args.startup:
        report_startup(args.files)
    elif args.scaling:
        report_scaling(args.files, apps)
    else:
        report(args.files, args.apps)
