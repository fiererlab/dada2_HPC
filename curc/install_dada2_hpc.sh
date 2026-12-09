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
mkdir -p "${INSTALL_DIR}"

if [[ -e ${sif} && ${version} != "latest" ]]; then
  echo "Already installed: ${sif}"
else
  echo "Pulling ${REGISTRY_IMAGE}:${version} (several GB; takes a while) ..."
  apptainer pull --force "${sif}.partial" "docker://${REGISTRY_IMAGE}:${version}"
  mv "${sif}.partial" "${sif}"
fi

ln -sfn "$(basename "${sif}")" "${INSTALL_DIR}/dada2-hpc_current.sif"

echo
echo "Running self-test ..."
apptainer exec --cleanenv "${sif}" dada2-hpc-check

echo
echo "Installed: ${sif}"
echo "Linked:    ${INSTALL_DIR}/dada2-hpc_current.sif"
