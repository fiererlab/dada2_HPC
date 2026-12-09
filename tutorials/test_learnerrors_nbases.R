#!/usr/bin/env Rscript
# Does learning the error model from fewer bases change the results?
#
# Reruns learnErrors -> dada -> removeBimeraDenovo on a finished run's
# filtered reads, once per nbases value, exactly as Version B does (same seed,
# randomize = TRUE, qualityType = "FastqQuality", samples not pooled), and
# compares each result with the run's own final ASV table (seqtab_final.rds).
# Reports time per step and how the ASVs and counts differ.
#
#   Rscript test_learnerrors_nbases.R output_B [nbases ...] [--threads N]
#   Rscript test_learnerrors_nbases.R output_B 5e7 2e7 1e7
#
# Default nbases values: 5e7 2e7 1e7. The run's own result (learned with
# nbases = 1e8) is the reference. Writes nbases_test.tsv in the current folder.
# Taxonomy isn't rerun: if the ASV sequences match, taxonomy matches too.

suppressPackageStartupMessages(library(dada2))

a <- commandArgs(trailingOnly = TRUE)
if (!length(a) || a[1] %in% c("-h", "--help")) {
  cat("Usage: Rscript test_learnerrors_nbases.R <output_folder> [nbases ...] [--threads N]\n")
  quit(status = if (length(a)) 0 else 1)
}
ti <- match("--threads", a)
threads <- if (!is.na(ti)) as.integer(a[ti + 1]) else {
  n <- suppressWarnings(as.integer(Sys.getenv("SLURM_CPUS_PER_TASK")))
  if (is.na(n) || n < 1) parallel::detectCores() else n
}
if (!is.na(ti)) a <- a[-c(ti, ti + 1)]
run <- a[1]
nbases_set <- if (length(a) > 1) as.numeric(a[-1]) else c(5e7, 2e7, 1e7)

filt_dir <- file.path(run, "02_filter", "preprocessed_F", "filtered")
ref_file <- file.path(run, "03_tabletax", "seqtab_final.rds")
if (!dir.exists(filt_dir) || !file.exists(ref_file)) {
  stop("Need ", filt_dir, " and ", ref_file, " (a finished Version A/B run)", call. = FALSE)
}
filtFs <- sort(list.files(filt_dir, pattern = "fastq.gz$", full.names = TRUE))
names(filtFs) <- sub("\\.fastq\\.gz$", "", basename(filtFs))
ref <- readRDS(ref_file)

st_out <- system2("seqkit", c("stats", "-T", "-j", threads, shQuote(filtFs)), stdout = TRUE, stderr = FALSE)
total_bases <- sum(as.numeric(gsub(",", "", utils::read.delim(text = st_out)$sum_len)))
cat(sprintf("%d samples, %.3g bases after filtering; reference = %s (learned with nbases = 1e8%s)\n",
            length(filtFs), total_bases, ref_file,
            if (total_bases < 1e8) ", i.e. all bases" else ""))
cat(sprintf("Threads: %d\n\n", threads))

compare <- function(st) {
  a_seq <- colnames(ref); b_seq <- colnames(st)
  shared <- intersect(a_seq, b_seq)
  smp <- intersect(rownames(ref), rownames(st))
  diffs <- abs(ref[smp, shared, drop = FALSE] - st[smp, shared, drop = FALSE])
  only_ref <- setdiff(a_seq, b_seq); only_new <- setdiff(b_seq, a_seq)
  list(asvs = length(b_seq), shared = length(shared),
       only_ref = length(only_ref), only_new = length(only_new),
       reads_in_only_ref = sum(ref[, only_ref, drop = FALSE]),
       reads_in_only_new = sum(st[, only_new, drop = FALSE]),
       identical_counts = sum(colSums(diffs) == 0),
       max_count_diff = if (length(diffs)) max(diffs) else 0,
       total_read_diff = sum(st) - sum(ref))
}

rows <- list()
for (nb in nbases_set) {
  cat(sprintf("== nbases = %g ==\n", nb))
  set.seed(100)
  t_learn <- system.time(
    err <- learnErrors(filtFs, nbases = nb, multithread = threads, randomize = TRUE,
                       qualityType = "FastqQuality", verbose = FALSE)
  )[["elapsed"]]
  t_dada <- system.time({
    dd <- lapply(names(filtFs), function(s) {
      dada(derepFastq(filtFs[[s]], qualityType = "FastqQuality"), err = err,
           multithread = threads, verbose = FALSE)
    })
    names(dd) <- names(filtFs)
    st <- makeSequenceTable(dd)
    st <- removeBimeraDenovo(st, method = "consensus", multithread = threads)
  })[["elapsed"]]
  cmp <- compare(st)
  cat(sprintf("  learnErrors %.0f s, dada + chimeras %.0f s | ASVs %d (shared %d, only in reference %d, new %d) | identical counts for %d/%d shared ASVs, max diff %g reads\n\n",
              t_learn, t_dada, cmp$asvs, cmp$shared, cmp$only_ref, cmp$only_new,
              cmp$identical_counts, cmp$shared, cmp$max_count_diff))
  rows[[length(rows) + 1]] <- data.frame(nbases = nb, learn_seconds = round(t_learn, 1),
                                         dada_chimera_seconds = round(t_dada, 1), cmp)
}

res <- do.call(rbind, rows)
utils::write.table(res, "nbases_test.tsv", sep = "\t", row.names = FALSE, quote = FALSE)
print(res, row.names = FALSE)
cat("\nWritten to nbases_test.tsv\n")
cat("Identical ASVs with identical counts = safe to use that nbases. Small count differences on shared\n",
    "ASVs (a few reads) are expected; new or missing ASVs deserve a look at their abundance.\n", sep = "")
