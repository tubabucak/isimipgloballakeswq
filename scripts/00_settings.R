# Settings shared by all steps. Source this at the top of every script.

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(lubridate)
  library(readr)
  library(ncdf4)
  library(zoo)
  library(glmtools)
  library(LakeEnsemblR)      # export_config_wq() needs LakeEnsemblR attached
  library(LakeEnsemblR.WQ)
})

invisible(lapply(list.files("R", pattern = "\\.[Rr]$", full.names = TRUE,
                            recursive = TRUE), source))

# The inflow DO column (add_generic_inflow()) needs LakeEnsemblR.WQ with
# wq_DO_gramsPerCubicMeter in wq_var_dic (commit cbc925c or later); say which
# copy is loaded, as the HPC has a library per node type
wq_pkg <- packageDescription("LakeEnsemblR.WQ")
message("LakeEnsemblR.WQ ", wq_pkg$Version, " (", substr(c(wq_pkg$RemoteSha, "local")[1], 1, 7),
        ") from ", dirname(system.file(package = "LakeEnsemblR.WQ")))
if (!"wq_DO_gramsPerCubicMeter" %in% LakeEnsemblR.WQ::wq_var_dic$standard_name) {
  stop("This LakeEnsemblR.WQ has no inflow oxygen (wq_DO_gramsPerCubicMeter); reinstall it ",
       "into the library above. .libPaths(): ", paste(.libPaths(), collapse = ", "))
}

# ---- Climate forcing ------------------------------------------------------
# ISIMIP3a: <forcing_dir>/<climate>/<forcing>/*_daily_<start>_<end>.nc
forcing_dir <- Sys.getenv("ISIMIP_FORCING_DIR", "example_climate")
hypso_nc    <- Sys.getenv("ISIMIP_HYPSO_NC", "data/hypso_area.nc")  # ISIMIP hypsograph file (area, levels)
climate     <- "obsclim"
forcing     <- "gswp3-era5"
first_year  <- 1981     # use the forcing files (decades) from this year on; NULL = all.
                        # The spin-up repeats the first spin_up_years of these.

# ---- Lakes ----------------------------------------------------------------
load("data/lake_meta_dat.rda")              # from ISIMIPglobalLER
inflow_table_file <- "data/inflow_table.csv"  # from scripts/01_inflow_table.R
block_size  <- 10                           # lakes per HPC array task (~4 h each, full period)

# ---- Simulation -----------------------------------------------------------
spin_up_years <- 10                         # first 10 forcing years repeated once
kw_fixed      <- 0.05                       # background light extinction (1/m) for all models
                                            # except Simstrat (0.3, templates/LakeEnsemblR.yaml);
                                            # NULL = Hakanson 1.1925*max_depth^-0.424 (total
                                            # attenuation, double-counts bio-shading)
ler_models    <- c("GLM", "GOTM", "Simstrat")   # physical models to export
wq_models     <- c("GLM-AED", "GOTM-WET", "GOTM-Selmaprotbas", "Simstrat-AED2")  # water quality models to export
isimip_models <- c("GLM", "WET", "SELMAPROTBAS", "SIMSTRAT")  # names for create_isimip_global()
clean_output  <- TRUE                       # keep only metrics.rds in a lake folder once saved
metric_template  <- "Output_global.yaml"    # metrics computed per lake (templates/)
metric_layers    <- "epi_hypo"              # metrics.rds holds epi/hypo means, not profiles
isimip_variables <- c("watertemp", "do", "tp", "tn", "chl", "zoobio")  # ISIMIP files written in step 3
wet_max_lat   <- 66.5                       # |latitude| cap in GOTM-WET's gotm.yaml (WET fails
                                            # with polar day/night, beyond 66.56); NULL = no cap
# Extra AED namelist values not in the LakeEnsemblR.WQ dictionary, set after
# setup (patch_aed_nml() in R/wq_helpers.R); NULL = none.
aed_nml_patch <- NULL
# Tested 2026-12-01 (lake 26162): the &aed_nitrogen block of the Mendota
# GLM-AED calibration (Fsed_nit_model 0, theta_sed 1.08, ...) had no effect on
# the summer NO3 depletion in GLM-AED.

# Inflow concentrations (g m-3 as element) of the nutrient scenarios; same
# initial conditions (initial_pars/) in all. Lakes without HydroLAKES
# discharge get an estimated one (data/inflow_table.csv); only with
# make_inflow_table(estimate_missing = FALSE) are they run once without inflow
# as "default".
nutr_scenarios <- list(lownutr  = trophic_presets$oligotrophic$inflow,
                       highnutr = trophic_presets$eutrophic$inflow)

# ---- Folders --------------------------------------------------------------
template_dir <- "templates"
run_dir      <- file.path("runs", climate, forcing)        # <run_dir>/<set>/lake_<row>
out_dir      <- file.path("isimip_global", climate, forcing)
log_dir      <- file.path(run_dir, "logs")

# ---- ISIMIP file attributes -----------------------------------------------
# sens_scenario is set per set (lownutr, highnutr, default) in step 3
isimip_info <- list(forcing          = forcing,
                    climate_scenario = climate,
                    soc_scenario     = "histsoc",
                    time_ref         = "1901-01-01",   # ISIMIP3a; 1601-01-01 for ISIMIP3b
                    contact          = "Tuba Bucak <tbo@ecos.au.dk>",
                    institution      = "Aarhus University")
