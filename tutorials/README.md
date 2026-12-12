# Zymo test: Version A vs Version B

Two versions of the 16S tutorial for the Zymo community standard run, used to check the container and the pipeline changes against the published tutorial.

| File | What it is |
|---|---|
| `dada2_ONT_16S_zymo_A_baseline.Rmd` | Original pipeline + quality-of-life fixes (paths, threads, barcode file, automatic `.toml`, demux clean-up, primer checks for every sample). Same results as the original. |
| `dada2_ONT_16S_zymo_B_improved.Rmd` | Same steps, faster: amplicon presets, one cutadapt run with `--times 3`, parallel samples, seqkit read counts, plus a quality-encoding fix (see the notes at the top of the file). |
| `barcode_arrangement_16S.toml` | Lab dorado arrangement template for 16S (Version A reads it; `last_index` is set from the barcode map). |
| `compare_runs.R` | Compares two runs by ASV sequence, counts, taxonomy and read tracking; or one run against the published numbers (`--readme`). |
| `chunk_resources.R` | Per-step time, peak memory and output-folder size, from a timings file plus a `curc/resource_monitor.sh` log of the same run. |
| `compare_timings.R` | Run time per chunk, side by side, from any number of `chunk_timings_*.tsv` files: `Rscript compare_timings.R local_B=old/chunk_timings_output_B.tsv curc_B=chunk_timings_output_B.tsv` |
| `zymo_readme_baseline.tsv` | Read-tracking table from the published tutorial (dada2 1.32.0). |
| `../R/dada2hpc_helpers.R` | Shared helper functions used by both Rmds (and later the batch pipeline). |

## Docker image

The commands below use the image name `dada2-hpc:dev`. Build it from the repository root with
`docker build -f container/Dockerfile -t dada2-hpc:dev .`, or, if you already built an image under
another name (e.g. `dada2-ont:dev`), give it the new name: `docker tag dada2-ont:dev dada2-hpc:dev`.
Images published by GitHub Actions are `ghcr.io/fiererlab/dada2-hpc:<version>`.

## Folder setup

Put these in one folder (outside any synced folder such as OneDrive):

```
sup_calls.fastq.gz                       # Zymo SUP basecalls
barcode_map.xlsx                         # Zymo barcodes: barcode + sample ID (.xlsx or .csv, header optional)
silva_nr99_v138.1_train_set.fa.gz
silva_species_assignment_v138.1.fa.gz
barcode_arrangement_16S.toml             # Version A only (last_index is set automatically)
dada2hpc_helpers.R                       # from R/ (until the image is rebuilt with it)
dada2hpc_report.R, qc_report.Rmd         # from R/ (run report)
dada2hpc_readstats.py                    # from container/scripts/ (run report)
dada2_ONT_16S_zymo_A_baseline.Rmd
dada2_ONT_16S_zymo_B_improved.Rmd
compare_runs.R, zymo_readme_baseline.tsv
```

The barcode file must be the Zymo run's (8 barcodes), not another run's.

## Run interactively (RStudio in the browser)

```bash
docker run --rm -p 8787:8787 -e PASSWORD=pick-something \
  -e USERID=$(id -u) -e GROUPID=$(id -g) \
  -v ~/dada2_work/zymo_test:/home/rstudio/zymo dada2-hpc:dev
```

Open http://localhost:8787 (user `rstudio`), open an Rmd from `~/zymo`, run chunk by chunk. Outputs go to `output_A/` and `output_B/`.

## Run in batch

```bash
cd ~/dada2_work/zymo_test
for v in A_baseline B_improved; do
  docker run --rm --user $(id -u):$(id -g) -e HOME=/tmp \
    -v "$PWD":/home/rstudio/zymo -w /home/rstudio/zymo dada2-hpc:dev \
    Rscript -e "rmarkdown::render('dada2_ONT_16S_zymo_${v}.Rmd')"
done
```

## Run report (replaces NanoPlot)

Both Rmds end by writing `output_X/dada2_report.html`: reads, bases, length and quality at every step, run time per step, a reads-kept-vs-quality-cutoff curve for choosing the chopper `-q`, demultiplexing, per-sample read tracking, DADA2 quality and error plots, taxonomy and negative controls. One self-contained file; opens offline.

It also works on any existing output folder (for example runs made before the report existed):

```bash
docker run --rm --user $(id -u):$(id -g) -v "$PWD":/w -w /w dada2-hpc:dev Rscript dada2hpc_report.R output_A
```

Needs `dada2hpc_report.R`, `qc_report.Rmd` and `dada2hpc_readstats.py` in the folder (or the image rebuilt, which includes them). Mean read quality is computed exactly as chopper computes it, so the report's numbers are the ones chopper filters on.

## Timing

When rendered (batch mode), each Rmd writes `chunk_timings_output_A.tsv` / `chunk_timings_output_B.tsv` next to it: one row per chunk with start time and seconds. Run A and B one after the other, not at the same time, so they don't compete for cores.

## Compare

```bash
docker run --rm --user $(id -u):$(id -g) -v "$PWD":/w -w /w dada2-hpc:dev Rscript compare_runs.R output_A output_B
docker run --rm --user $(id -u):$(id -g) -v "$PWD":/w -w /w dada2-hpc:dev Rscript compare_runs.R output_A --readme
# with the old server's output folder (needs repset.fasta + seqtab_wTax_mctoolsr.txt):
docker run --rm --user $(id -u):$(id -g) -v "$PWD":/w -w /w dada2-hpc:dev Rscript compare_runs.R old_server_output output_A
```
