#!/usr/bin/env python3
"""
dada2hpc_readstats.py: fast per-read length and mean-quality statistics for
fastq(.gz) files. Replaces NanoPlot's role in the pipeline.

Mean read quality is computed exactly as chopper does: Phred+33 scores are
converted to error probabilities, averaged, and converted back
(-10 * log10(mean error probability)). So the numbers shown in the report are
the numbers chopper filters on.

For each input file, writes into the output folder:
  <name>.summary.tsv   one row: reads, bases, length and quality statistics
  <name>.lenq.tsv.gz   sparse 2-D histogram: length (1 bp) x mean Q (0.5 bins), count

Usage:
  dada2hpc_readstats.py --out DIR [--threads N] [--name NAME] file1.fastq.gz [file2 ...]

--name only applies when a single file is given (default: file name without
.fastq/.fastq.gz). Needs only Python 3 and numpy; uses pigz for .gz input if
available.
"""

import argparse
import gzip
import os
import shutil
import subprocess
import sys
from multiprocessing import Pool

import numpy as np

Q_BIN = 0.5            # mean-quality bin width for the 2-D histogram
CHUNK_READS = 200_000  # reads processed per vectorised batch

# Error probability for every possible Phred+33 quality byte.
_ERR = np.array([10.0 ** (-(max(b - 33, 0)) / 10.0) for b in range(256)], dtype=np.float64)


def _open(path):
    """Text-free binary line iterator; pigz for .gz when available."""
    if path.endswith(".gz"):
        pigz = shutil.which("pigz")
        if pigz:
            proc = subprocess.Popen([pigz, "-dc", path], stdout=subprocess.PIPE, bufsize=1 << 20)
            return proc.stdout, proc
        return gzip.open(path, "rb"), None
    return open(path, "rb", buffering=1 << 20), None


def _batches(path):
    """Yield (lengths, mean_q) numpy arrays for batches of reads."""
    fh, proc = _open(path)
    try:
        quals, lens = [], []
        line_no = 0
        for line in fh:
            r = line_no & 3
            if r == 3:
                q = line.rstrip(b"\r\n")
                quals.append(q)
                lens.append(len(q))
                if len(lens) >= CHUNK_READS:
                    yield _compute(quals, lens)
                    quals, lens = [], []
            line_no += 1
        if line_no % 4 != 0:
            raise ValueError(f"{path}: truncated fastq ({line_no} lines)")
        if lens:
            yield _compute(quals, lens)
    finally:
        fh.close()
        if proc is not None:
            proc.wait()
            if proc.returncode not in (0, None):
                raise RuntimeError(f"pigz failed on {path}")


def _compute(quals, lens):
    lens = np.asarray(lens, dtype=np.int64)
    meanq = np.full(len(lens), np.nan)
    nz = lens > 0
    if nz.any():
        buf = np.frombuffer(b"".join(quals), dtype=np.uint8)
        err = _ERR[buf]
        starts = np.concatenate(([0], np.cumsum(lens)[:-1]))
        # reduceat on non-empty reads only (empty reads would break the offsets)
        sums = np.add.reduceat(err, starts[nz]) if buf.size else np.zeros(nz.sum())
        meanq[nz] = -10.0 * np.log10(sums / lens[nz])
    return lens, meanq


def _n50(lengths):
    if lengths.size == 0:
        return 0
    s = np.sort(lengths)[::-1]
    c = np.cumsum(s)
    return int(s[np.searchsorted(c, c[-1] / 2.0)])


def process(args):
    path, out_dir, name = args
    lens_all, q_all = [], []
    for lens, q in _batches(path):
        lens_all.append(lens)
        q_all.append(q)
    lens = np.concatenate(lens_all) if lens_all else np.zeros(0, dtype=np.int64)
    q = np.concatenate(q_all) if q_all else np.zeros(0)
    qv = q[~np.isnan(q)]

    n = int(lens.size)
    summary = {
        "name": name,
        "file": os.path.abspath(path),
        "reads": n,
        "bases": int(lens.sum()),
        "mean_length": round(float(lens.mean()), 1) if n else 0,
        "median_length": float(np.median(lens)) if n else 0,
        "n50": _n50(lens),
        "min_length": int(lens.min()) if n else 0,
        "max_length": int(lens.max()) if n else 0,
        "mean_q": round(float(qv.mean()), 2) if qv.size else float("nan"),
        "median_q": round(float(np.median(qv)), 2) if qv.size else float("nan"),
        "pct_q20": round(100.0 * float((qv >= 20).mean()), 2) if qv.size else 0,
        "pct_q30": round(100.0 * float((qv >= 30).mean()), 2) if qv.size else 0,
    }
    with open(os.path.join(out_dir, f"{name}.summary.tsv"), "w") as f:
        f.write("\t".join(summary) + "\n")
        f.write("\t".join(str(v) for v in summary.values()) + "\n")

    # Sparse 2-D histogram: length x mean-Q bin (lower edge), count
    with gzip.open(os.path.join(out_dir, f"{name}.lenq.tsv.gz"), "wt", compresslevel=5) as f:
        f.write("length\tq\tn\n")
        if n:
            ok = ~np.isnan(q)
            qb = np.floor(q[ok] / Q_BIN) * Q_BIN
            pairs, counts = np.unique(np.stack([lens[ok], qb]), axis=1, return_counts=True)
            for (L, Q), c in zip(pairs.T, counts):
                f.write(f"{int(L)}\t{Q:g}\t{int(c)}\n")
    return summary


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("files", nargs="+")
    p.add_argument("--out", required=True, help="output folder")
    p.add_argument("--threads", type=int, default=1, help="files processed in parallel")
    p.add_argument("--name", help="output name (single input file only)")
    a = p.parse_args()

    os.makedirs(a.out, exist_ok=True)
    if a.name and len(a.files) > 1:
        sys.exit("--name only works with a single input file")
    jobs = []
    for fpath in a.files:
        base = os.path.basename(fpath)
        for ext in (".fastq.gz", ".fq.gz", ".fastq", ".fq"):
            if base.endswith(ext):
                base = base[: -len(ext)]
                break
        jobs.append((fpath, a.out, a.name or base))

    if a.threads > 1 and len(jobs) > 1:
        with Pool(min(a.threads, len(jobs))) as pool:
            results = pool.map(process, jobs)
    else:
        results = [process(j) for j in jobs]
    for r in results:
        print(f"{r['name']}\t{r['reads']} reads\tmean Q {r['mean_q']}\tmedian length {r['median_length']}")


if __name__ == "__main__":
    main()
