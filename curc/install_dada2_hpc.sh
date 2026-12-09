#!/usr/bin/env bash
# Install (or update) the dada2-hpc container in your CURC account.
#
# Run on a compute node, not a login node (Apptainer is only installed on
# compute nodes). From an Alpine login shell:
#
#   acompile --ntasks=4
#   bash install_dada2_hpc.sh            # installs the default version below
#   bash install_dada2_hpc.sh 1.0.0      # or a specific version
#
# Result: /projects/$USER/containers/dada2-hpc_<version>.sif, plus a
# dada2-hpc_current.sif link pointing at it, then a self-test.

set -euo pipefail

# --- Settings ---------------------------------------------------------------
REGISTRY_IMAGE="ghcr.io/fiererlab/dada2-hpc"   # built from github.com/fiererlab/dada2_HPC
DEFAULT_VERSION="latest"
INSTALL_DIR="/projects/${USER}/containers"
# -----------------------------------------------------------------------------

version="${1:-${DEFAULT_VERSION}}"
sif="${INSTALL_DIR}/dada2-hpc_${version}.sif"

die() { echo "ERROR: $*" >&2; exit 1; }

command -v apptainer >/dev/null 2>&1 \
  || die "apptainer not found. Run this on a compute node: start one with 'acompile --ntasks=4' and run the script again."

# CURC: Apptainer 1.5.2 needs this for pull/build to work.
export APPTAINER_IGNORE_PROOT=1

# Home directories are small; keep Apptainer's cache and temp files on your
# own scratch folder. (On Alpine $SCRATCHDIR is the scratch root, not your
# folder, so it's only used if it already points at a folder of yours.)
scratch="/scratch/alpine/${USER}"
if [[ -n "${SCRATCHDIR:-}" && "${SCRATCHDIR}" == *"${USER}"* ]]; then scratch="${SCRATCHDIR}"; fi
if ! mkdir -p "${scratch}/apptainer/cache" "${scratch}/apptainer/tmp" 2>/dev/null; then
  echo "Note: can't write to ${scratch}; using ${INSTALL_DIR} for Apptainer's cache instead."
  scratch="${INSTALL_DIR}"
  mkdir -p "${scratch}/apptainer/cache" "${scratch}/apptainer/tmp"
fi
export APPTAINER_CACHEDIR="${scratch}/apptainer/cache"
export APPTAINER_TMPDIR="${scratch}/apptainer/tmp"
# Unpacking the image writes ~15 GB of small files; the node's local disk
# ($SLURM_SCRATCH, cleared when the job ends) is much faster for that than
# the shared scratch filesystem. Use it if it has room.
if [[ -n "${SLURM_SCRATCH:-}" && -w "${SLURM_SCRATCH}" ]]; then
  free_gb=$(df -Pk "${SLURM_SCRATCH}" | awk 'NR==2 {print int($4/1048576)}')
  if (( free_gb >= 25 )); then
    export APPTAINER_TMPDIR="${SLURM_SCRATCH}/apptainer_tmp"
    mkdir -p "${APPTAINER_TMPDIR}"
    echo "Unpacking on the node's local disk (${free_gb} GB free)."
  fi
fi
[[ ${APPTAINER_TMPDIR} == "${scratch}"* ]] && echo "Unpacking in ${APPTAINER_TMPDIR} (shared scratch; slower, but fine)."
mkdir -p "${INSTALL_DIR}"

if [[ -e ${sif} && ${version} != "latest" ]]; then
  echo "Already installed: ${sif}"
else
  echo "Pulling ${REGISTRY_IMAGE}:${version} (several GB; takes a while) ..."
  # Output goes straight to the terminal (piping it would hide Apptainer's
  # progress bars), so on failure the login help is shown for any error.
  if ! apptainer pull --force "${sif}.partial" "docker://${REGISTRY_IMAGE}:${version}"; then
    rm -f "${sif}.partial"
    cat >&2 <<EOF

ERROR: the pull failed (see the message above).

If it says "unauthorized" or "denied": the image is private, so you need to
log in once with a GitHub token (one-time per CURC account):

  1. On github.com: Settings > Developer settings > Personal access tokens >
     Tokens (classic) > Generate new token. Tick only 'read:packages'.
  2. Here, run the line below. At the password prompt, paste the TOKEN
     (not your GitHub password):
       apptainer registry login --username YOUR_GITHUB_USERNAME docker://ghcr.io
  3. Run this script again.

Still refused after logging in? Ask a lab admin to give your GitHub account
Read access to the dada2-hpc package (package page > Package settings >
Manage access), or to add you to the fiererlab org.
EOF
    exit 1
  fi
  mv "${sif}.partial" "${sif}"
fi

ln -sfn "$(basename "${sif}")" "${INSTALL_DIR}/dada2-hpc_current.sif"

echo
echo "Running self-test ..."
apptainer exec --cleanenv "${sif}" dada2-hpc-check

echo
echo "Installed: ${sif}"
echo "Linked:    ${INSTALL_DIR}/dada2-hpc_current.sif"
