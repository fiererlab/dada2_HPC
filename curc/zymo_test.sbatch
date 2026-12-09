#!/bin/bash
# Zymo test run on CURC Alpine: renders the Version B tutorial inside the
# dada2-hpc container on one acpu node.
#
#   sbatch zymo_test.sbatch                         # uses /projects/$USER/zymo_test
#   sbatch zymo_test.sbatch /path/to/folder         # or another folder
#   VERSION=A_baseline sbatch zymo_test.sbatch      # Version A instead
#
# The folder must contain: sup_calls.fastq.gz, barcode_map.xlsx,
# silva_nr99_v138.1_train_set.fa.gz, silva_species_assignment_v138.1.fa.gz
# (Version A also needs barcode_arrangement_16S.toml). The tutorial Rmd is
# copied from the image if it isn't there; helpers, report and scripts are
# used from the image.
#
# Afterwards:  seff <jobid>   (CPU and memory efficiency)
#              sacct -j <jobid> --format=JobID,Elapsed,MaxRSS,TotalCPU,AllocCPUS

#SBATCH --job-name=dada2_zymo_test
#SBATCH --partition=acpu
#SBATCH --qos=cpu-normal
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=64
#SBATCH --mem=200G
#SBATCH --time=02:00:00
#SBATCH --output=%x_%j.log

set -euo pipefail

WORK="${1:-/projects/${USER}/zymo_test}"
SIF="${SIF:-/projects/${USER}/containers/dada2-hpc_current.sif}"
VERSION="${VERSION:-B_improved}"
RMD="dada2_ONT_16S_zymo_${VERSION}.Rmd"

[[ -d "${WORK}" ]] || { echo "No such folder: ${WORK}" >&2; exit 1; }
[[ -f "${SIF}" ]]  || { echo "No image at ${SIF}; run curc/install_dada2_hpc.sh first" >&2; exit 1; }
for f in sup_calls.fastq.gz barcode_map.xlsx silva_nr99_v138.1_train_set.fa.gz silva_species_assignment_v138.1.fa.gz; do
  [[ -f "${WORK}/${f}" ]] || { echo "Missing ${WORK}/${f}" >&2; exit 1; }
done

cd "${WORK}"
[[ -f "${RMD}" ]] || apptainer exec "${SIF}" cp "/opt/dada2-hpc/tutorials/${RMD}" .

echo "Job ${SLURM_JOB_ID} on $(hostname): ${SLURM_CPUS_PER_TASK} cores, started $(date)"
echo "Image: ${SIF} ($(readlink -f "${SIF}"))"
echo "Folder: ${WORK}   Tutorial: ${RMD}"

# --cleanenv keeps login modules out of the container; pass the Slurm core
# count back in so the pipeline uses exactly the allocated cores.
apptainer exec --cleanenv \
  --env "SLURM_CPUS_PER_TASK=${SLURM_CPUS_PER_TASK}" \
  --bind /projects,"/scratch/alpine/${USER}" \
  --pwd "${WORK}" \
  "${SIF}" \
  Rscript -e "rmarkdown::render('${RMD}', params = list(work_dir = '${WORK}'))"

echo "Finished $(date)"
echo
echo "Check against the published tutorial:"
apptainer exec --cleanenv --bind /projects --pwd "${WORK}" "${SIF}" \
  Rscript /opt/dada2-hpc/tutorials/compare_runs.R "output_${VERSION:0:1}" --readme || true
