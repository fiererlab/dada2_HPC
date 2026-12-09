# dada2-hpc: pinned environment for the lab's ONT DADA2 pipeline.
#
# Runs under Docker, and under Apptainer on CURC Alpine via:
#   apptainer pull dada2-hpc.sif docker://ghcr.io/<org>/dada2-hpc:<version>
#
# Build from the repository root:
#   docker build -f container/Dockerfile -t dada2-hpc:dev .

ARG R_VERSION=4.4.3
ARG MICROMAMBA_VERSION=2.0.5

FROM mambaorg/micromamba:${MICROMAMBA_VERSION} AS micromamba

FROM rocker/rstudio:${R_VERSION}

ARG BIOC_VERSION=3.20
# Last CRAN snapshot before R 4.5.0 / Bioconductor 3.21, i.e. the end of the
# Bioconductor 3.20 release cycle.
ARG CRAN_SNAPSHOT=2025-04-10
ARG DORADO_VERSION=0.8.2
ARG IMAGE_VERSION=dev

LABEL org.opencontainers.image.title="dada2-hpc" \
      org.opencontainers.image.description="Pinned environment for the Fierer Lab DADA2 amplicon pipeline on HPC (ONT; Illumina planned). R 4.4 / Bioconductor 3.20" \
      org.opencontainers.image.source="https://github.com/fiererlab/dada2_HPC" \
      org.opencontainers.image.version="${IMAGE_VERSION}"

ENV DEBIAN_FRONTEND=noninteractive \
    MAMBA_ROOT_PREFIX=/opt/conda \
    DADA2_HPC_HOME=/opt/dada2-hpc \
    DADA2_HPC_VERSION=${IMAGE_VERSION} \
    BIOC_VERSION=${BIOC_VERSION} \
    CRAN_SNAPSHOT=${CRAN_SNAPSHOT}

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ---------------------------------------------------------------------------
# 1. System libraries (for compiling Bioconductor packages and running the
#    CRAN binaries) and small utilities. /usr/bin/python3 + matplotlib
#    are for find_illumina_adapters.py (it needs nothing else), matching the
#    tutorials' hard-coded python path.
# ---------------------------------------------------------------------------
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential gfortran \
      zlib1g-dev libbz2-dev liblzma-dev libdeflate-dev \
      libcurl4-openssl-dev libssl-dev libxml2-dev \
      libpng-dev libjpeg-dev libtiff-dev \
      libfontconfig1-dev libfreetype6-dev libharfbuzz-dev libfribidi-dev \
      ca-certificates curl pigz gzip bzip2 xz-utils \
      python3 python3-numpy python3-matplotlib \
 && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 2. Command-line tools in separate micromamba environments (one per tool,
#    so pins can't conflict), linked into /usr/local/bin. Those are the same
#    paths the existing tutorials hard-code.
# ---------------------------------------------------------------------------
COPY --from=micromamba /bin/micromamba /usr/local/bin/micromamba
COPY container/envs/ /tmp/envs/

RUN for env in cutadapt chopper seqkit nanoplot; do \
      micromamba create -y -n "${env}" -f "/tmp/envs/${env}.yml"; \
    done \
 # NanoPlot 1.44.0 is on PyPI only (bioconda skips from 1.43.0 to 1.44.1).
 # Dependencies come from the conda environment, so --no-deps.
 && micromamba run -n nanoplot pip install --no-cache-dir --no-deps NanoPlot==1.44.0 \
 && micromamba clean -a -y \
 && rm -rf /tmp/envs \
 && ln -s /opt/conda/envs/cutadapt/bin/cutadapt /usr/local/bin/cutadapt \
 && ln -s /opt/conda/envs/chopper/bin/chopper   /usr/local/bin/chopper \
 && ln -s /opt/conda/envs/seqkit/bin/seqkit     /usr/local/bin/seqkit \
 && ln -s /opt/conda/envs/nanoplot/bin/NanoPlot /usr/local/bin/NanoPlot

# ---------------------------------------------------------------------------
# 3. dorado (demultiplexing only; runs on CPU). Installed at /opt/dorado so
#    /opt/dorado/bin/dorado matches the tutorials. Distributed under the
#    Oxford Nanopore Technologies PLC. Public License v1.0 (research use).
# ---------------------------------------------------------------------------
RUN curl -fsSL "https://cdn.oxfordnanoportal.com/software/analysis/dorado-${DORADO_VERSION}-linux-x64.tar.gz" \
      | tar -xz -C /opt \
 && mv "/opt/dorado-${DORADO_VERSION}-linux-x64" /opt/dorado \
 && ln -s /opt/dorado/bin/dorado /usr/local/bin/dorado

# ---------------------------------------------------------------------------
# 4. R packages: Bioconductor 3.20 (compiled from source) plus CRAN packages
#    from a dated snapshot. The package list lives in r_packages.txt, which
#    the check script also reads.
# ---------------------------------------------------------------------------
COPY container/r_packages.txt container/install_r_packages.R ${DADA2_HPC_HOME}/
RUN MAKEFLAGS="-j$(nproc)" Rscript "${DADA2_HPC_HOME}/install_r_packages.R" \
 && rm -rf /tmp/downloaded_packages /tmp/Rtmp*

# Ignore personal R libraries (e.g. ~/R or CURC's Rstudio_libs), which
# Apptainer would otherwise expose through the bound home directory and which
# could shadow the pinned packages.
RUN echo "R_LIBS_USER=${DADA2_HPC_HOME}/no-user-library" >> /usr/local/lib/R/etc/Renviron.site

# ---------------------------------------------------------------------------
# 5. Helper scripts, then a build-time self-test that also records versions.
#    A failure here fails the build.
# ---------------------------------------------------------------------------
COPY container/bin/ /usr/local/bin/
COPY container/scripts/ ${DADA2_HPC_HOME}/scripts/
COPY R/ ${DADA2_HPC_HOME}/R/
COPY tutorials/ ${DADA2_HPC_HOME}/tutorials/
# Headless matplotlib backend for find_illumina_adapters.py plots.
ENV MPLBACKEND=Agg
RUN chmod 0755 /usr/local/bin/dada2-hpc-check \
 && dada2-hpc-check | tee "${DADA2_HPC_HOME}/versions.txt"

WORKDIR /work
