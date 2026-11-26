root <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])))
lib <- file.path(root, ".r-library")
dir.create(lib, recursive = TRUE, showWarnings = FALSE)
.libPaths(c(lib, .libPaths()))
packages <- c("httr2", "xml2", "RSQLite", "pdftools", "robotstxt", "jsonlite", "DBI", "digest", "testthat", "ipaddress", "curl")
missing <- packages[!vapply(packages, requireNamespace, logical(1), quietly = TRUE)]
cat("R:", R.version.string, " library:", lib, " missing:", paste(missing, collapse = ", "), "\n")
if (length(missing)) {
  binary_url <- contrib.url("https://cloud.r-project.org", type = "mac.binary")
  binary_index <- tryCatch(suppressWarnings(readLines(paste0(binary_url, "/PACKAGES"), n = 1)), error = function(e) character())
  kind <- if (Sys.info()[["sysname"]] == "Darwin" && length(binary_index)) "mac.binary" else "source"
  cat("Installing from", kind, "packages\n")
  if (kind == "source" && file.exists("/opt/homebrew/include/jpeglib.h")) {
    Sys.setenv(CPPFLAGS = paste(Sys.getenv("CPPFLAGS"), "-I/opt/homebrew/include"),
               LDFLAGS = paste(Sys.getenv("LDFLAGS"), "-L/opt/homebrew/lib"))
    makevars <- tempfile("r-makevars-", tmpdir = Sys.getenv("TMPDIR", tempdir()))
    writeLines(c("CPPFLAGS = -I/opt/homebrew/include", "LDFLAGS = -L/opt/homebrew/lib"), makevars)
    Sys.setenv(R_MAKEVARS_USER = makevars)

  }
  install.packages(missing, lib = lib, repos = "https://cloud.r-project.org", type = kind,
                   configure.vars = if ("pdftools" %in% missing && file.exists("/opt/homebrew/include/poppler/cpp/poppler-document.h"))
                     c(pdftools = "INCLUDE_DIR=/opt/homebrew/include/poppler/cpp LIB_DIR=/opt/homebrew/lib") else NULL)
  if (exists("makevars")) unlink(makevars)
}
stopifnot(all(vapply(packages, requireNamespace, logical(1), quietly = TRUE)))
cat("Dependencies ready in", lib, "\n")
