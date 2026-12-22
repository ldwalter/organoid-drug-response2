# Figure for the ORG-CR-031 trametinib memo.
#
# The memo has one job: show Ana, in a glance, that the change is specific to
# trametinib AND that it tracks passage rather than jumping between seasons.
# Two panels make that argument side by side --
#
#   left:  of eight compounds, only trametinib moves, and it moves at every
#          passage step: P6 -> P8 -> P17 -> P18
#   right: of seven somatic variants, only MAP2K1 moves
#
# An earlier version averaged R1 and R2 into a single "Spring" point. That
# hid the most useful thing in the data: trametinib had already shifted
# 17-fold between P6 and P8, at constant seeding density and on the same
# layout, which is an independent replication of the autumn effect before any
# of the autumn changes existed. Each run is now its own point.
#
# Run: docker compose run --rm --entrypoint Rscript app open_problem/figure.R

suppressPackageStartupMessages(library(ggplot2))

root <- Sys.getenv("PROJECT_ROOT", unset = ".")
runs <- read.csv(file.path(root, "data/open_problem/run_history.csv"),
                 stringsAsFactors = FALSE)
seq  <- read.csv(file.path(root, "data/open_problem/sequencing_snapshots.csv"),
                 stringsAsFactors = FALSE)

# Passage is the x axis in both panels, so the two are read the same way.
# One run per passage (P6, P8, P17, P18), so nothing is averaged.
passage_label <- function(p) factor(paste0("P", p), levels = c("P6", "P8", "P17", "P18"))

# --- Left panel: IC50 by compound, log scale ---------------------------------
# IC50 rather than Emax, on a log axis, because the argument is about
# proportional change and IC50 is where it is unmistakable: trametinib climbs
# 3.56 nM -> 60.6 nM -> >1 uM, at least 2.4 log units, while no other compound
# moves more than 0.5. In Emax the same data gives trametinib 10 -> 17 over
# P6-P8, which is no steeper than the ordinary wobble on the other seven
# lines, and the P6->P8 step is half the point of the figure.
#
# The cost is censoring: four compounds never reached 50% viability in some or
# all runs, so their IC50 is a lower bound, not a value. Those are drawn as
# open circles at the highest dose tested and said so in the caption. Plotting
# a bound as though it were a measurement is exactly the error the pipeline's
# `not_reached` rule exists to prevent, so the figure should not commit it.

ic50 <- data.frame(
  x = passage_label(runs$passage),
  value = runs$ic50_um,
  key = runs$compound,
  highlight = runs$compound == "trametinib",
  censored = runs$ic50_qualifier == ">",
  panel = "IC50 (uM, log scale)",
  stringsAsFactors = FALSE
)

# --- Right panel: somatic VAF ------------------------------------------------
# Germline SNPs are dropped: they are the identity check (they confirm this is
# the same patient's material) but they carry no information about selection.
#
# Of the somatic calls, only those seen at BOTH timepoints are plotted, since
# the panel is about change and a gene measured once cannot show any. That
# rule drops two, both marginal: ARID1A (P17 only, 1 alt read at 40x) and
# NOTCH1 (P8 only, 3 alt reads at 150x, VAF 2%). Neither is callable with
# confidence, and plotting either leaves an unlabelled orphan point that
# reads as a data error. It leaves the seven the memo cites. NOTCH1's
# apparent disappearance is noted in notes.md rather than drawn here.
#
# Only P8 and P17 were sequenced, so this panel has two points where the left
# has four. That gap is the point of next step 2 in the memo: a P6 timepoint
# is what would test the trajectory directly. Showing it honestly, rather
# than padding it, is why the panels get free x scales.

som <- seq[seq$variant_class != "germline_snp", ]
both <- names(which(table(unique(som[, c("gene", "passage")])$gene) == 2))
som <- som[som$gene %in% both, ]
stopifnot(length(both) == 7)
vaf <- data.frame(
  x = passage_label(som$passage),
  value = 100 * som$vaf,
  key = som$gene,
  highlight = som$gene == "MAP2K1",
  censored = FALSE,
  panel = "Variant allele frequency (%, log scale)",
  stringsAsFactors = FALSE
)

# Both panels on a log y axis, so a given vertical distance means the same
# proportional change in each and the two can be read against each other.
# Every VAF here is above 1%, so nothing is lost at the bottom.
d <- rbind(ic50, vaf)
d$panel <- factor(d$panel, levels = c("IC50 (uM, log scale)",
                                      "Variant allele frequency (%, log scale)"))

# Label the right-hand end of every line, in both panels -- a different
# passage in each (P18 on the left, P17 on the right). An earlier version
# named trametinib alone on the left, on the grounds that the other seven
# read as an undifferentiated mass. On a log IC50 axis they no longer do:
# they sit at distinct potencies a reader may well want to identify, and
# leaving them anonymous invites the question of what is being hidden.
last_x <- function(df) df[df$x == max(as.integer(df$x)) |
                            as.integer(df$x) == max(as.integer(df$x)), ]
lab <- do.call(rbind, lapply(split(d, d$panel), last_x))

# Push apart labels that would overlap, of which there are now two cases:
# APC (49%) and KRAS (46%) on the right, and osimertinib and trametinib on
# the left, which are not merely close but identical -- both censored at
# exactly 1 uM. Rather than nudge pairs by name, which breaks the moment the
# data changes, separate any pair closer than MIN_LABEL_GAP log units.
# Works upward from the lowest label so the pushes accumulate instead of
# fighting each other. Only the drawn position moves -- the point itself
# stays on its true value.
#
# Ties are ordered highlighted-first so the pushed label is the grey one:
# trametinib is the line the reader is being asked to follow, and it should
# sit on its own value.
# The gap is a fraction of each panel's own y range, not a fixed number of
# log units. The panels differ by about fourfold in how many log units they
# span -- IC50 covers 0.0036 to 43 uM, VAF only 10% to 93% -- so one absolute
# gap is legible on the right and invisible on the left. A fixed 0.055 left
# osimertinib and trametinib still overlapping.
LABEL_GAP_FRACTION <- 0.05
lab$label_y <- lab$value
for (pn in levels(lab$panel)) {
  i <- which(lab$panel == pn)
  i <- i[order(lab$label_y[i], !lab$highlight[i])]
  min_gap <- LABEL_GAP_FRACTION * diff(range(log10(d$value[d$panel == pn])))
  if (length(i) > 1) {
    for (j in seq_along(i)[-1]) {
      gap <- log10(lab$label_y[i[j]]) - log10(lab$label_y[i[j - 1]])
      if (gap < min_gap) {
        lab$label_y[i[j]] <- 10^(log10(lab$label_y[i[j - 1]]) + min_gap)
      }
    }
  }
}

p <- ggplot(d, aes(x = x, y = value, group = key)) +
  geom_line(aes(colour = highlight, linewidth = highlight)) +
  # Open circles for lower bounds, filled for measured values. fill = "white"
  # needs a shape that has a fill, hence 21 against 19.
  geom_point(aes(colour = highlight, size = highlight, shape = censored),
             fill = "white", stroke = 0.9) +
  scale_shape_manual(values = c("FALSE" = 19, "TRUE" = 21), guide = "none") +
  geom_text(data = lab,
            aes(y = label_y, label = key,
                colour = ifelse(highlight, "hl", "plain")),
            hjust = -0.15, size = 3.1, show.legend = FALSE) +
  facet_wrap(~panel, scales = "free") +
  scale_colour_manual(values = c("TRUE" = "#b2182b", "FALSE" = "grey70",
                                 "hl" = "#b2182b", "plain" = "grey45"),
                      guide = "none") +
  scale_linewidth_manual(values = c("TRUE" = 1.1, "FALSE" = 0.5),
                         guide = "none") +
  scale_size_manual(values = c("TRUE" = 3, "FALSE" = 1.8), guide = "none") +
  scale_x_discrete(expand = expansion(mult = c(0.12, 0.42)), drop = TRUE) +
  scale_y_log10() +
  labs(
    title = "ORG-CR-031: trametinib tracks passage; nothing else does",
    subtitle = paste("Of eight compounds only trametinib moves, and it moves at every passage step -- including P6 to P8,",
                     "\ntwo weeks apart at the same seeding density. Of seven somatic variants only MAP2K1 (MEK1) moves."),
    x = NULL, y = NULL,
    caption = paste("One run per passage; sequencing exists only at P8 and P17.",
                    "Open circles are lower bounds: viability never reached 50%, so the point is the highest dose tested.",
                    "\nMAP2K1 p.Q56P is an activating MEK1 mutation; trametinib is a MEK inhibitor.")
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
