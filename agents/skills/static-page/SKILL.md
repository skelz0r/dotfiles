---
name: static-page
description: Build a self-contained static HTML page (or a small set of pages) styled with a project's visual identity, check it in a browser and publish it on assets.delmai.re, public or behind a password. Base rules shared by the skills that generate pages (pr-review-guide, decision-mockups), and the workflow to follow directly for any other page. Use instead of a claude.ai Artifact whenever an HTML page is meant for someone else, when the user asks for "une page html", "une page à partager", "un doc html", "une page statique qui explique X", "une overview de PR", "une présentation", "un rapport", "une démo", "an HTML page", "a PR overview", "a presentation", "a report", "a demo page", or any one-off report, explainer or comparison meant to be read in a browser and shared by link.
---

# Static page

How to build, check and publish a static HTML page. Skills that generate a
specific kind of page (`pr-review-guide`, `decision-mockups`, `feature-pitch`) follow these
rules and add their own content rules, components and token roles. For any
other page, follow this skill directly:

1. Frame with the user: what the page is for, who reads it, its language,
   the slug.
2. Create the files where described below: a source (markdown rendered by
   a small `build.py`, or `build.py` alone for generated pages) and a
   `style.css` with the tokens of the project's identity. A single short
   page may be a hand-written `index.html` instead: then it is the source.
3. Build, look at the result, fix until zero warning and nothing looks off.
4. Publish, then iterate in the source.

## Principles

- **Pure HTML and CSS.** No UI framework (DSFR, Bootstrap, Tailwind file),
  no CDN, no web font, no script beyond what the page strictly needs. The
  page opens from disk, survives an upload to any static host and stays
  readable in five years.
- **One source, one build.** The source (markdown or `build.py`) is the
  only file ever edited; generated HTML is overwritten on each build and
  never touched by hand. The build prints its warnings and must end with
  zero.
- **Videos play at 2×.** Every `<video>` gets `defaultPlaybackRate` and
  `playbackRate` set to 2 by a few lines of script, and the page says so
  next to them: screencasts paced for a human demo are slow to watch one
  after another (the user's request after a nine-video guide).
- **`noindex`.** Every generated page carries
  `<meta name="robots" content="noindex">`; the server also sends
  `X-Robots-Tag`, the meta keeps it true on any other host.
- **The project's look, not its branding.** Colors and components follow
  the project's design system. Official blocks and logos (the "République
  française" block, a partner's logo) are only drawn when the page mimics
  the product itself, never on a working document about it.

## Where the files live

```bash
mkdir -p ~/share/<slug>
cp <skill>/assets/<files> ~/share/<slug>/   # when a page skill provides them (pr-review-guide: its build.py runs from the skill)
ln -s ~/share/<slug> <working-dir>/<gitignored-dir>/<name>
```

Real files in `~/share`, symlink from a gitignored directory of the project
(e.g. `sandbox/<topic>/`), never the other way round: the link must keep
working on another machine.

## Finding the project's identity

Look, in this order, and stop at the first conclusive source:

0. **`DESIGN.md`** at the product's root (written by `create-design-md`):
   its frontmatter colours and typography are the tokens; its rules and
   Don'ts hold on the page. When it says the DSFR governs, go on to 1.
1. **DSFR (French government)**: `@gouvfr/dsfr` in `package.json`,
   `dsfr-view-components` or `dsfr-form_builder` in a `Gemfile`, `fr-`
   prefixed classes in views, a `.gouv.fr` domain in the config or README.
   Use the DSFR preset (the page skill's, or the one below).
2. **Tailwind**: `tailwind.config.*` (`theme.extend.colors`) or a CSS file
   with `@theme { --color-* }`.
3. **CSS custom properties**:
   `grep -rhoE -- '--(color-)?(primary|brand|main)[a-z-]*: *#[0-9a-fA-F]{3,8}'`
   over `app/assets`, `app/frontend`, `app/javascript`, `src/styles`,
   `public/`.
4. **SCSS variables**: `$primary`, `$brand-*`, `$color-*`.

Nothing conclusive: ask the user for a primary color, or keep the neutral
defaults of the page skill's `style.css`. Then set the tokens at the top
of `style.css` (`theme.css` for pr-review-guide, whose `style.css` is
overwritten at each build) following the page skill's token table, keep the semantic
colors (info, good, warning) unless they clash with the primary so they
read the same across projects, and check the contrast of text on the
primary (WCAG AA, 4.5:1). Marianne and other project fonts are not
embedded: the fallback stack is enough.

For a page without a page skill, declare the tokens on `:root` and use
them everywhere (`--font`, `--text`, `--muted`, `--border`, `--surface`,
`--primary`, `--primary-light`, `--info`, `--good`, `--warning`). DSFR:

```css
--font: Marianne, "Segoe UI", system-ui, -apple-system, sans-serif;
--primary: #000091;
--primary-light: #e3e3fd;
```

## Looking at the result

`file://` URLs are rejected by agent-browser: serve the folder.

```bash
cd ~/share/<slug> && python3 -m http.server 8765
agent-browser set viewport 1440 1000
agent-browser open "http://localhost:8765/?v=1"
agent-browser screenshot --full desktop.png
agent-browser set viewport 400 900
agent-browser screenshot --full mobile.png
```

Every page or tab, at desktop width and at ~400px. Reload with a new query
string (`?v=2`) after each build to dodge the cache.

## Publishing

Through the `upload-assets` skill, into a folder named after the slug
followed by a short random suffix, unless the user picks another one:
`<slug>-<8 hex>` (e.g. `apistration-pr-500-review-3f9a1c2e`). A bare slug
is guessable from the PR number, and a public folder is only as private
as its URL. Draw the suffix once, keep it next to the sources, and reuse
it on every republish so the shared link never changes:

```bash
FOLDER_FILE=~/share/<slug>/.assets-folder
[[ -f "$FOLDER_FILE" ]] || echo "<slug>-$(openssl rand -hex 4)" > "$FOLDER_FILE"
FOLDER="$(cat "$FOLDER_FILE")"
```

The dotfile is skipped by the upload. A page already published under a
bare slug keeps it unless the user asks to move it: the old URL may have
been shared.

- **Exclude the sources**: `--except` the source file, `build.py` and any
  notes file, so only what the page needs goes online.
- **Access**: ask whether the page is public or behind a password, unless
  the user already said. Recommend the password when the page holds
  anything internal (unreleased features, another team's plans, real
  names); a public page is fine for material meant to be shared widely.
  Republishing to a protected folder keeps its password.
- **Last check before the upload**: no personal data, token, internal URL
  or real identity left in the page.
- Give the URL (with the password and the direct link when protected),
  then offer the next step of the skill.
- **A report tied to a pull request** (the branch's own PR, or the PR the
  work follows up): amend its description without asking, with
  `gh pr edit <n> --body-file`. Add a line linking the report, and
  remove from the description the images the report now carries
  (screenshots, charts, tables pasted as images), so they live in one
  place. Show the user the new description.
- **Password in GitHub text**: on a private repository
  (`gh repo view --json visibility`), every PR description, PR comment
  or issue comment that links a protected page gives the direct link
  (`…/#k=<password>`) and the password in clear, each time, so a reader
  never has to ask for it: `Guide : <url>/#k=<pw> (mot de passe : <pw>)`.
  On a public repository, give only the URL there and the password to
  the user. The server keeps only a hash: on a republish, take the
  password from the conversation or from the text where it was written
  before, otherwise ask the user rather than replace it.

To iterate, edit the source, rebuild and republish to the same folder
(the one in `.assets-folder`).
