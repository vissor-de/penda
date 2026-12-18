# penda.pro

The website for Penda: static HTML and CSS, no framework, no build step at deploy time.

Deploy (Cloudflare Pages, project `penda`, from the repository root):

```bash
npx wrangler pages deploy site --project-name penda --branch main
```

Before deploying, run `python3 site/tools/check-links.py` and `python3 site/tools/check-rules.py`; both must pass.
Files in `assets/` carry a content hash in their names and are cached for a year (see `_headers`), so a changed
file needs a new name, with every reference updated.
