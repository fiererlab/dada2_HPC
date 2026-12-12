#!/bin/bash
# Zymo test run on CURC Alpine: renders the tutorial(s) inside the dada2-hpc
# container on one acpu node, then compares results and run times.
#
#   sbatch zymo_test.sbatch                         # A and B, in /projects/$USER/zymo_test
#   sbatch zymo_test.sbatch /path/to/folder         # or another folder
#   sbatch --export=ALL,VERSIONS=B_improved zymo_test.sbatch   # only one version
#
# Check first, on a login node (seconds, nothing submitted):
#   bash zymo_test.sbatch /path/to/folder
#
# The folder must contain: sup_calls.fastq.gz, barcode_map.xlsx, and the two
# taxonomy files (default SILVA 138.1 names; others via TAX_TRAIN= and
# TAX_SPECIES=, as file names in the folder or full paths), e.g.
#   sbatch --export=ALL,VERSIONS=B_improved,TAX_TRAIN=silva_nr99_v138.2_toGenus_trainset.fa.gz,TAX_SPECIES=silva_v138.2_assignSpecies.fa.gz \
#     zymo_test.sbatch /path/to/folder
# (CURC's sbatch does not pass your shell's variables into the job; use --export.)
# The tutorial Rmds and Version A's barcode_arrangement_16S.toml are copied
# from the repo clone (/projects/$USER/dada2_HPC) if they aren't there.
#
# Optional: to compare with your local run, copy its timing files into
#   <folder>/local_timings/chunk_timings_output_A.tsv and ..._output_B.tsv
#
# Each version runs as its own Slurm step, so afterwards
#   sacct -j <jobid> --format=JobID,JobName%20,Elapsed,MaxRSS,TotalCPU,AllocCPUS
# shows time and peak memory per version, and  seff <jobid>  the whole job.
#
# Outputs in the folder: output_A/, output_B/ (each with dada2_report.html),
# chunk_timings_output_{A,B}.tsv, timing_comparison.tsv, resources_output_{A,B}.tsv
# (memory/disk samples every 15 s), chunk_resources_output_{A,B}.tsv (per step),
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
# Taxonomy databases: file names in the folder, or full paths
TAX_TRAIN="${TAX_TRAIN:-silva_nr99_v138.1_train_set.fa.gz}"
TAX_SPECIES="${TAX_SPECIES:-silva_species_assignment_v138.1.fa.gz}"
CORES="${SLURM_CPUS_PER_TASK:-0}"
# Scripts, tutorials and the TOML template come from your clone of the repo
# (so fixes work before the image is rebuilt).
REPO="${REPO:-/projects/${USER}/dada2_HPC}"
TUT="${REPO}/tutorials"
MONITOR="${REPO}/curc/resource_monitor.sh"

# ---- Checks: all problems are listed at once. Run  bash zymo_test.sbatch [folder]
# on a login node to do only these checks, before waiting in the queue.
problems=()
[[ -f "${MONITOR}" && -f "${TUT}/chunk_resources.R" ]] \
  || problems+=("Repo clone missing or out of date at ${REPO}: cd there and git pull (or git clone it)")
[[ -f "${SIF}" ]] || problems+=("No image at ${SIF}: run curc/install_dada2_hpc.sh first")
if [[ ! -d "${WORK}" ]]; then
  problems+=("No such folder: ${WORK}")
else
  for f in sup_calls.fastq.gz barcode_map.xlsx "${TAX_TRAIN}" "${TAX_SPECIES}"; do
    [[ ${f} == /* ]] && path="${f}" || path="${WORK}/${f}"
    if [[ -L "${path}" && ! -e "${path}" ]]; then
      problems+=("${path} is a link to a file that doesn't exist: $(readlink "${path}")")
    elif [[ ! -f "${path}" ]]; then
      problems+=("Missing ${path}")
    elif [[ ! -s "${path}" ]]; then
      problems+=("${path} is empty (incomplete copy?)")
    fi
  done
  # Version A's dorado TOML template: copied from the repo if not there
  if [[ " ${VERSIONS} " == *" A_baseline "* ]]; then
    toml="${WORK}/barcode_arrangement_16S.toml"
    [[ -L "${toml}" && ! -e "${toml}" ]] && rm -f "${toml}"   # broken link
    if [[ ! -f "${toml}" ]]; then
      if [[ -f "${TUT}/barcode_arrangement_16S.toml" ]]; then
        cp "${TUT}/barcode_arrangement_16S.toml" "${toml}" && echo "Copied barcode_arrangement_16S.toml from ${TUT}"
      else
        problems+=("Missing ${toml} (needed by Version A), and no copy in ${TUT}")
      fi
    fi
  fi
fi
if (( ${#problems[@]} )); then
  echo "Can't run:" >&2
  printf '  - %s\n' "${problems[@]}" >&2
  exit 1
fi
if [[ -z "${SLURM_JOB_ID:-}" ]]; then
  echo "All checks passed for ${WORK} (versions: ${VERSIONS}; taxonomy: ${TAX_TRAIN}, ${TAX_SPECIES})."
  # CURC's sbatch doesn't pass your shell's variables into the job, so the
  # settings are spelled out with --export.
  echo "Submit with:"
  echo "  cd ${WORK} && sbatch --export=ALL,VERSIONS=\"${VERSIONS}\",TAX_TRAIN=${TAX_TRAIN},TAX_SPECIES=${TAX_SPECIES} \\"
  echo "    ${BASH_SOURCE[0]} ${WORK}"
  echo "(add --cpus-per-task=N --mem=XG --time=HH:MM:SS after sbatch to change the resources)"
  exit 0
fi
# -----------------------------------------------------------------------------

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
echo "Taxonomy: ${TAX_TRAIN} / ${TAX_SPECIES}"

for v in ${VERSIONS}; do
  rmd="dada2_ONT_16S_zymo_${v}.Rmd"
  [[ -f "${rmd}" ]] || cp "${TUT}/${rmd}" .
  echo
  echo "=== Version ${v}: started $(date +%T)"
  t0=$(date +%s)
  # Memory and disk sampler for this version (host side; stopped below)
  out_dir="output_${v:0:1}"
  bash "${MONITOR}" "resources_${out_dir}.tsv" "${WORK}/${out_dir}" 15 4 &
  mon_pid=$!
  # Own Slurm step per version (named after it) for per-version sacct stats.
  # srun does not inherit --cpus-per-task, so pass it.
  srun --ntasks=1 --cpus-per-task="${CORES}" --job-name="zymo_${v}" \
    apptainer exec --cleanenv \
      --env "SLURM_CPUS_PER_TASK=${CORES}" \
      --bind /projects,"/scratch/alpine/${USER}" \
      --pwd "${WORK}" \
      "${SIF}" \
      Rscript -e "rmarkdown::render('${rmd}', params = list(work_dir = '${WORK}', tax_train = '${TAX_TRAIN}', tax_species = '${TAX_SPECIES}'))"
  kill "${mon_pid}" 2>/dev/null || true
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
echo "################ Memory and disk per step ################"
for v in A B; do
  if [[ -f chunk_timings_output_${v}.tsv && -f resources_output_${v}.tsv ]]; then
    echo; echo "--- Version ${v}"
    run_in_image Rscript "${TUT}/chunk_resources.R" "chunk_timings_output_${v}.tsv" "resources_output_${v}.tsv" || true
  fi
done

echo
echo "################ Slurm steps (time, peak memory) ################"
sacct -j "${SLURM_JOB_ID}" --format=JobID,JobName%20,Elapsed,MaxRSS,TotalCPU,AllocCPUS -P \
  | tr '|' '\t' | tee slurm_steps.tsv | column -t -s $'\t' || true

echo
echo "Finished $(date). Reports: ${WORK}/output_*/dada2_report.html"
echo "For the whole job, after it ends: seff ${SLURM_JOB_ID}"
