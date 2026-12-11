# Plots of the ISIMIP files of a test run (e.g. the 40 Danish lakes)
#
#   Rscript scripts/plot_isimip_test.R [isimip_dir] [out_dir] [ts_lakes] [years]
#
# isimip_dir: folder with the *_global_daily_*.nc files
#   (default isimip_global/obsclim/gswp3-era5)
# out_dir: where the plots go (default <isimip_dir>/plots)
# ts_lakes: lakes for the time series plots (6): "all", "deepest", or
#   comma-separated lake ids or rows, e.g. lake_19304,lake_1662 or 19304,1662
#   (default "all")
# years: period of all plots: "1991-1995", or a number n for the first n
#   years of the files, e.g. 5 (default: whole period). Only these years are
#   read, so this also limits the memory needed.
#
# e.g.  Rscript scripts/plot_isimip_test.R isimip_global/obsclim/gswp3-era5 plots 19304,1662
#       Rscript scripts/plot_isimip_test.R isimip_global/obsclim/gswp3-era5 plots all 5
#
# The lakes are the grid cells with data, matched to lake_meta_dat. Plots
# (PNG, and all in plots.pdf):
#   1 scenario_contrast  epilimnion mean (whole period) per lake, model and scenario
#   2 seasonal_cycle     monthly mean over the lakes, epilimnion and hypolimnion
#   3 tp_vs_chl          lake means of TP against Chl-a (nutrient response)
#   4 tp_vs_restime      lake mean TP against the residence time used
#   5 map_<var>          epilimnion mean (whole period) per lake on a map
#   6 lake_<id>          daily time series of the lakes chosen with ts_lakes

suppressPackageStartupMessages({
  library(dplyr)
  library(ncdf4)
  library(ggplot2)
})
source("R/compare_models.R")
load("data/lake_meta_dat.rda")

args <- commandArgs(trailingOnly = TRUE)
isimip_dir <- if (length(args) >= 1) args[1] else "isimip_global/obsclim/gswp3-era5"
out_dir    <- if (length(args) >= 2) args[2] else file.path(isimip_dir, "plots")
ts_choice  <- if (length(args) >= 3) args[3] else "all"
years_arg  <- if (length(args) >= 4) args[4] else ""
dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)

nc_files <- list.files(isimip_dir, "_global_daily_[0-9]{4}_[0-9]{4}[.]nc$", full.names = TRUE)
if (length(nc_files) == 0) stop("No ISIMIP files in ", isimip_dir)

# ---- Period: all years, "1991-1995", or the first n years ----------------
years <- NULL
if (grepl("^[0-9]{4}-[0-9]{4}$", years_arg)) {
  years <- as.integer(strsplit(years_arg, "-")[[1]])
} else if (grepl("^[0-9]+$", years_arg)) {
  y0 <- min(as.integer(sub(".*_daily_([0-9]{4})_.*", "\\1", basename(nc_files))))
  years <- c(y0, y0 + as.integer(years_arg) - 1)
} else if (nzchar(years_arg)) {
  stop("years must be e.g. 1991-1995 or a number of years, not ", years_arg)
}
if (!is.null(years)) message("Years ", years[1], "-", years[2])

# ---- Lakes: cells with data on the first day, in any model and set -----------
# A model can miss variables of some lakes (e.g. GLM-AED WQ variables all NA),
# so the lakes are collected from all models and sets, not from one file. The
# watertemp files are enough (a lake without temperature has no WQ variables
# either, as the thermocline comes from the temperature); without them, all
# files are used.
lake_files <- grep("_watertemp_", nc_files, value = TRUE)
if (length(lake_files) == 0) lake_files <- nc_files
first_start <- min(as.integer(sub(".*_daily_([0-9]{4})_.*", "\\1", basename(lake_files))))
lake_files <- lake_files[grepl(paste0("_daily_", first_start, "_"), basename(lake_files))]
cells <- unique(do.call(rbind, lapply(lake_files, function(f) {
  nc <- nc_open(f)
  on.exit(nc_close(nc))
  first <- ncvar_get(nc, names(nc$var)[1], start = c(1, 1, 1, 1), count = c(-1, -1, 1, 1))
  idx <- which(!is.na(first) & first < 1e19, arr.ind = TRUE)
  data.frame(lon = ncvar_get(nc, "lon")[idx[, 1]], lat = ncvar_get(nc, "lat")[idx[, 2]])
})))
lakes <- lake_meta_dat |>
  mutate(row = row_number()) |>
  inner_join(cells, by = c("lat", "lon"))
message(nrow(lakes), " lakes")

# ---- Read and convert to familiar units -----------------------------------
var_labels <- c(watertemp = "Temperature (°C)", do = "DO (mg O2/L)", tp = "TP (µg P/L)",
           tn = "TN (mg N/L)", chl = "Chl-a (µg/L)", zoobio = "Zoopl. (mg C/L)")
to_units <- function(var, x) {
  switch(var,
         watertemp = x - 273.15,  # K
         do        = x * 32,      # mol O2 m-3
         tp        = x * 30974,   # mol P m-3
         tn        = x * 14.007,  # mol N m-3
         chl       = x * 1000,    # g m-3
         zoobio    = x * 12.011,  # mol C m-3
         x)
}
df <- read_isimip_lakes(isimip_dir, lakes, years = years) |>
  filter(!is.na(value), value < 1e19) |>
  group_by(var) |>
  mutate(value = to_units(var[1], value)) |>
  ungroup() |>
  mutate(panel    = factor(var_labels[var], levels = var_labels),
         scenario = factor(scenario, levels = intersect(c("lownutr", "highnutr", "default"),
                                                        unique(scenario))))
message("Models: ", paste(unique(df$model), collapse = ", "),
        "; scenarios: ", paste(levels(df$scenario), collapse = ", "))

period <- paste(format(range(df$date), "%Y"), collapse = "-")

lake_means <- df |>
  group_by(model, scenario, var, panel, lake, level) |>
  summarise(value = mean(value), .groups = "drop")

plots <- list()

# 1 Scenario contrast per model
plots$scenario_contrast <- lake_means |>
  filter(level == "epi") |>
  ggplot(aes(model, value, fill = scenario)) +
  geom_boxplot(outlier.size = 0.6) +
  facet_wrap(~panel, scales = "free_y") +
  labs(x = NULL, y = NULL, fill = "Scenario",
       title = paste("Epilimnion mean per lake,", period),
       subtitle = paste(nrow(lakes), "lakes")) +
  theme_bw() +
  theme(axis.text.x = element_text(angle = 30, hjust = 1))

# 2 Seasonal cycle, mean over the lakes
plots$seasonal_cycle <- df |>
  mutate(month = as.integer(format(date, "%m"))) |>
  group_by(model, scenario, panel, level, month) |>
  summarise(value = mean(value), .groups = "drop") |>
  ggplot(aes(month, value, colour = model, linetype = scenario)) +
  geom_line() +
  facet_grid(panel ~ level, scales = "free_y") +
  scale_x_continuous(breaks = c(1, 4, 7, 10), labels = month.abb[c(1, 4, 7, 10)]) +
  labs(x = NULL, y = NULL, colour = "Model", linetype = "Scenario",
       title = "Monthly mean over all lakes") +
  theme_bw()

# 3 Nutrient response: TP against Chl-a
wide <- lake_means |>
  filter(level == "epi") |>
  select(model, scenario, lake, var, value) |>
  tidyr::pivot_wider(names_from = var, values_from = value)
if (all(c("tp", "chl") %in% names(wide))) {
  plots$tp_vs_chl <- ggplot(wide, aes(tp, chl, colour = scenario)) +
    geom_point() +
    facet_wrap(~model) +
    scale_x_log10() + scale_y_log10() +
    labs(x = var_labels[["tp"]], y = var_labels[["chl"]], colour = "Scenario",
         title = paste("Epilimnion TP against Chl-a, lake means", period)) +
    theme_bw()
}

# 4 In-lake TP against the residence time used for the inflow
if (file.exists("data/inflow_table.csv") && "tp" %in% names(wide)) {
  it <- read.csv("data/inflow_table.csv")
  rt <- wide |>
    left_join(data.frame(lake = lake_meta_dat$id[it$row], res_time = it$res_time), by = "lake") |>
    filter(!is.na(res_time))
  if (nrow(rt) > 0) {
    plots$tp_vs_restime <- ggplot(rt, aes(res_time, tp, colour = model)) +
      geom_point() +
      facet_wrap(~scenario) +
      scale_x_log10() + scale_y_log10() +
      labs(x = "Residence time (days)", y = var_labels[["tp"]], colour = "Model",
           title = paste("Epilimnion TP against residence time, lake means", period)) +
      theme_bw()
  }
}

# 5 Maps, one per variable
world <- if (requireNamespace("maps", quietly = TRUE)) map_data("world") else NULL
map_df <- lake_means |>
  filter(level == "epi") |>
  left_join(lakes |> select(lake = id, lat, lon), by = "lake")
for (v in intersect(names(var_labels), unique(map_df$var))) {
  d <- map_df[map_df$var == v, ]
  p <- ggplot(d, aes(lon, lat))
  if (!is.null(world)) {
    p <- p + geom_polygon(data = world, aes(long, lat, group = group),
                          fill = "grey92", colour = "grey60", linewidth = 0.2)
  }
  plots[[paste0("map_", v)]] <- p +
    geom_tile(aes(fill = value), width = 0.5, height = 0.5) +
    facet_grid(scenario ~ model) +
    coord_quickmap(xlim = range(d$lon) + c(-1, 1), ylim = range(d$lat) + c(-1, 1)) +
    scale_fill_viridis_c() +
    labs(x = NULL, y = NULL, fill = NULL, title = paste(var_labels[[v]], "- epilimnion mean", period)) +
    theme_bw()
}

# 6 Time series of the chosen lakes (ts_choice: all, deepest, or ids/rows)
ts_lakes <- if (ts_choice == "all") {
  lakes
} else if (ts_choice == "deepest") {
  lakes[which.max(lakes$depth), ]
} else {
  want <- trimws(strsplit(ts_choice, ",")[[1]])
  want <- ifelse(grepl("^[0-9]+$", want), paste0("lake_", want), want)   # rows -> ids
  not_found <- setdiff(want, lakes$id)
  if (length(not_found) > 0) {
    warning("Not in the ISIMIP files: ", paste(not_found, collapse = ", "), call. = FALSE)
  }
  lakes[lakes$id %in% want, ]
}
message("Time series for ", nrow(ts_lakes), " lake(s)")
for (i in seq_len(nrow(ts_lakes))) {
  id <- ts_lakes$id[i]
  plots[[id]] <- df |>
    filter(lake == id) |>
    ggplot(aes(date, value, colour = model, linetype = scenario)) +
    geom_line(linewidth = 0.3) +
    facet_grid(panel ~ level, scales = "free_y") +
    labs(x = NULL, y = NULL, colour = "Model", linetype = "Scenario",
         title = paste0(id, " (", round(ts_lakes$depth[i], 1), " m, ",
                        round(ts_lakes$lat[i], 2), " N ", round(ts_lakes$lon[i], 2), " E)")) +
    theme_bw()
}

# ---- Save -----------------------------------------------------------------
for (n in names(plots)) {
  ggsave(file.path(out_dir, paste0(n, ".png")), plots[[n]], width = 11, height = 7.5, dpi = 120)
}
pdf(file.path(out_dir, "plots.pdf"), width = 11, height = 7.5)
invisible(lapply(plots, print))
dev.off()
message("Plots in ", out_dir)
