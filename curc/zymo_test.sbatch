#!/bin/bash
# Zymo test run on CURC Alpine: renders the tutorial(s) inside the dada2-hpc
# container on one acpu node, then compares results and run times.
#
#   sbatch zymo_test.sbatch                         # A and B, in /projects/$USER/zymo_test
#   sbatch zymo_test.sbatch /path/to/folder         # or another folder
#   VERSIONS="B_improved" sbatch zymo_test.sbatch   # only one version
#
# The folder must contain: sup_calls.fastq.gz, barcode_map.xlsx,
# silva_nr99_v138.1_train_set.fa.gz, silva_species_assignment_v138.1.fa.gz,
# and for Version A barcode_arrangement_16S.toml. Tutorial Rmds are copied
# from the image if they aren't there; helpers, report and scripts come from
# the image.
#
# Optional: to compare with your local run, copy its timing files into
#   <folder>/local_timings/chunk_timings_output_A.tsv and ..._output_B.tsv
#
# Each version runs as its own Slurm step, so afterwards
#   sacct -j <jobid> --format=JobID,JobName%20,Elapsed,MaxRSS,TotalCPU,AllocCPUS
# shows time and peak memory per version, and  seff <jobid>  the whole job.
#
# Outputs in the folder: output_A/, output_B/ (each with dada2_report.html),
# chunk_timings_output_A.tsv, chunk_timings_output_B.tsv, timing_comparison.tsv,
# slurm_steps.tsv, and the job log dada2_zymo_test_<jobid>.log.

#SBATCH --job-name=dada2_zymo_test
#SBATCH --partition=acpu
#SBATCH --qos=cpu-normal
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=64
#SBATCH --mem=200G
#SBATCH --time=03:00:00
#SBATCH --output=%x_%j.log

set -euo pipefail

WORK="${1:-/projects/${USER}/zymo_test}"
SIF="${SIF:-/projects/${USER}/containers/dada2-hpc_current.sif}"
VERSIONS="${VERSIONS:-A_baseline B_improved}"
CORES="${SLURM_CPUS_PER_TASK}"
# Scripts and tutorials: from your clone of the repo if it's there (so fixes
# work before the image is rebuilt), otherwise from the image.
REPO="${REPO:-/projects/${USER}/dada2_HPC}"
if [[ -f "${REPO}/tutorials/compare_timings.R" ]]; then TUT="${REPO}/tutorials"; else TUT="/opt/dada2-hpc/tutorials"; fi

[[ -d "${WORK}" ]] || { echo "No such folder: ${WORK}" >&2; exit 1; }
[[ -f "${SIF}" ]]  || { echo "No image at ${SIF}; run curc/install_dada2_hpc.sh first" >&2; exit 1; }
for f in sup_calls.fastq.gz barcode_map.xlsx silva_nr99_v138.1_train_set.fa.gz silva_species_assignment_v138.1.fa.gz; do
  [[ -f "${WORK}/${f}" ]] || { echo "Missing ${WORK}/${f}" >&2; exit 1; }
done
if [[ " ${VERSIONS} " == *" A_baseline "* && ! -f "${WORK}/barcode_arrangement_16S.toml" ]]; then
  echo "Missing ${WORK}/barcode_arrangement_16S.toml (needed by Version A)" >&2; exit 1
fi

cd "${WORK}"

# Same container settings for every call: no login modules inside, the Slurm
# core count passed back in, and the folders the run needs.
run_in_image() {
  apptainer exec --cleanenv \
    --env "SLURM_CPUS_PER_TASK=${CORES}" \
    --bind /projects,"/scratch/alpine/${USER}" \
    --pwd "${WORK}" \
    "${SIF}" "$@"
}

echo "Job ${SLURM_JOB_ID} on $(hostname): ${CORES} cores, $(( ${SLURM_MEM_PER_NODE:-0} / 1024 )) GB, started $(date)"
echo "CPU: $(lscpu | sed -n 's/^Model name: *//p')"
echo "Image: ${SIF} -> $(readlink -f "${SIF}")"
# shellcheck disable=SC2016  # expands inside the container, on purpose
run_in_image sh -c 'echo "Image version: ${DADA2_HPC_VERSION:-unknown}"'
echo "Folder: ${WORK}   Versions: ${VERSIONS}   Scripts: ${TUT}"

for v in ${VERSIONS}; do
  rmd="dada2_ONT_16S_zymo_${v}.Rmd"
  [[ -f "${rmd}" ]] || run_in_image cp "${TUT}/${rmd}" .
  echo
  echo "=== Version ${v}: started $(date +%T)"
  t0=$(date +%s)
  # Own Slurm step per version (named after it) for per-version sacct stats.
  # srun does not inherit --cpus-per-task, so pass it.
  srun --ntasks=1 --cpus-per-task="${CORES}" --job-name="zymo_${v}" \
    apptainer exec --cleanenv \
      --env "SLURM_CPUS_PER_TASK=${CORES}" \
      --bind /projects,"/scratch/alpine/${USER}" \
      --pwd "${WORK}" \
      "${SIF}" \
      Rscript -e "rmarkdown::render('${rmd}', params = list(work_dir = '${WORK}'))"
  echo "=== Version ${v}: finished $(date +%T), $(( ($(date +%s) - t0) / 60 )) min $(( ($(date +%s) - t0) % 60 )) s"
done

echo
echo "################ Results ################"
for v in ${VERSIONS}; do
  echo
  echo "--- Version ${v} vs the published tutorial"
  run_in_image Rscript "${TUT}/compare_runs.R" "output_${v:0:1}" --readme || true
done
if [[ -d output_A && -d output_B ]]; then
  echo
  echo "--- Version A vs Version B"
  run_in_image Rscript "${TUT}/compare_runs.R" output_A output_B || true
fi

echo
echo "################ Run times ################"
timing_args=()
for v in A B; do
  [[ -f local_timings/chunk_timings_output_${v}.tsv ]] && timing_args+=("local_${v}=local_timings/chunk_timings_output_${v}.tsv")
done
for v in A B; do
  [[ -f chunk_timings_output_${v}.tsv ]] && timing_args+=("curc_${v}=chunk_timings_output_${v}.tsv")
done
if (( ${#timing_args[@]} )); then
  run_in_image Rscript "${TUT}/compare_timings.R" "${timing_args[@]}" || true
fi

echo
echo "################ Slurm steps (time, peak memory) ################"
sacct -j "${SLURM_JOB_ID}" --format=JobID,JobName%20,Elapsed,MaxRSS,TotalCPU,AllocCPUS -P \
  | tr '|' '\t' | tee slurm_steps.tsv | column -t -s $'\t' || true

echo
echo "Finished $(date). Reports: ${WORK}/output_*/dada2_report.html"
echo "For the whole job, after it ends: seff ${SLURM_JOB_ID}"
