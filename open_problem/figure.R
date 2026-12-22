# Figure for the ORG-CR-031 trametinib memo.
#
# The memo has one job: show Ana, in a glance, that the change is specific.
# Two panels make the same shape of argument side by side --
#
#   left:  of eight compounds, only trametinib moved
#   right: of seven somatic variants, only MAP2K1 moved
#
# Put next to each other, the two panels say "one drug, one gene" without
# needing the text. That is the whole case for clonal selection rather than
# an assay problem, which would have moved everything.
#
# Run: docker compose run --rm --entrypoint Rscript app open_problem/figure.R

suppressPackageStartupMessages(library(ggplot2))

root <- Sys.getenv("PROJECT_ROOT", unset = ".")
runs <- read.csv(file.path(root, "data/open_problem/run_history.csv"),
                 stringsAsFactors = FALSE)
seq  <- read.csv(file.path(root, "data/open_problem/sequencing_snapshots.csv"),
                 stringsAsFactors = FALSE)

# --- Left panel: Emax by compound, spring vs autumn --------------------------
# Emax (lowest viability reached) rather than IC50, because two spring
# compounds and several autumn ones never reached 50% and so have no IC50 to
# plot. Emax exists for every curve and is what actually changed.

runs$era <- ifelse(grepl("Spring", runs$screen), "Spring\n(P6-8)",
                   "Autumn\n(P17-18)")
emax <- aggregate(emax_viability_pct ~ compound + era, runs, mean)
names(emax)[3] <- "value"
emax$panel <- "Drug response: lowest viability reached (%)"
emax$key <- emax$compound
emax$highlight <- emax$compound == "trametinib"

# --- Right panel: somatic VAF, P8 vs P17 -------------------------------------
# Germline SNPs are dropped: they are the identity check (they confirm this is
# the same patient's material) but they carry no information about selection.
# ARID1A is dropped too -- it appears only at P17 on 40x depth and a single
# alt read, which is not a callable variant. Both exclusions are in notes.md.

som <- seq[seq$variant_class != "germline_snp" & seq$gene != "ARID1A", ]
som$era <- ifelse(som$passage == 8, "Spring\n(P6-8)", "Autumn\n(P17-18)")
som$value <- 100 * som$vaf
som$panel <- "Variant allele frequency (%)"
som$key <- som$gene
som$highlight <- som$gene == "MAP2K1"

d <- rbind(emax[, c("era", "value", "panel", "key", "highlight")],
           som[,  c("era", "value", "panel", "key", "highlight")])
d$era <- factor(d$era, levels = c("Spring\n(P6-8)", "Autumn\n(P17-18)"))
d$panel <- factor(d$panel, levels = c("Drug response: lowest viability reached (%)",
                                      "Variant allele frequency (%)"))

# Label only the right-hand end. On the left panel, label trametinib alone:
# the other seven lines carry their meaning as an undifferentiated flat mass,
# and naming them collides olaparib with sotorasib for no gain. On the right,
# the genes are well separated and each one is worth being able to name.
lab <- d[d$era == "Autumn\n(P17-18)", ]
lab <- lab[lab$highlight | lab$panel == levels(d$panel)[2], ]

p <- ggplot(d, aes(x = era, y = value, group = key)) +
  geom_line(aes(colour = highlight, linewidth = highlight)) +
  geom_point(aes(colour = highlight, size = highlight)) +
  geom_text(data = lab,
            aes(label = key,
                colour = ifelse(highlight, "hl", "plain")),
            hjust = -0.15, size = 3.1, show.legend = FALSE) +
  facet_wrap(~panel, scales = "free_y") +
  scale_colour_manual(values = c("TRUE" = "#b2182b", "FALSE" = "grey70",
                                 "hl" = "#b2182b", "plain" = "grey45"),
                      guide = "none") +
  scale_linewidth_manual(values = c("TRUE" = 1.1, "FALSE" = 0.5),
                         guide = "none") +
  scale_size_manual(values = c("TRUE" = 3, "FALSE" = 1.8), guide = "none") +
  scale_x_discrete(expand = expansion(mult = c(0.18, 0.42))) +
  labs(
    title = "ORG-CR-031: the change is specific to trametinib and to MAP2K1",
    subtitle = paste("Of eight compounds only trametinib moved; of seven somatic variants only MAP2K1 (MEK1) moved.",
                     "\nAn assay or handling problem would have moved everything."),
    x = NULL, y = NULL,
    caption = "Means of two runs per screen. MAP2K1 p.Q56P is an activating MEK1 mutation; trametinib is a MEK inhibitor."
  ) +
  theme_minimal(base_size = 11) +
  theme(
    plot.title = element_text(face = "bold", size = 13),
    plot.subtitle = element_text(colour = "grey30", size = 9.5),
    plot.caption = element_text(colour = "grey45", size = 8, hjust = 0),
    strip.text = element_text(face = "bold", size = 10),
    panel.grid.minor = element_blank(),
    panel.grid.major.x = element_blank(),

    # Solid white, explicitly. theme_minimal() blanks plot.background, which
    # makes the saved PNG transparent -- fine on a white page, but it inverts
    # into something unreadable anywhere with a dark background, including
    # GitHub's dark theme, where the axis text and grey lines nearly vanish.
    # The memo is meant to be read by whoever opens it, in whatever viewer.
    plot.background = element_rect(fill = "white", colour = NA),
    panel.background = element_rect(fill = "white", colour = NA)
  )

out <- file.path(root, "open_problem/trametinib_discordance.png")
# bg = "white" as well as the theme setting: ggsave takes its background from
# plot.background, so the two agree, but stating it here means the file stays
# opaque even if the theme is swapped later.
ggsave(out, p, width = 9.5, height = 4.6, dpi = 150, bg = "white")
cat("wrote", out, "\n")
