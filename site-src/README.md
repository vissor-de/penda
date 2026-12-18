# penda.pro source

This folder holds everything that builds the website for Penda. The built site is plain static HTML, CSS, fonts and pictures in `site/`, which is what Cloudflare Pages serves. Nothing in `site-src/` is served.

## Build

From the repository root:

```bash
python3 site-src/build.py
```

The build empties `site/` and writes it again from scratch, so never edit files in `site/` by hand: change the inputs here and build. `--out DIR` writes somewhere else instead, which is useful for comparing two builds. A build takes a few seconds and is reproducible: building twice gives the same bytes.

The build runs four steps.

1. It copies `static/` (favicons, the touch icon and the menu script) and the three Geist fonts from `design/site/assets/`.
2. `generator/images.py` exports every picture as JPEG and WebP at 1x and 2x with macOS `sips` and `cwebp`, and records the sizes in `images.json`.
3. `generator/site.py` writes every page and the stylesheet. It reads the design boards in `design/site/desktop/` and `design/site/mobile/` for text, sizes, colours and drawings, and `CHANGELOG.md` for the release notes. `generator/pages.py` holds the pages other than Home and Download, `generator/illus.py` turns board drawings into markup and classes, and `generator/board.py` reads the board HTML. `styles/base.css` and `styles/pages.css` are the hand-written part of the stylesheet.
4. `generator/finalize.py` turns the remaining inline styles into classes (so the Content Security Policy needs no inline styles), gives every file in `site/assets/` a content hash in its name and updates every reference, and writes `robots.txt`, `sitemap.xml` and `_headers`.

## What it reads and writes

It reads only from the repository: `design/site/` (boards, board pictures and fonts), `CHANGELOG.md`, and `site-src/`. Two pictures are larger renders from the app, kept in `site-src/images/` because `app/previews/` is not in git: `watercolour-glaze.png` (from `app/previews/P3/p1-glaze_t24.70.png`) and `nonpareil.png` (from `app/previews/WB4/m0-nonpareil_t55.11.png`).

It writes `site/` and `site-src/images.json`.

## Requirements

The build needs macOS (for `sips`), Python 3.12 or later and `cwebp` 1.6.0 (`brew install webp`). It uses only the Python standard library.

The checks in `tools/` need Playwright for `compare-boards.py`; `pip install -r site-src/requirements.txt` installs the pinned version, and `python3 -m playwright install chromium-headless-shell` installs its browser.

## Checks

Run these from the repository root after a build. All must pass before a deploy.

```bash
python3 site-src/tools/check-links.py
```

```bash
python3 site-src/tools/check-rules.py
```

```bash
python3 site-src/tools/compare-boards.py
```

`check-links.py` resolves every internal link and asset reference. `check-rules.py` checks the house rules: no em dash, no typed "Penda" wordmark in the header or footer, no uppercase transform, no box shadow.

`compare-boards.py` measures every page against the design boards in headless Chromium at 1440 and 390 px and must report 0. Besides text and images it pairs drawings: every board `<svg>` (with as many shapes, and as many of them in view) and every painted background, `::before` and `::after` included, needs a counterpart at the same place and size (within 2 px). Intended differences, each with its reason, are in `tools/board-exceptions.json`. `--widths 1100,1280,1920` checks other widths for overlaps and edge crossings.

## Deploy

From the repository root, after a build and the checks:

```bash
npx wrangler pages deploy site --project-name penda --branch main
```

Files in `site/assets/` carry a content hash in their names and are cached for a year (see `_headers`), so a changed file always gets a new name.
