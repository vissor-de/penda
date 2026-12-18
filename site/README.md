# penda.pro

The website for Penda: static HTML and CSS, no framework, no build step at deploy time.

Deploy (Cloudflare Pages, project `penda`, from the repository root):

```bash
npx wrangler pages deploy site --project-name penda --branch main
```

Before deploying, run `python3 site/tools/check-links.py` and `python3 site/tools/check-rules.py`; both must pass.

`site/tools/compare-boards.py` measures every page against the design boards in headless Chromium (Playwright) at 1440 and 390 px and must report 0. Besides text and images it pairs drawings: every board `<svg>` (with as many shapes, and as many of them in view) and every painted background, `::before` and `::after` included, needs a counterpart at the same place and size (±2 px). Intended differences, each with its reason, are in `site/tools/board-exceptions.json`. `--widths 1100,1280,1920` checks other widths for overlaps and edge crossings.
Files in `assets/` carry a content hash in their names and are cached for a year (see `_headers`), so a changed
file needs a new name, with every reference updated.
