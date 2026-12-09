#!/usr/bin/env Rscript
# dada2hpc_report.R: end-of-run QC report for the ONT DADA2 pipeline.
# Replaces NanoPlot: read length and quality at every step, timings, demux,
# read tracking, DADA2 diagnostics, taxonomy and NTC summary, in one HTML file.
#
# Works on any finished (or partly finished) output folder from the
# tutorials, including runs made before the report existed.
#
#   Rscript dada2hpc_report.R <output_folder> [--threads N] [--raw path/to/sup_calls.fastq.gz]
#
# or from R:
#   source("dada2hpc_report.R"); dada2hpc_report("output_B")
#
# Writes <output_folder>/qc/ (small per-step statistics) and
# <output_folder>/dada2_report.html.

.report_self <- function() {
  f <- grep("^--file=", commandArgs(FALSE), value = TRUE)
  if (length(f)) return(dirname(normalizePath(sub("^--file=", "", f[1]))))
  of <- tryCatch(sys.frame(1)$ofile, error = function(e) NULL)   # when source()d
  if (!is.null(of)) return(dirname(normalizePath(of)))
  NA_character_
}
.report_dir <- .report_self()

.find_support_file <- function(name, subdir, project_dir) {
  home <- Sys.getenv("DADA2_HPC_HOME", "/opt/dada2-hpc")
  cands <- c(if (!is.na(.report_dir)) file.path(.report_dir, name),
             if (!is.na(.report_dir)) file.path(.report_dir, "..", "container", subdir, name),  # repo checkout
             file.path(getwd(), name),
             file.path(dirname(normalizePath(project_dir)), name),
             file.path(home, subdir, name))
  hit <- cands[file.exists(cands)][1]
  if (is.na(hit)) stop("Can't find ", name, " (looked in: ", paste(unique(cands), collapse = ", "), ")")
  normalizePath(hit)
}

.python <- function() {
  for (p in c("/usr/bin/python3", Sys.which("python3"))) {
    if (nzchar(p) && file.exists(p) &&
        identical(suppressWarnings(system2(p, c("-c", shQuote("import numpy")), stdout = FALSE, stderr = FALSE)), 0L)) {
      return(p)
    }
  }
  stop("Need python3 with numpy for the read statistics")
}

.report_threads <- function() {
  n <- suppressWarnings(as.integer(Sys.getenv("SLURM_CPUS_PER_TASK")))
  if (is.na(n) || n < 1) n <- parallel::detectCores()
  n
}

# Pipeline steps and where the tutorials keep their files
.report_stages <- function(project_dir, raw = NULL) {
  pp <- file.path(project_dir, "01_preprocess")
  fl <- function(d) sort(list.files(d, pattern = "\\.f(ast)?q(\\.gz)?$", full.names = TRUE))
  reo <- fl(file.path(pp, "reorient"))
  if (is.null(raw) && length(reo)) {
    guess <- file.path(dirname(normalizePath(project_dir)), basename(reo[1]))
    if (file.exists(guess)) raw <- guess
  }
  st <- list(
    raw            = if (!is.null(raw) && file.exists(raw)) raw else character(0),
    reoriented     = reo,
    demux          = fl(file.path(pp, "demux")),
    chopper        = fl(file.path(pp, "chopper")),
    filtN          = fl(file.path(pp, "filtN")),
    primer_trimmed = fl(file.path(project_dir, "02_filter", "preprocessed_F")),
    filtered       = fl(file.path(project_dir, "02_filter", "preprocessed_F", "filtered"))
  )
  # primer-trimmed files may still be in trimmed3 if the run stopped early
  if (!length(st$primer_trimmed)) st$primer_trimmed <- fl(file.path(pp, "trimmed3"))
  st[lengths(st) > 0]
}

.run_readstats <- function(stage, files, out_dir, threads, rerun = FALSE) {
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  names_ <- if (stage %in% c("raw", "reoriented")) stage else
    sub("\\.f(ast)?q(\\.gz)?$", "", basename(files))
  summ <- file.path(out_dir, paste0(names_, ".summary.tsv"))
  todo <- rerun | !file.exists(summ) | (file.mtime(summ) < file.mtime(files))
  if (any(todo)) {
    message(sprintf("Read statistics: %-15s %d file(s)", stage, sum(todo)))
    script <- .find_support_file("dada2hpc_readstats.py", "scripts", ".")
    py <- .python()
    if (stage %in% c("raw", "reoriented")) {
      st <- system2(py, c(shQuote(script), "--out", shQuote(out_dir), "--name", stage, shQuote(files)),
                    stdout = FALSE)
    } else {
      st <- system2(py, c(shQuote(script), "--out", shQuote(out_dir), "--threads", threads,
                          shQuote(files[todo])), stdout = FALSE)
    }
    if (!identical(st, 0L)) stop("Read statistics failed for stage ", stage)
  }
  list(
    summary = do.call(rbind, lapply(summ, utils::read.delim, stringsAsFactors = FALSE)),
    lenq = do.call(rbind, lapply(sub("summary\\.tsv$", "lenq.tsv.gz", summ), function(f) {
      x <- utils::read.delim(f); if (!nrow(x)) return(NULL); x$name <- sub("\\.lenq\\.tsv\\.gz$", "", basename(f)); x
    }))
  )
}

.parse_run_info <- function(f) {
  if (!file.exists(f)) return(list(lines = character(0), params = list()))
  x <- readLines(f)
  p <- grep("^  [A-Za-z_]+ = ", x, value = TRUE)
  params <- setNames(as.list(trimws(sub("^[^=]*= ", "", p))), trimws(sub("=.*$", "", p)))
  list(lines = x, params = params)
}

.num <- function(x) suppressWarnings(as.numeric(x))

#' Build the QC report for a pipeline output folder.
dada2hpc_report <- function(project_dir, threads = .report_threads(), raw = NULL,
                            output = file.path(project_dir, "dada2_report.html"),
                            rerun = FALSE) {
  project_dir <- normalizePath(project_dir, mustWork = TRUE)
  # Called from inside another document's render (e.g. a tutorial chunk): knitr
  # can't render a second document in the same session, so use a fresh R process.
  if (isTRUE(getOption("knitr.in.progress"))) {
    if (is.na(.report_dir)) stop("Run the report with Rscript dada2hpc_report.R <folder> from inside an Rmd")
    st <- system2(file.path(R.home("bin"), "Rscript"),
                  c(shQuote(file.path(.report_dir, "dada2hpc_report.R")), shQuote(project_dir),
                    "--threads", threads, if (!is.null(raw)) c("--raw", shQuote(raw)), if (rerun) "--rerun"))
    if (st != 0) stop("Report failed")
    return(invisible(output))
  }
  # UTF-8 text in tables and plots (the container already uses en_US.UTF-8)
  if (!grepl("UTF-8", Sys.getlocale("LC_CTYPE"), ignore.case = TRUE)) {
    for (loc in c("C.UTF-8", "en_US.UTF-8")) if (nzchar(suppressWarnings(Sys.setlocale("LC_CTYPE", loc)))) break
  }
  qc_dir <- file.path(project_dir, "qc")
  t0 <- Sys.time()

  stages <- .report_stages(project_dir, raw)
  if (!length(stages)) stop("No pipeline step folders with fastq files found in ", project_dir)
  rs <- lapply(names(stages), function(s) .run_readstats(s, stages[[s]], file.path(qc_dir, s), threads, rerun))
  names(rs) <- names(stages)

  per_sample <- do.call(rbind, lapply(names(rs), function(s) cbind(stage = s, rs[[s]]$summary)))
  lenq <- do.call(rbind, lapply(names(rs), function(s) if (!is.null(rs[[s]]$lenq)) cbind(stage = s, rs[[s]]$lenq)))

  info <- .parse_run_info(file.path(project_dir, "run_info.txt"))
  timing_file <- file.path(dirname(project_dir), paste0("chunk_timings_", basename(project_dir), ".tsv"))
  timings <- if (file.exists(timing_file)) utils::read.delim(timing_file, stringsAsFactors = FALSE) else NULL

  reo_log <- file.path(project_dir, "cutadapt_reorient.log")
  reorient <- NULL
  if (file.exists(reo_log)) {
    x <- readLines(reo_log)
    grab <- function(pat) {
      l <- grep(pat, x, value = TRUE)[1]
      if (is.na(l)) return(c(NA, NA))
      c(.num(gsub(",", "", sub("^[^:]*:\\s*([0-9,]+).*$", "\\1", l))),
        .num(sub("^.*\\(([0-9.]+)%\\).*$", "\\1", l)))
    }
    reorient <- list(total = grab("Total reads processed")[1],
                     with_adapters = grab("Reads with adapters"),
                     revcomp = grab("Reverse-complemented"),
                     written = grab("Reads written"))
  }

  bmap <- file.path(project_dir, "barcode_map.xlsx")
  barcodes <- if (file.exists(bmap)) as.data.frame(readxl::read_xlsx(bmap)) else NULL

  rd <- function(...) { f <- file.path(project_dir, ...); if (file.exists(f)) readRDS(f) else NULL }
  track <- rd("tracking_reads.rds")
  seqtab <- rd("03_tabletax", "seqtab.rds")
  seqtab_final <- rd("03_tabletax", "seqtab_final.rds")
  tax <- rd("03_tabletax", "tax_final.rds")

  data <- list(
    project_dir = project_dir,
    created = format(Sys.time(), "%Y-%m-%d %H:%M %Z"),
    stage_order = names(stages),
    per_sample = per_sample, lenq = lenq,
    info = info, timings = timings, reorient = reorient, barcodes = barcodes,
    track = track, seqtab = seqtab, seqtab_final = seqtab_final, tax = tax,
    err_plot = file.path(project_dir, "02_filter", "preprocessed_F", "filtered", "errF_plot.rds"),
    qual_png = file.path(project_dir, "02_filter", c("fwd_qual_plots.png", "fwd_qual_plots_filt.png"))
  )
  data_file <- file.path(qc_dir, "report_data.rds")
  saveRDS(data, data_file)

  template <- .find_support_file("qc_report.Rmd", "R", project_dir)
  work <- tempfile("dada2hpc_report_"); dir.create(work)
  file.copy(template, file.path(work, "qc_report.Rmd"))
  rmarkdown::render(file.path(work, "qc_report.Rmd"), output_file = basename(output),
                    output_dir = dirname(normalizePath(output, mustWork = FALSE)),
                    intermediates_dir = work, knit_root_dir = work,
                    params = list(data_file = data_file), quiet = TRUE, envir = new.env())
  unlink(work, recursive = TRUE)
  message(sprintf("Report written to %s (%.0f s)", output, as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  invisible(output)
}

# Command-line use
if (sys.nframe() == 0L && !interactive()) {
  a <- commandArgs(trailingOnly = TRUE)
  if (!length(a) || a[1] %in% c("-h", "--help")) {
    cat("Usage: Rscript dada2hpc_report.R <output_folder> [--threads N] [--raw sup_calls.fastq.gz] [--rerun]\n")
    quit(status = if (length(a)) 0 else 1)
  }
  opt <- function(k, default = NULL) { i <- match(k, a); if (is.na(i)) default else a[i + 1] }
  dada2hpc_report(a[1],
                  threads = as.integer(opt("--threads", .report_threads())),
                  raw = opt("--raw"),
                  rerun = "--rerun" %in% a)
}
