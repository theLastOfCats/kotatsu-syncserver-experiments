#!/usr/bin/env python3
"""Compare HTTP worker limits using one Crystal binary and fixed CPU masks."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
from tempfile import TemporaryDirectory, NamedTemporaryFile

import matrix


def thread_snapshot(pid):
    threads = {}
    for stat in Path(f'/proc/{pid}/task').glob('*/stat'):
        try:
            label, fields = stat.read_text().rsplit(')', 1)
        except ProcessLookupError:
            continue
        except FileNotFoundError:
            continue
        threads[stat.parent.name] = (label.split('(', 1)[1], sum(int(x) for x in fields.split()[11:13]))
    return threads


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--trials', type=int, default=3)
    args = parser.parse_args()
    if args.trials < 1:
        parser.error('--trials must be positive')
    args.mode, args.process_metrics = 'memory', True
    args.clients, args.library, args.rounds, args.warmup, args.neighbour_library = 4, 200, 100, 25, 0
    args.mysql_cpus, args.client_cpus = '4-5', '6-7'
    masks = [('0', 1), ('0-3', 1), ('0-3', 2), ('0-3', 4)]
    cells = [(db, mask, workers) for db in ('sqlite', 'mysql') for mask, workers in masks]
    hz = os.sysconf('SC_CLK_TCK')
    with matrix.APPS['crystal'].open('rb') as binary:
        sha = hashlib.file_digest(binary, 'sha256').hexdigest()
    snapshots = []
    cpu_ticks = matrix.cpu_ticks

    def observe(pids):
        ticks = cpu_ticks(pids)
        snapshots.append(thread_snapshot(pids['app']))
        return ticks

    matrix.cpu_ticks = observe
    with args.output.open('x') as out:
        for trial in range(1, args.trials + 1):
            random.Random(100 + trial).shuffle(cells)
            for db, args.app_cpus, workers in cells:
                os.environ['CRYSTAL_WORKERS'] = str(workers)
                snapshots.clear()
                print(f'{db} CPUs={args.app_cpus} workers={workers} trial={trial}', flush=True)
                with TemporaryDirectory(dir=matrix.BUILD, prefix='crystal-workers-') as tmp:
                    work = Path(tmp)
                    try:
                        row = matrix.run_cell(args, 'crystal', db, trial, work)
                    except Exception:
                        if (work / 'server.log').is_file():
                            with NamedTemporaryFile(dir=matrix.BUILD, prefix='workers-failed-', suffix='.log', delete=False) as log:
                                log.write((work / 'server.log').read_bytes())
                                print(f'Private diagnostic log: {log.name}')
                        raise
                before, after = snapshots
                thread_cpu = {}
                for tid, (name, end) in after.items():
                    start = before.get(tid, (name, 0))[1]
                    if end > start:
                        thread_cpu.setdefault(name, []).append((end - start) * 1000 / hz)
                row.update(http_worker_limit=workers, executable_sha256=sha,
                           active_threads_cpu_ms=thread_cpu)
                print(json.dumps(row, separators=(',', ':')), file=out, flush=True)


if __name__ == '__main__':
    main()
