# helpers.R -- small utilities.

# Some openxlsx builds write relationships (drawings) whose target files are never
# created, which makes Excel offer to "repair" the file. This removes any
# relationship whose target is missing. It does nothing if the file is already fine.
fix_dangling_rels <- function(xlsx_path) {
  xlsx_path <- normalizePath(xlsx_path)
  tmp <- tempfile("xlsxfix"); dir.create(tmp)
  utils::unzip(xlsx_path, exdir = tmp)
  rels <- list.files(tmp, pattern = "\\.rels$", recursive = TRUE, all.files = TRUE, full.names = TRUE)
  changed <- 0
  for (f in rels) {
    base <- dirname(dirname(f))                       # folder that owns the _rels dir
    txt <- paste(readLines(f, warn = FALSE), collapse = "\n")
    ms  <- gregexpr("<Relationship [^>]*/>", txt)[[1]]
    if (ms[1] == -1) next
    items <- regmatches(txt, list(ms))[[1]]
    for (it in items) {
      if (grepl('TargetMode="External"', it, fixed = TRUE)) next
      target <- sub('.*Target="([^"]*)".*', "\\1", it)
      p <- if (startsWith(target, "/")) file.path(tmp, sub("^/", "", target)) else file.path(base, target)
      if (!file.exists(normalizePath(p, mustWork = FALSE))) {
        txt <- sub(it, "", txt, fixed = TRUE); changed <- changed + 1
      }
    }
    writeLines(txt, f, useBytes = TRUE)
  }
  if (changed > 0) {
    out <- tempfile(fileext = ".xlsx")
    old <- setwd(tmp); on.exit(setwd(old), add = TRUE)
    system2("zip", c("-q", "-X", "-r", shQuote(out), shQuote("[Content_Types].xml"), "_rels", "docProps", "xl"))
    setwd(old)
    file.copy(out, xlsx_path, overwrite = TRUE)
    message("fix_dangling_rels: removed ", changed, " dangling relationship(s)")
  }
  invisible(changed)
}
