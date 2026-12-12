# dada2_HPC

The Fierer Lab's DADA2 amplicon pipeline, packaged as a single container that runs on CU Boulder's Alpine cluster (CURC), on a laptop with Docker, and on other systems.

- **ONT MinION** data (16S, ITS, trnL, CO1): in progress.
- **Illumina** data: planned, as a setting in the same pipeline (`platform: Illumina`), based on the lab's existing Illumina DADA2 tutorial.

> **Status:** container image, Zymo test tutorials (`tutorials/`), shared helper functions and the end-of-run report (`R/`). The batch pipeline (one config file, one `sbatch` command) and the GUI launcher come next.

## Repository layout

| Folder | Contents |
|---|---|
| `container/` | Image definition (`Dockerfile`), pinned tool environments, R package list, self-test (`dada2-hpc-check`), scripts (`find_illumina_adapters.py`, `dada2hpc_readstats.py`) |
| `R/` | `dada2hpc_helpers.R` (shared functions used by the tutorials and the batch pipeline), `dada2hpc_report.R` + `qc_report.Rmd` (end-of-run HTML report) |
| `tutorials/` | Zymo 16S test (Version A: original pipeline; Version B: faster, same results), `compare_runs.R`, `compare_timings.R`, `chunk_resources.R`, `test_learnerrors_nbases.R` |
| `curc/` | `install_dada2_hpc.sh`: per-user install of the image on Alpine; `zymo_test.sbatch`: Zymo test job (one `acpu` node); `resource_monitor.sh`: samples memory and disk use during a run |
| `.github/workflows/` | Builds the image and publishes it to `ghcr.io/fiererlab/dada2-hpc` |

## What's in the image

| Component | Version |
|---|---|
| R | 4.4.3 (Rocker `rocker/rstudio`, includes RStudio Server) |
| Bioconductor | 3.20 (dada2 1.34, ShortRead, Biostrings) |
| CRAN packages | snapshot of 2025-04-10 (see `container/r_packages.txt`) |
| cutadapt | 4.9 |
| chopper | 0.8.0 |
| NanoPlot | 1.44.0 (optional; the run report and inline plots replace it) |
| dorado | 0.8.2 (demultiplexing, CPU) |
| seqkit, pigz, Python 3 + numpy + matplotlib | utilities |

Tools sit at the paths the existing tutorials use (`/usr/local/bin/cutadapt`, `/opt/dorado/bin/dorado`, `/usr/bin/python3`, ...). Run `dada2-hpc-check` inside the image for exact versions. The full R package lock is at `/opt/dada2-hpc/R_packages.lock.tsv`; the helpers, report and tutorials are in `/opt/dada2-hpc/`.

## Install on CURC Alpine

The image is private (the org doesn't allow public packages), so each person logs in to GitHub's registry once per CURC account:

1. On github.com: Settings → Developer settings → Personal access tokens → **Tokens (classic)** → Generate new token. Tick only `read:packages`.
2. On a compute node:

```bash
acompile --ntasks=4                                                  # Apptainer only exists on compute nodes
apptainer registry login --username YOUR_GITHUB_USERNAME docker://ghcr.io   # paste the token at the password prompt
bash curc/install_dada2_hpc.sh 0.1.0                                 # pulls into /projects/$USER/containers and self-tests
```

If the pull is still refused after logging in, your GitHub account needs Read access to the package: an admin adds you under the package page → Package settings → Manage access (or adds you to the fiererlab org). Never put the token in a file or in this repo.

## Use it (until the batch pipeline exists)

```bash
SIF=/projects/$USER/containers/dada2-hpc_current.sif
apptainer exec --cleanenv -B /projects,/scratch/alpine/$USER "$SIF" Rscript my_script.R
```

`--cleanenv` keeps modules or variables from your login environment out of the container.

On your own computer with Docker, see `tutorials/README.md` (RStudio in the browser, or batch).

## Building

GitHub Actions builds the image whenever `container/`, `R/` or `tutorials/` change. Pull requests are only built; pushes to `main` publish `:main`; version tags publish a release:

```bash
git tag v0.1.0 && git push origin v0.1.0     # publishes ghcr.io/fiererlab/dada2-hpc:0.1.0 and :latest
```

The package stays private; give lab members Read access under the package's Package settings → Manage access.

Local build: `docker build -f container/Dockerfile -t dada2-hpc:dev .`

## Licenses

dorado is distributed under the Oxford Nanopore Technologies PLC. Public License v1.0, which permits research use only. All other components are under their own open-source licenses.
