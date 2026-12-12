#!/usr/bin/env bash
# Sample memory and disk use while a pipeline runs; writes a TSV that
# tutorials/chunk_resources.R lines up with the per-chunk timings.
#
#   resource_monitor.sh OUT.tsv FOLDER [INTERVAL_S] [DU_EVERY_N]
#
# Runs on the host (outside the container) until killed. Columns:
#   epoch, time (HH:MM:SS), mem_gb  = proportional memory (PSS) summed over
#   all your processes on this node (counts memory shared between R's forked
#   workers once, unlike RSS), cgroup_gb = the Slurm job's memory as the
#   kernel counts it (includes file cache; blank if not readable),
#   disk_gb = size of FOLDER (measured every DU_EVERY_N samples; blank otherwise).

set -u
out="$1"; folder="$2"; interval="${3:-15}"; du_every="${4:-4}"

# Slurm job memory cgroup, v2 or v1 layout (whichever exists)
cg=""
for f in \
  "/sys/fs/cgroup/system.slice/slurmstepd.scope/job_${SLURM_JOB_ID:-x}/memory.current" \
  "/sys/fs/cgroup/memory/slurm/uid_$(id -u)/job_${SLURM_JOB_ID:-x}/memory.usage_in_bytes"; do
  [[ -r $f ]] && { cg="$f"; break; }
done

printf 'epoch\ttime\tmem_gb\tcgroup_gb\tdisk_gb\n' > "${out}"
n=0
while :; do
  pss_kb=0
  for p in $(pgrep -u "$(id -u)"); do
    v=$(awk '/^Pss:/ {print $2; exit}' "/proc/${p}/smaps_rollup" 2>/dev/null) && pss_kb=$(( pss_kb + ${v:-0} ))
  done
  mem=$(awk -v k="${pss_kb}" 'BEGIN {printf "%.2f", k / 1048576}')
  cgv=""
  [[ -n ${cg} ]] && cgv=$(awk '{printf "%.2f", $1 / 1073741824}' "${cg}" 2>/dev/null)
  disk=""
  if (( n % du_every == 0 )) && [[ -d ${folder} ]]; then
    disk=$(du -sk "${folder}" 2>/dev/null | awk '{printf "%.2f", $1 / 1048576}')
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$(date +%T)" "${mem}" "${cgv}" "${disk}" >> "${out}"
  n=$(( n + 1 ))
  sleep "${interval}"
done
