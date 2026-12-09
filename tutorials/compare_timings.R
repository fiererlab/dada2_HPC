#!/usr/bin/env Rscript
# Side-by-side run times per tutorial chunk from chunk_timings_*.tsv files.
#
#   Rscript compare_timings.R LABEL=file.tsv LABEL=file.tsv [...] [--out timing_comparison.tsv]
#
# Example:
#   Rscript compare_timings.R local_A=local_timings/chunk_timings_output_A.tsv \
#     local_B=local_timings/chunk_timings_output_B.tsv \
#     curc_A=chunk_timings_output_A.tsv curc_B=chunk_timings_output_B.tsv
#
# Chunks are matched by label; a chunk missing from a run shows as "-".
# The last column(s) give each run's total relative to the first run.

args <- commandArgs(trailingOnly = TRUE)
out <- "timing_comparison.tsv"
if (length(i <- which(args == "--out"))) { out <- args[i + 1]; args <- args[-c(i, i + 1)] }
if (!length(args)) stop("usage: compare_timings.R LABEL=file.tsv [LABEL=file.tsv ...] [--out file]")

runs <- list()
for (a in args) {
  if (grepl("=", a, fixed = TRUE)) {
    label <- sub("=.*", "", a); path <- sub("^[^=]*=", "", a)
  } else {
    path <- a; label <- sub("^chunk_timings_", "", sub("\\.tsv$", "", basename(a)))
  }
  if (!file.exists(path)) { message("Skipping ", label, ": no file ", path); next }
  d <- utils::read.delim(path, stringsAsFactors = FALSE)
  if (!all(c("chunk", "seconds") %in% names(d))) stop(path, " is not a chunk timings file")
  d <- stats::aggregate(seconds ~ chunk, d, sum)   # a re-run chunk appears twice; add them
  # keep first-seen order
  d <- d[order(match(d$chunk, utils::read.delim(path, stringsAsFactors = FALSE)$chunk)), ]
  runs[[label]] <- d
}
if (!length(runs)) stop("no timing files found")

# Union of chunk labels, in order of first appearance across runs
chunks <- unique(unlist(lapply(runs, `[[`, "chunk")))
tab <- data.frame(chunk = chunks, stringsAsFactors = FALSE)
for (l in names(runs)) tab[[l]] <- runs[[l]]$seconds[match(chunks, runs[[l]]$chunk)]

totals <- vapply(names(runs), function(l) sum(tab[[l]], na.rm = TRUE), numeric(1))

fmt <- function(s) ifelse(is.na(s), "-",
                   ifelse(s >= 60, sprintf("%.1f min", s / 60), sprintf("%.0f s", s)))
show <- tab
for (l in names(runs)) show[[l]] <- fmt(tab[[l]])
# Hide chunks that took under 2 s in every run, to keep the table readable
keep <- apply(as.matrix(tab[names(runs)]), 1, function(r) any(r >= 2, na.rm = TRUE))
show <- show[keep, , drop = FALSE]
show <- rbind(show, c("TOTAL", fmt(totals)))
if (length(runs) > 1) {
  rel <- c("vs first run", sprintf("%.2fx", totals / totals[1]))
  show <- rbind(show, rel)
}

w <- pmax(nchar(names(show)), apply(show, 2, function(x) max(nchar(x))))
row_out <- function(x) cat(formatC(x[1], width = -w[1]), " ",
                           paste(mapply(function(v, n) formatC(v, width = n), x[-1], w[-1]),
                                 collapse = "  "), "\n", sep = "")
cat("\nRun time per chunk (chunks under 2 s everywhere hidden)\n\n")
row_out(names(show))
for (i in seq_len(nrow(show))) row_out(unlist(show[i, ]))

tab_out <- rbind(tab, c("TOTAL", totals))
utils::write.table(tab_out, out, sep = "\t", quote = FALSE, row.names = FALSE)
cat("\nSeconds per chunk written to", out, "\n")
