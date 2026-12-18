"""Builds penda.pro into site/ from the design boards (design/site/) and the inputs in site-src/.

    python3 site-src/build.py              # writes site/
    python3 site-src/build.py --out DIR    # writes DIR instead

The output directory is emptied first: everything in it comes from this build. See site-src/README.md.
"""
import os, runpy, shutil, sys

SRC = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(SRC)
GEN = os.path.join(SRC, 'generator')


def main():
    args = sys.argv[1:]
    out = os.path.abspath(args[args.index('--out') + 1]) if '--out' in args else os.path.join(REPO, 'site')
    if out in (REPO, SRC) or os.path.commonpath([out, SRC]) == SRC:
        sys.exit('refusing to build into %s' % out)
    os.environ['PENDA_SITE_OUT'] = out

    # 1. A clean output directory with the files that are copied as they are.
    if os.path.isdir(out): shutil.rmtree(out)
    shutil.copytree(os.path.join(SRC, 'static'), out)
    fonts = os.path.join(out, 'assets', 'fonts')
    os.makedirs(fonts)
    for name in ('Geist-Regular.woff2', 'Geist-Medium.woff2', 'Geist-SemiBold.woff2'):
        shutil.copy2(os.path.join(REPO, 'design', 'site', 'assets', name), fonts)

    # 2. Pictures, 3. pages and stylesheet, 4. classes, content hashes, robots.txt, sitemap.xml, _headers.
    sys.path.insert(0, GEN)
    for step in ('images.py', 'site.py', 'finalize.py'):
        print('site-src:', step)
        runpy.run_path(os.path.join(GEN, step), run_name='__main__')
    print('site-src: built', out)


if __name__ == '__main__':
    main()
