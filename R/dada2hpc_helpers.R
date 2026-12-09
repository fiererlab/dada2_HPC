# dada2hpc_helpers.R
#
# Shared helper functions for the lab's ONT DADA2 pipeline. Used by the
# step-by-step Rmd tutorials (GUI) and, later, by the batch runner, so both
# get the same quality-of-life fixes.
#
# Load with:  source("dada2hpc_helpers.R")   (or the copy in the image at
# /opt/dada2-hpc/R/dada2hpc_helpers.R)
#
# Nothing here changes the science: these functions only handle files,
# settings and bookkeeping, or run the same tools faster.

# ---------------------------------------------------------------------------
# Threads
# ---------------------------------------------------------------------------

#' Number of threads to use: the Slurm allocation if running under Slurm,
#' otherwise every core on the machine.
dada2hpc_threads <- function() {
  n <- suppressWarnings(as.integer(Sys.getenv("SLURM_CPUS_PER_TASK")))
  if (is.na(n) || n < 1) n <- parallel::detectCores()
  n
}

# ---------------------------------------------------------------------------
# Amplicon presets
# ---------------------------------------------------------------------------
# Construct and primer details per amplicon, taken from the lab's tutorials
# and template .toml files.
#   reorient_adapter : cutadapt -g linked adapter for reorienting reads
#   discard_untrimmed: drop reads without the construct at reorientation
#   mask1_rear       : sequence after the barcode (dorado arrangement)
#   FWD, REV         : primers (not reverse complemented)
#   orientation      : "forward" -> primer trim with -g FWD -a rc(REV)
#                      "flipped" -> -g REV -a rc(FWD) (barcode on the REV primer)

dada2hpc_presets <- list(
  "16S" = list(
    reorient_adapter = "NNNNNNNNNNNNTATGGTAATTGTGTGYCAGCMGCCGCGGTAA;min_overlap=43...ATTAGAWACCCBNGTAGTCCGGCTGGCTGACT;min_overlap=32",
    discard_untrimmed = FALSE,
    mask1_rear = "TATGGTAATTGTGTGYCAGCMGCCGCGGTAA",
    FWD = "GTGYCAGCMGCCGCGGTAA", REV = "GGACTACNVGGGTWTCTAAT",
    orientation = "forward"),
  "ITS" = list(
    reorient_adapter = "NNNNNNNNNNNNAGTCAGTCAGATGCTGCGTTCTTCATCGATGC;min_overlap=44...TTACTTCCTCTAAATGACCAAGCC;min_overlap=24",
    discard_untrimmed = FALSE,
    mask1_rear = "AGTCAGTCAGATGCTGCGTTCTTCATCGATGC",
    FWD = "CTTGGTCATTTAGAGGAAGTAA", REV = "GCTGCGTTCTTCATCGATGC",
    orientation = "flipped"),
  "trnL_single" = list(
    reorient_adapter = "NNNNNNNNNNNNAGTCAGTCAGCCATTGAGTCTCTGCACCTATC;min_overlap=44...CGTAGCGTCTACCGATTTCGAAGTACCACA;min_overlap=30",
    discard_untrimmed = TRUE,   # as in the BioWatch trnL script
    mask1_rear = "AGTCAGTCAGCCATTGAGTCTCTGCACCTATC",
    FWD = "CGAAATCGGTAGACGCTACG", REV = "CCATTGAGTCTCTGCACCTATC",
    orientation = "flipped"),
  "trnL_twostep" = list(
    reorient_adapter = "NNNNNNNNNNNNGTCTCGTGGGCTCGGAGATGTGTATAAGAGACAGCCATTGAGTCTCTGCACCTATC;min_overlap=68...CGTAGCGTCTACCGATTTCGCTGTCTCTTATACACATCTGACGCTGCCGACGAGCGATCTA;min_overlap=61",
    discard_untrimmed = FALSE,
    # No template .toml in the project for two-step trnL: derived from the
    # reorientation construct (everything after the 12 N barcode). UNVERIFIED.
    mask1_rear = "GTCTCGTGGGCTCGGAGATGTGTATAAGAGACAGCCATTGAGTCTCTGCACCTATC",
    FWD = "CGAAATCGGTAGACGCTACG", REV = "CCATTGAGTCTCTGCACCTATC",
    orientation = "flipped"),
  "CO1" = list(
    reorient_adapter = "NNNNNNNNNNNNAGTCAGTCAGCCWACTAATCAATTWCCAAATCCTCC;min_overlap=48...CCAAAAATAAAATATAAWGTTCCAATATCTACGAGCACCGCA;min_overlap=42",
    discard_untrimmed = FALSE,
    mask1_rear = "AGTCAGTCAGCCWACTAATCAATTWCCAAATCCTCC",
    FWD = "AGATATTGGAACWTTATATTTTATTTTTGG", REV = "WACTAATCAATTWCCAAATCCTCC",
    orientation = "flipped")
)

#' Look up an amplicon preset by name (case-insensitive).
get_preset <- function(amplicon) {
  i <- match(tolower(amplicon), tolower(names(dada2hpc_presets)))
  if (is.na(i)) stop("Unknown amplicon '", amplicon, "'. Choose one of: ",
                     paste(names(dada2hpc_presets), collapse = ", "))
  p <- dada2hpc_presets[[i]]
  p$name <- names(dada2hpc_presets)[i]
  p
}

#' cutadapt primer-trimming flags for a preset (as in the tutorials).
primer_trim_flags <- function(preset, times = 1, min_length = 50) {
  rc <- function(x) as.character(Biostrings::reverseComplement(Biostrings::DNAString(x)))
  g <- if (preset$orientation == "forward") preset$FWD else preset$REV
  a <- if (preset$orientation == "forward") rc(preset$REV) else rc(preset$FWD)
  c("-g", g, "-a", a, if (times > 1) c("-n", times), "--minimum-length", min_length)
}

# ---------------------------------------------------------------------------
# Barcode map -> barcodes.fasta + barcode_map.xlsx + dorado arrangement .toml
# ---------------------------------------------------------------------------

.is_dna <- function(x) grepl("^[ACGTN]+$", toupper(trimws(as.character(x))))

#' Read a barcode/sample mapping file.
#'
#' Accepts .xlsx/.xls/.csv/.tsv/.txt, with or without a header row. Barcodes
#' are taken from a column named Sequence/Barcode (or column 1 if headerless)
#' and sample IDs from a column named sampleID/Sample (or column 2). An
#' existing barcodeID column (e.g. a barcode_map.xlsx written by a previous
#' run) is ignored and regenerated in file order.
#'
#' Stops with a clear message on non-DNA barcodes or duplicate barcodes.
#' @return data.frame with Sequence, sampleID, barcodeID (BC001, BC002, ...)
read_barcode_map <- function(file) {
  if (!file.exists(file)) stop("Barcode file not found: ", file)
  ext <- tolower(tools::file_ext(file))
  raw <- switch(ext,
    xlsx = , xls = readxl::read_excel(file, sheet = 1, col_names = FALSE,
                                      col_types = "text", .name_repair = "minimal"),
    csv  = utils::read.csv(file, header = FALSE, colClasses = "character",
                           strip.white = TRUE, check.names = FALSE),
    tsv  = , txt = utils::read.delim(file, header = FALSE, colClasses = "character",
                                     strip.white = TRUE, check.names = FALSE),
    stop("Unsupported barcode file type '.", ext, "' (use .xlsx, .csv or .tsv)")
  )
  raw <- as.data.frame(raw, stringsAsFactors = FALSE)
  raw[] <- lapply(raw, function(x) trimws(ifelse(is.na(x), "", x)))
  raw <- raw[rowSums(raw != "") > 0, , drop = FALSE]          # drop blank rows
  if (ncol(raw) < 2) stop("Barcode file needs at least two columns (barcode, sample ID).")

  seq_col <- 1; id_col <- 2
  if (!.is_dna(raw[1, 1])) {                                   # header row present
    hdr <- tolower(gsub("[^a-z]", "", tolower(raw[1, ])))
    raw <- raw[-1, , drop = FALSE]
    s <- match(TRUE, hdr %in% c("sequence", "barcode", "barcodesequence", "seq"))
    i <- match(TRUE, hdr %in% c("sampleid", "sample", "samplename", "id"))
    if (!is.na(s)) seq_col <- s
    if (!is.na(i)) id_col  <- i
  }

  mf <- data.frame(Sequence = toupper(raw[[seq_col]]),
                   sampleID = raw[[id_col]],
                   stringsAsFactors = FALSE)
  bad <- which(!.is_dna(mf$Sequence))
  if (length(bad)) {
    stop("These barcode rows aren't DNA sequences: ",
         paste0(bad, ": '", mf$Sequence[bad], "'", collapse = ", "))
  }
  dup <- unique(mf$Sequence[duplicated(mf$Sequence)])
  if (length(dup)) stop("Duplicate barcodes in ", basename(file), ": ", paste(dup, collapse = ", "))
  dup_id <- unique(mf$sampleID[duplicated(mf$sampleID)])
  if (length(dup_id)) warning("Duplicate sample IDs: ", paste(dup_id, collapse = ", "))
  if (length(unique(nchar(mf$Sequence))) > 1) {
    warning("Barcodes have different lengths: ",
            paste(sort(unique(nchar(mf$Sequence))), collapse = ", "))
  }

  mf$barcodeID <- sprintf("BC%03d", seq_len(nrow(mf)))
  message(nrow(mf), " barcodes read from ", basename(file),
          " (", mf$barcodeID[1], "-", mf$barcodeID[nrow(mf)], ")")
  mf
}

#' Write barcodes.fasta and barcode_map.xlsx into out_dir, exactly as the
#' original make_demux_files() did.
#' @return list(fasta = path, map = path, n = number of barcodes)
write_demux_files <- function(mf, out_dir) {
  dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
  fasta <- file.path(out_dir, "barcodes.fasta")
  writeLines(as.vector(rbind(paste0(">", mf$barcodeID), mf$Sequence)), fasta)
  map <- file.path(out_dir, "barcode_map.xlsx")
  writexl::write_xlsx(mf[, c("Sequence", "sampleID", "barcodeID")], map,
                      format_headers = FALSE)
  list(fasta = fasta, map = map, n = nrow(mf))
}

#' Copy a dorado arrangement .toml, setting last_index to the number of
#' barcodes, so it never has to be edited by hand.
#' @return path to the written .toml
write_arrangement_toml_from_template <- function(template, n_barcodes, out_file) {
  if (!file.exists(template)) stop("Arrangement template not found: ", template)
  x <- readLines(template)
  i <- grep("^\\s*last_index\\s*=", x)
  if (length(i) != 1) stop("Expected exactly one 'last_index =' line in ", template)
  old <- sub("^\\s*last_index\\s*=\\s*([0-9]+).*$", "\\1", x[i])
  x[i] <- sub("=\\s*[0-9]+", paste("=", n_barcodes), x[i])
  writeLines(x, out_file)
  message("Arrangement written to ", out_file, " (last_index ", old, " -> ", n_barcodes, ")")
  out_file
}

#' Build a dorado arrangement .toml from scratch, using the lab's standard
#' scoring settings (taken from the lab's template .toml files). Only the
#' sequence after the barcode (mask1_rear) differs between amplicons.
#' @return path to the written .toml
write_arrangement_toml <- function(mask1_rear, n_barcodes, out_file) {
  x <- c(
    "[arrangement]",
    'name = "custom_barcode"',
    'mask1_front = ""',
    sprintf('mask1_rear = "%s"', mask1_rear),
    'barcode1_pattern = "BC%03i"',
    "first_index = 1",
    sprintf("last_index = %d", n_barcodes),
    "",
    "[scoring]",
    "max_barcode_penalty = 1",
    "min_barcode_penalty_dist = 1",
    "min_separation_only_dist = 100",
    "min_flank_score = 0.5",
    "flank_left_pad = 0",
    "flank_right_pad = 0"
  )
  writeLines(x, out_file)
  message("Arrangement written to ", out_file, " (", n_barcodes, " barcodes)")
  out_file
}

# ---------------------------------------------------------------------------
# Demultiplexing clean-up
# ---------------------------------------------------------------------------

#' Tidy dorado demux output into demux_dir/BC001.fastq, BC002.fastq, ...
#'
#' Finds per-barcode fastq files by the barcode number in their name
#' (works for "...barcode001.fastq" and "...BC001.fastq", flat or nested),
#' deletes unclassified reads, and reports reads per barcode. Replaces the
#' original "delete the last file" + substr(nchar - 15) renaming, which
#' depended on dorado's exact file naming.
#'
#' @param n_barcodes expected number of barcodes (for the summary)
#' @return sorted vector of renamed fastq paths
collect_demux_files <- function(demux_dir, n_barcodes = NULL) {
  files <- list.files(demux_dir, pattern = "\\.fastq(\\.gz)?$",
                      recursive = TRUE, full.names = TRUE)
  if (!length(files)) stop("No fastq files found under ", demux_dir)
  base <- basename(files)
  unclassified <- grepl("unclassified", base, ignore.case = TRUE)
  num <- suppressWarnings(as.integer(
    sub("^.*(?:BC|barcode)0*([0-9]+)\\.fastq(\\.gz)?$", "\\1", base, perl = TRUE)))
  keep <- !unclassified & !is.na(num) &
    grepl("(BC|barcode)[0-9]+\\.fastq(\\.gz)?$", base)

  # Read counts with seqkit (fast); plain R line counting if seqkit is missing
  counts <- if (nzchar(Sys.which("seqkit"))) {
    unname(count_reads(files, threads = dada2hpc_threads()))
  } else {
    vapply(files, function(f) {
      con <- if (grepl("\\.gz$", f)) gzfile(f, "r") else file(f, "r")
      on.exit(close(con))
      n <- 0L
      while (length(chunk <- readLines(con, n = 400000L))) n <- n + length(chunk)
      n %/% 4L
    }, integer(1), USE.NAMES = FALSE)
  }
  total <- sum(counts)
  n_unclass <- sum(counts[unclassified | !keep])

  ids <- sprintf("BC%03d", num[keep])
  if (anyDuplicated(ids)) stop("More than one demux file per barcode: ",
                               paste(unique(ids[duplicated(ids)]), collapse = ", "))
  ext <- ifelse(grepl("\\.gz$", base[keep]), ".fastq.gz", ".fastq")
  dest <- file.path(demux_dir, paste0(ids, ext))
  ok <- file.rename(files[keep], dest)
  if (!all(ok)) stop("Could not rename: ", paste(files[keep][!ok], collapse = ", "))
  unlink(files[!keep])
  # remove any now-empty subfolders dorado created
  subdirs <- list.dirs(demux_dir, recursive = TRUE, full.names = TRUE)[-1]
  for (d in rev(subdirs)) if (!length(list.files(d, all.files = TRUE, no.. = TRUE))) unlink(d, recursive = TRUE)

  summary <- data.frame(barcodeID = ids, reads = counts[keep], row.names = NULL)
  summary <- summary[order(summary$barcodeID), ]
  message(sprintf("Demux: %d of %d reads classified (%.1f%%); %d unclassified reads deleted.",
                  total - n_unclass, total, 100 * (total - n_unclass) / max(total, 1), n_unclass))
  if (!is.null(n_barcodes)) {
    missing <- setdiff(sprintf("BC%03d", seq_len(n_barcodes)), ids)
    if (length(missing)) message("No reads for: ", paste(missing, collapse = ", "))
  }
  if (total > 0 && (total - n_unclass) / total < 0.5) {
    warning("Fewer than half of the reads were assigned to a barcode. ",
            "Check that the barcode file matches this run and the arrangement .toml matches the construct.")
  }
  print(summary, row.names = FALSE)
  sort(dest)
}

# ---------------------------------------------------------------------------
# Primer checks
# ---------------------------------------------------------------------------

#' All four orientations of a primer (same as the tutorials' allOrients()).
all_orients <- function(primer) {
  dna <- Biostrings::DNAString(primer)
  orients <- c(Forward = dna, Complement = Biostrings::complement(dna),
               Reverse = Biostrings::reverse(dna),
               RevComp = Biostrings::reverseComplement(dna))
  sapply(orients, toString)
}

#' Primer-hit table for every sample: the same counts as the tutorials'
#' rbind(sapply(..., primerHits)) blocks, but for any number of samples.
#' Each file is read once (not 8 times) and samples run in parallel.
#' @return data.frame: one row per sample x primer, columns per orientation
primer_hit_table <- function(files, FWD, REV, cores = 1) {
  pats <- list(FWD = all_orients(FWD), REV = all_orients(REV))
  one <- function(fn) {
    sr <- ShortRead::sread(ShortRead::readFastq(fn))
    do.call(rbind, lapply(names(pats), function(p) {
      hits <- vapply(pats[[p]], function(s)
        sum(Biostrings::vcountPattern(s, sr, fixed = FALSE) > 0), numeric(1))
      data.frame(sample = sub("\\.fastq(\\.gz)?$", "", basename(fn)),
                 primer = paste0(p, ".ForwardReads"), t(hits), check.names = FALSE)
    }))
  }
  res <- if (cores > 1) parallel::mclapply(files, one, mc.cores = cores) else lapply(files, one)
  do.call(rbind, res)
}

#' Where leftover primer hits sit in each read (start / middle / end).
#' Helps tell genuine untrimmed primers at read ends from primer-like
#' sequence inside chimeric or concatenated reads.
#' @param edge fraction of the read length counted as "start" or "end"
primer_position_table <- function(files, FWD, REV, cores = 1, edge = 0.2) {
  pats <- c(paste0("FWD.", names(all_orients(FWD))), paste0("REV.", names(all_orients(REV))))
  seqs <- c(all_orients(FWD), all_orients(REV)); names(seqs) <- pats
  one <- function(fn) {
    sr <- ShortRead::sread(ShortRead::readFastq(fn))
    w <- Biostrings::width(sr)
    do.call(rbind, lapply(pats, function(p) {
      m <- Biostrings::vmatchPattern(seqs[[p]], sr, fixed = FALSE)
      n <- lengths(m)
      if (!sum(n)) return(NULL)
      st <- unlist(Biostrings::startIndex(m)); en <- unlist(Biostrings::endIndex(m))
      rl <- rep(w, n)
      where <- ifelse(st <= edge * rl, "start", ifelse(en >= (1 - edge) * rl, "end", "middle"))
      data.frame(sample = sub("\\.fastq(\\.gz)?$", "", basename(fn)), pattern = p,
                 reads_with_hit = sum(n > 0), start = sum(where == "start"),
                 middle = sum(where == "middle"), end = sum(where == "end"))
    }))
  }
  res <- if (cores > 1) parallel::mclapply(files, one, mc.cores = cores) else lapply(files, one)
  out <- do.call(rbind, res)
  if (is.null(out)) {
    message("No primer hits left in any sample.")
    return(invisible(data.frame()))
  }
  out
}

# ---------------------------------------------------------------------------
# Running tools
# ---------------------------------------------------------------------------

#' Run shell commands, several at a time. Stops if any command fails.
#' Each command runs under bash with pipefail, so a failure anywhere in a
#' pipe (e.g. chopper | pigz) is caught.
run_commands <- function(cmds, jobs = 1) {
  run1 <- function(cmd) system2("bash", c("-o", "pipefail", "-c", shQuote(cmd)))
  status <- if (jobs > 1) unlist(parallel::mclapply(cmds, run1, mc.cores = jobs,
                                                     mc.preschedule = FALSE))
            else vapply(cmds, run1, integer(1))
  failed <- which(status != 0)
  if (length(failed)) stop("Command(s) failed:\n", paste(cmds[failed], collapse = "\n"))
  invisible(status)
}

#' Split a thread budget across n tasks: how many to run at once, and how
#' many threads each gets.
split_threads <- function(threads, n_tasks) {
  jobs <- max(1L, min(as.integer(n_tasks), as.integer(threads)))
  list(jobs = jobs, per_job = max(1L, as.integer(threads) %/% jobs))
}

#' Read counts for fastq files (gzipped or not), using seqkit.
#' Same numbers as length(readFastq(f)), without loading reads into memory.
#' @return named integer vector (names = sample names)
count_reads <- function(files, threads = 1) {
  if (!length(files)) return(integer(0))
  out <- system2("seqkit", c("stats", "-T", "-j", threads, shQuote(files)),
                 stdout = TRUE, stderr = FALSE)   # stderr: progress bar
  tab <- utils::read.delim(text = out, check.names = FALSE)
  n <- as.integer(gsub(",", "", tab$num_seqs))
  names(n) <- sub("\\.fastq(\\.gz)?$", "", basename(tab$file))
  n
}

# ---------------------------------------------------------------------------
# Inline QC plots (replace NanoPlot when stepping through in RStudio)
# ---------------------------------------------------------------------------
# Statistics go to <project>/qc/<stage>/, the same place the end-of-run report
# (dada2hpc_report.R) looks, so the report reuses them instead of recomputing.

.dada2hpc_find <- function(name, subdir) {
  cands <- c(file.path(getwd(), name),
             file.path(Sys.getenv("DADA2_HPC_HOME", "/opt/dada2-hpc"), subdir, name))
  hit <- cands[file.exists(cands)][1]
  if (is.na(hit)) stop("Can't find ", name, " (looked in: ", paste(cands, collapse = ", "), ")")
  hit
}

.dada2hpc_python <- function() {
  if (file.exists("/usr/bin/python3")) "/usr/bin/python3" else "python3"
}

#' Length and mean-quality statistics for one pipeline step.
#' Mean quality is computed exactly as chopper computes it.
#' @param stage one of raw, reoriented, demux, chopper, filtN, primer_trimmed, filtered
#' @return list(summary = per-file stats, lenq = pooled length x quality histogram)
qc_stage <- function(files, stage, project_dir, threads = 1) {
  files <- files[file.exists(files)]
  if (!length(files)) stop("No files for QC step '", stage, "'")
  out <- file.path(project_dir, "qc", stage)
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  single <- stage %in% c("raw", "reoriented")
  args <- c(shQuote(.dada2hpc_find("dada2hpc_readstats.py", "scripts")), "--out", shQuote(out),
            if (single) c("--name", stage) else c("--threads", threads), shQuote(files))
  if (system2(.dada2hpc_python(), args, stdout = FALSE) != 0) stop("Read statistics failed for ", stage)
  nm <- if (single) stage else sub("\\.f(ast)?q(\\.gz)?$", "", basename(files))
  summ <- do.call(rbind, lapply(file.path(out, paste0(nm, ".summary.tsv")), utils::read.delim))
  lenq <- do.call(rbind, lapply(file.path(out, paste0(nm, ".lenq.tsv.gz")), utils::read.delim))
  lenq <- stats::aggregate(n ~ length + q, data = lenq, FUN = sum)
  list(summary = summ, lenq = lenq)
}

#' Show read length / quality plots for a step, inline (RStudio) or in a render.
#'
#' @param length_window c(min, max) length limits to draw (and to use for the
#'   reads-kept curve)
#' @param minq quality cutoff to draw
#' @param q_curve also plot % reads kept at each chopper quality cutoff
#' @param q10_length read length for the "10% error-free" guide line
#' @return the statistics (invisibly)
show_qc <- function(files, stage, project_dir, threads = 1, length_window = NULL,
                    minq = NULL, q_curve = FALSE, q10_length = NULL) {
  s <- qc_stage(files, stage, project_dir, threads)
  sm <- s$summary
  tot <- data.frame(step = stage, files = nrow(sm), reads = sum(sm$reads), bases = sum(as.numeric(sm$bases)),
                    mean_length = round(sum(sm$mean_length * sm$reads) / sum(sm$reads), 1),
                    mean_q = round(sum(sm$mean_q * sm$reads, na.rm = TRUE) / sum(sm$reads), 2),
                    pct_q20 = round(sum(sm$pct_q20 * sm$reads) / sum(sm$reads), 1),
                    pct_q30 = round(sum(sm$pct_q30 * sm$reads) / sum(sm$reads), 1))
  print(tot, row.names = FALSE)

  lq <- s$lenq
  wq <- function(x, w, p) { o <- order(x); x[o][which(cumsum(w[o]) >= p * sum(w))[1]] }
  xmax <- max(wq(lq$length, lq$n, 0.995) * 1.3, if (!is.null(length_window)) length_window[2] * 1.1)
  xmin <- min(wq(lq$length, lq$n, 0.005) * 0.8, if (!is.null(length_window)) length_window[1] * 0.9)
  lq <- lq[lq$length >= xmin & lq$length <= xmax, ]
  ink <- "#2C3E50"; accent <- "#E67E22"
  th <- ggplot2::theme_minimal(base_size = 12) + ggplot2::theme(panel.grid.minor = ggplot2::element_blank())

  lh <- stats::aggregate(n ~ length, data = lq, FUN = sum)
  p1 <- ggplot2::ggplot(lh, ggplot2::aes(length, n)) + ggplot2::geom_col(width = 1, fill = ink) + th +
    ggplot2::labs(x = "read length (bp)", y = "reads", title = paste0("Read length: ", stage),
                  subtitle = if (!is.null(length_window)) sprintf("Orange: length limits %g-%g bp", length_window[1], length_window[2]))
  if (!is.null(length_window)) p1 <- p1 + ggplot2::geom_vline(xintercept = length_window, colour = accent, linewidth = 0.7)

  lq$lb <- floor(lq$length / 5) * 5; lq$qb <- floor(lq$q)
  tl <- stats::aggregate(n ~ lb + qb, data = lq, FUN = sum)
  p2 <- ggplot2::ggplot(tl, ggplot2::aes(lb + 2.5, qb + 0.5, fill = n)) +
    ggplot2::geom_tile(width = 5, height = 1) +
    ggplot2::scale_fill_viridis_c(trans = "log10", option = "mako", direction = -1, name = "reads") + th +
    ggplot2::labs(x = "read length (bp)", y = "mean read quality (Q)", title = paste0("Length vs mean quality: ", stage))
  if (!is.null(minq)) p2 <- p2 + ggplot2::geom_hline(yintercept = minq, colour = accent, linewidth = 0.7)
  if (!is.null(length_window)) p2 <- p2 + ggplot2::geom_vline(xintercept = length_window, colour = accent,
                                                              linewidth = 0.4, linetype = "dashed")
  print(p1); print(p2)

  if (q_curve) {
    inwin <- if (!is.null(length_window)) s$lenq[s$lenq$length >= length_window[1] & s$lenq$length <= length_window[2], ] else s$lenq
    qs <- seq(0, max(45, ceiling(max(s$lenq$q))), by = 0.5)
    cv <- data.frame(q = qs, pct = vapply(qs, function(t) 100 * sum(inwin$n[inwin$q >= t]) / sum(s$lenq$n), numeric(1)))
    p3 <- ggplot2::ggplot(cv, ggplot2::aes(q, pct)) + ggplot2::geom_line(colour = ink, linewidth = 1) + th +
      ggplot2::labs(x = "chopper minimum mean quality (-q)", y = "% of reads kept",
                    title = "Reads kept at each quality cutoff",
                    subtitle = if (!is.null(length_window)) sprintf("Within %g-%g bp", length_window[1], length_window[2]))
    if (!is.null(minq)) {
      k <- cv$pct[which.min(abs(cv$q - minq))]
      p3 <- p3 + ggplot2::geom_vline(xintercept = minq, colour = accent, linewidth = 0.8) +
        ggplot2::annotate("label", x = minq, y = k, label = sprintf("Q%g: %.1f%% kept", minq, k),
                          hjust = -0.1, colour = accent)
    }
    if (!is.null(q10_length)) {
      q10 <- -10 * log10(1 - 0.1^(1 / q10_length))
      p3 <- p3 + ggplot2::geom_vline(xintercept = q10, colour = "grey50", linetype = "dashed") +
        ggplot2::annotate("text", x = q10, y = 5, hjust = 1.05, size = 3.2, colour = "grey40",
                          label = sprintf("Q%.1f: >=10%% error-free\nreads at %g bp", q10, q10_length))
    }
    print(p3)
  }
  invisible(s)
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

#' Write a fasta file from a data.frame with columns name and seq.
#' Same output as the tutorials' writeRepSetFasta(), without growing a
#' vector row by row.
write_repset_fasta <- function(data, filename) {
  writeLines(as.vector(rbind(paste0(">", data[["name"]]), as.character(data[["seq"]]))),
             filename)
}

#' Record what was run: image and tool versions, threads and parameters.
write_run_info <- function(out_file, params = list(), tools = list()) {
  ver <- function(cmd, args = "--version") {
    out <- tryCatch(suppressWarnings(system2(cmd, args, stdout = TRUE, stderr = TRUE)),
                    error = function(e) "not found")
    out <- out[nzchar(trimws(out))]
    if (length(out)) out[1] else ""
  }
  lines <- c(
    paste("Run finished:", format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z")),
    paste("dada2-hpc image:", Sys.getenv("DADA2_HPC_VERSION", "not in image")),
    paste("R:", R.version.string),
    paste("dada2:", as.character(utils::packageVersion("dada2"))),
    paste("Bioconductor:", {                     # offline-safe (no BiocManager::version())
      b <- Sys.getenv("BIOC_VERSION")
      if (!nzchar(b)) b <- tryCatch(as.character(utils::packageVersion("BiocVersion")),
                                    error = function(e) "unknown")
      b
    }),
    vapply(names(tools), function(t) paste0(t, ": ", ver(tools[[t]])), character(1)),
    "",
    "Parameters:",
    vapply(names(params), function(p) paste0("  ", p, " = ", paste(format(params[[p]]), collapse = ", ")),
           character(1))
  )
  writeLines(lines, out_file)
  message("Run info written to ", out_file)
  invisible(lines)
}
