# penda.pro: approved designs (source for the website build)

These are the approved page designs for penda.pro, exported from the design canvas. They are the visual source of truth. They are NOT the site: they are design boards with inline styles, drawn at 2x (desktop boards are 2880 px wide for a 1440 px layout; mobile boards are 780 px wide for a 390 px layout).

- `desktop/`: Home, Materials, Hands, Colour, Export, Download, Requirements, Releases, Help, Privacy, Terms.
- `mobile/`: Home, Materials, Hands, Colour, Export, Download (the other pages follow the same mobile patterns).
- `assets/`: every image (engine renders and the hero oil photo) and the Geist font files the boards use. Images are referenced as `../assets/<id>.jpg`.

Each file still starts with `<script src="./support.js">` and wraps the page in `<x-dc>` / `<helmet>`: those are design-canvas wrappers and are not needed. The page content is the `<div id="page">` inside.

Rules that come with these designs:
- Imagery is only engine renders (and the hero oil photo). No app screenshots; all app UI is drawn in HTML/CSS.
- Header and footer show only the logo symbol, never a typed "Penda" wordmark.
- No em dashes, no tracked uppercase labels, no drop shadows, no underlined navigation links, no coloured accent stripes.
- Native scrolling only (no smooth-scroll libraries).
- Penda is powered by Vissor: legal notice links to https://vissor.de/legal-notice, contact hi@vissor.de, licence GPL-3.0, source https://github.com/vissor-de/penda.
