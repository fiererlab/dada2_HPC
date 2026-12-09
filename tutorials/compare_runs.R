#!/usr/bin/env Rscript
# Compare the results of two pipeline runs, or one run against the published
# Zymo tutorial numbers.
#
#   Rscript compare_runs.R <run_A> <run_B>
#   Rscript compare_runs.R <run_A> --readme
#
# A run is an output folder (e.g. output_A) or its 03_tabletax subfolder.
# Each run needs repset.fasta and seqtab_wTax_mctoolsr.txt (written by every
# version of the tutorial, old server included). tracking_reads.rds is used
# if present.
#
# ASVs are matched by sequence, not by ASV number, because ASV numbers depend
# on table order and can differ between runs with identical ASVs.
#
# Writes asv_comparison.tsv to the current folder.

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 2) {
  stop("Usage: Rscript compare_runs.R <run_A> <run_B | --readme>", call. = FALSE)
}

find_file <- function(run, name) {
  hits <- list.files(run, pattern = paste0("^", gsub(".", "\\.", name, fixed = TRUE), "$"),
                     recursive = TRUE, full.names = TRUE)
  if (!length(hits)) {
    up <- file.path(dirname(normalizePath(run)), name)   # tracking_reads.rds sits one level up
    if (file.exists(up)) return(up)
    return(NA_character_)
  }
  hits[order(nchar(hits))][1]
}

read_run <- function(run) {
  fa <- find_file(run, "repset.fasta")
  tb <- find_file(run, "seqtab_wTax_mctoolsr.txt")
  if (is.na(fa) || is.na(tb)) stop("No repset.fasta / seqtab_wTax_mctoolsr.txt under ", run, call. = FALSE)

  x <- readLines(fa)
  hdr <- x[startsWith(x, ">")]
  seqs <- x[which(startsWith(x, ">")) + 1]
  ids <- sub("^>(\\S+).*$", "\\1", hdr)
  id2seq <- setNames(seqs, ids)

  tab <- utils::read.delim(tb, skip = 1, check.names = FALSE, stringsAsFactors = FALSE)
  names(tab)[1] <- "ASV_ID"
  tax <- tab$taxonomy
  counts <- as.matrix(tab[, setdiff(names(tab), c("ASV_ID", "taxonomy")), drop = FALSE])
  rownames(counts) <- id2seq[tab$ASV_ID]
  # taxonomy string without the trailing ASV_ID, so it compares across runs
  tax <- setNames(sub(";ASV_[0-9]+$", "", tax), id2seq[tab$ASV_ID])

  tr <- find_file(run, "tracking_reads.rds")
  track <- if (!is.na(tr)) readRDS(tr) else NULL
  list(counts = counts, tax = tax, track = track, path = run)
}

compare_tracking <- function(a, b, label_a, label_b) {
  cols <- intersect(setdiff(names(a), "Sample"), setdiff(names(b), "Sample"))
  m <- merge(a[, c("Sample", cols)], b[, c("Sample", cols)], by = "Sample",
             all = TRUE, suffixes = c(".A", ".B"))
  cat("\n== Reads through the pipeline (", label_a, " vs ", label_b, ") ==\n", sep = "")
  diffs <- 0
  for (col in cols) {
    d <- m[[paste0(col, ".B")]] - m[[paste0(col, ".A")]]
    if (any(is.na(d) | d != 0)) {
      diffs <- diffs + 1
      cat(sprintf("  %-9s differs: %s\n", col,
                  paste(sprintf("%s %+d", m$Sample, d)[is.na(d) | d != 0], collapse = ", ")))
    } else {
      cat(sprintf("  %-9s identical\n", col))
    }
  }
  invisible(diffs)
}

A <- read_run(args[1])
label_a <- args[1]

if (args[2] == "--readme") {
  here <- tryCatch(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)))),
                   error = function(e) ".")
  base <- utils::read.delim(file.path(here, "zymo_readme_baseline.tsv"), check.names = FALSE)
  cat("Published Zymo tutorial (dada2 1.32.0): 295 ASVs before chimera removal, 14 after; 83.69% of reads non-chimeric.\n")
  cat(sprintf("This run: %d ASVs after chimera removal.\n", nrow(A$counts)))
  if (is.null(A$track)) {
    cat("No tracking_reads.rds found for ", label_a, "; can't compare read counts.\n", sep = "")
  } else {
    compare_tracking(base, A$track, "README", label_a)
  }
  quit(status = 0)
}

B <- read_run(args[2])
label_b <- args[2]

sa <- rownames(A$counts); sb <- rownames(B$counts)
shared <- intersect(sa, sb)
cat("== ASVs (matched by sequence) ==\n")
cat(sprintf("  %s: %d ASVs | %s: %d ASVs | shared: %d | only in first: %d | only in second: %d\n",
            label_a, length(sa), label_b, length(sb), length(shared),
            length(setdiff(sa, sb)), length(setdiff(sb, sa))))

samples <- union(colnames(A$counts), colnames(B$counts))
all_seqs <- union(sa, sb)
get <- function(run, s, smp) {
  if (s %in% rownames(run$counts) && smp %in% colnames(run$counts)) run$counts[s, smp] else 0
}
rows <- lapply(all_seqs, function(s) {
  ca <- vapply(samples, function(x) get(A, s, x), numeric(1))
  cb <- vapply(samples, function(x) get(B, s, x), numeric(1))
  data.frame(sequence = s,
             in_first = s %in% sa, in_second = s %in% sb,
             total_first = sum(ca), total_second = sum(cb),
             max_sample_diff = max(abs(cb - ca)),
             tax_first = if (s %in% sa) A$tax[[s]] else NA,
             tax_second = if (s %in% sb) B$tax[[s]] else NA,
             stringsAsFactors = FALSE)
})
cmp <- do.call(rbind, rows)
cmp$tax_same <- cmp$tax_first == cmp$tax_second
cmp <- cmp[order(-pmax(cmp$total_first, cmp$total_second)), ]

cat("\n== Counts per sample ==\n")
tot <- data.frame(sample = samples,
                  first = vapply(samples, function(x) if (x %in% colnames(A$counts)) sum(A$counts[, x]) else NA, numeric(1)),
                  second = vapply(samples, function(x) if (x %in% colnames(B$counts)) sum(B$counts[, x]) else NA, numeric(1)))
tot$diff <- tot$second - tot$first
print(tot, row.names = FALSE)

sh <- cmp[cmp$in_first & cmp$in_second, ]
cat(sprintf("\nShared ASVs with identical counts in every sample: %d of %d\n",
            sum(sh$max_sample_diff == 0), nrow(sh)))
cat(sprintf("Shared ASVs with identical taxonomy: %d of %d\n", sum(sh$tax_same, na.rm = TRUE), nrow(sh)))
if (any(!sh$tax_same, na.rm = TRUE)) {
  cat("Taxonomy differences:\n")
  d <- sh[!sh$tax_same, c("tax_first", "tax_second")]
  for (i in seq_len(nrow(d))) cat("  ", d$tax_first[i], "\n  ->", d$tax_second[i], "\n")
}

if (!is.null(A$track) && !is.null(B$track)) compare_tracking(A$track, B$track, label_a, label_b)

utils::write.table(cmp, "asv_comparison.tsv", sep = "\t", row.names = FALSE, quote = FALSE)
cat("\nPer-ASV details written to asv_comparison.tsv\n")

identical_runs <- length(setdiff(sa, sb)) == 0 && length(setdiff(sb, sa)) == 0 &&
  all(sh$max_sample_diff == 0) && all(sh$tax_same, na.rm = TRUE)
cat(if (identical_runs) "\nRESULT: identical ASV tables and taxonomy.\n" else "\nRESULT: the runs differ (details above).\n")
