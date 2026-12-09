# Installs the pinned R package set at image build time.
# Bioconductor version and CRAN snapshot date come from the Dockerfile.

bioc_version  <- Sys.getenv("BIOC_VERSION")
cran_snapshot <- Sys.getenv("CRAN_SNAPSHOT")
home          <- Sys.getenv("DADA2_HPC_HOME")
stopifnot(nzchar(bioc_version), nzchar(cran_snapshot), nzchar(home))

# Posit Package Manager: dated CRAN snapshot, Linux binaries built for the
# base image's Ubuntu release. The release is read from the image rather than
# hard-coded: binaries for the wrong release fail to load (e.g. stringi
# linked against another ICU version).
os_release <- readLines("/etc/os-release")
codename <- sub('^VERSION_CODENAME="?([^"]*)"?$', "\\1",
                grep("^VERSION_CODENAME=", os_release, value = TRUE))
stopifnot(length(codename) == 1, nzchar(codename))
message("Using Posit Package Manager binaries for Ubuntu '", codename,
        "', CRAN snapshot ", cran_snapshot)

options(
  repos = c(CRAN = sprintf("https://p3m.dev/cran/__linux__/%s/%s", codename, cran_snapshot)),
  HTTPUserAgent = sprintf(
    "R/%s R (%s)", getRversion(),
    paste(getRversion(), R.version["platform"], R.version["arch"], R.version["os"])
  ),
  Ncpus = parallel::detectCores()
)

spec <- read.table(file.path(home, "r_packages.txt"), comment.char = "#",
                   col.names = c("source", "package"), stringsAsFactors = FALSE)

install.packages("BiocManager")
BiocManager::install(version = bioc_version, ask = FALSE, update = FALSE)
BiocManager::install(spec$package, ask = FALSE, update = FALSE)

# Fail the build if anything is missing or won't load.
missing <- setdiff(spec$package, rownames(installed.packages()))
if (length(missing)) stop("Not installed: ", paste(missing, collapse = ", "))
for (p in spec$package) {
  suppressPackageStartupMessages(library(p, character.only = TRUE))
}
if (as.character(BiocManager::version()) != bioc_version) {
  stop("Expected Bioconductor ", bioc_version, ", got ", BiocManager::version())
}

# Record the full installed package set (the lockfile shared with the
# fallback GUI setup script).
ip <- installed.packages(fields = "Repository")[, c("Package", "Version", "Repository", "LibPath")]
write.table(ip[order(ip[, "Package"]), ], file.path(home, "R_packages.lock.tsv"),
            sep = "\t", quote = FALSE, row.names = FALSE)
