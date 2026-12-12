#!/usr/bin/env Rscript
# Per-chunk time, peak memory and disk use, from a chunk timings file and a
# resource_monitor.sh log of the same run.
#
#   Rscript chunk_resources.R chunk_timings_output_B.tsv resources_output_B.tsv [--out chunk_resources_output_B.tsv]
#
# peak_mem_gb: highest memory sample taken while the chunk ran (PSS over all
# your processes, so external tools such as cutadapt or dorado count too).
# disk_end_gb: output folder size at the first measurement after the chunk
# ended; disk_added_gb: change since the previous chunk.
# Samples are every ~15 s, so chunks shorter than that may show no sample ("-").

args <- commandArgs(trailingOnly = TRUE)
out <- NULL
if (length(i <- which(args == "--out"))) { out <- args[i + 1]; args <- args[-c(i, i + 1)] }
if (length(args) != 2) stop("usage: chunk_resources.R TIMINGS.tsv RESOURCES.tsv [--out file]")
if (is.null(out)) {
  b <- basename(args[1])
  out <- if (grepl("^chunk_timings_", b)) sub("^chunk_timings_", "chunk_resources_", b) else paste0("chunk_resources_", b)
}
if (normalizePath(out, mustWork = FALSE) %in% normalizePath(args, mustWork = FALSE)) stop("--out would overwrite an input")

tim <- utils::read.delim(args[1], stringsAsFactors = FALSE)
res <- utils::read.delim(args[2], stringsAsFactors = FALSE)
if (!nrow(tim) || !nrow(res)) stop("empty input")

# Chunk start times are clock times (HH:MM:SS); anchor them to the monitor's
# dates, adding a day whenever the clock goes backwards (run past midnight).
tod <- function(x) vapply(strsplit(x, ":"), function(p) sum(as.numeric(p) * c(3600, 60, 1)), numeric(1))
day0 <- res$epoch[1] - tod(res$time[1])
s <- tod(tim$started)
s <- s + 86400 * cumsum(c(0, diff(s) < -3600))
if (s[1] + day0 < res$epoch[1] - 3600) s <- s + 86400   # timings began after midnight
tim$t0 <- day0 + s
tim$t1 <- tim$t0 + tim$seconds

peak <- function(a, b, col) {
  v <- res[[col]][res$epoch >= a & res$epoch <= b + 1]
  v <- v[!is.na(v)]
  if (length(v)) max(v) else NA_real_
}
tim$peak_mem_gb    <- mapply(peak, tim$t0, tim$t1, MoreArgs = list(col = "mem_gb"))
tim$peak_cgroup_gb <- mapply(peak, tim$t0, tim$t1, MoreArgs = list(col = "cgroup_gb"))
disk <- res[!is.na(res$disk_gb), c("epoch", "disk_gb")]
tim$disk_end_gb <- vapply(tim$t1, function(b) {
  d <- disk$disk_gb[disk$epoch >= b]; if (length(d)) d[1] else NA_real_
}, numeric(1))
tim$disk_added_gb <- c(tim$disk_end_gb[1], diff(tim$disk_end_gb))

keep <- c("chunk", "seconds", "peak_mem_gb", "peak_cgroup_gb", "disk_end_gb", "disk_added_gb")
utils::write.table(tim[keep], out, sep = "\t", quote = FALSE, row.names = FALSE, na = "")

# Console table: chunks of 2 s or more
f <- function(x, d = 1) ifelse(is.na(x), "-", formatC(x, format = "f", digits = d))
show <- tim[tim$seconds >= 2, ]
tab <- data.frame(chunk = show$chunk,
                  time = ifelse(show$seconds >= 60, sprintf("%.1f min", show$seconds / 60),
                                sprintf("%.0f s", show$seconds)),
                  `peak mem GB` = f(show$peak_mem_gb),
                  `disk GB` = f(show$disk_end_gb, 2),
                  `added GB` = f(show$disk_added_gb, 2),
                  check.names = FALSE)
cat("\nPer chunk: time, peak memory, output folder size (chunks under 2 s hidden)\n\n")
print(tab, row.names = FALSE, right = TRUE)
cat(sprintf("\nWhole run: peak memory %s GB (job cgroup incl. file cache: %s); output folder %s GB at the end\n",
            f(max(res$mem_gb, na.rm = TRUE)),
            if (all(is.na(res$cgroup_gb))) "not readable" else paste(f(max(res$cgroup_gb, na.rm = TRUE)), "GB"),
            f(utils::tail(disk$disk_gb, 1), 2)))
cat("Written to", out, "\n")
