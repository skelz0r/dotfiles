---
name: upload-assets
description: Upload local files or folders to the static site assets.delmai.re (served from /var/www/assets on the apps server), public or behind a password per folder, and return their URLs. Use when the user wants to upload, host, publish or share files, images, PDFs, slides or a static HTML page on assets.delmai.re, or to put a password on (or remove it from) a folder there. Also the publishing step for any page already built and meant for someone else (to build one, use static-page), instead of a claude.ai Artifact. Triggers on "upload assets", "upload sur assets", "mettre en ligne sur assets", "héberger sur assets.delmai.re", "publie la page", "envoie le lien au designer", "partage le rapport", "publish this page", "send the link", "share this report", "protège par mot de passe", "mets un mdp sur le dossier".
---

# Upload assets

Publish local files to `https://assets.delmai.re/<folder>/...`.

Folders are **public** unless protected by a password: no directory listing,
but URLs are guessable. A protected folder shows a page with a single
password field for everything below it, subfolders included; once typed,
a cookie keeps it unlocked for 30 days. A direct link ending in
`#k=<password>` unlocks it without typing. On the server, the folder holds
`.keys/<sha256 of the password>/<token>`, 32 random hex characters kept
when the same password is published again; the nearest `.keys` wins,
down to 3 folder levels. The page trades the password for the token at
`/.unlock/`, rate-limited per address, and the cookie
`assets_access=<sha256>-<token>` opens the folder.

Clients on the tailnet (`geo $tailnet_client` in
`/etc/nginx/conf.d/tailnet.conf`) skip the password: from this machine a
protected folder answers 200 without it. That is not a broken protection;
test anonymous access from outside the tailnet, as `publish.sh` does.
Deleting an upload because a protected folder "looked public" from here
was a mistake once.

Wraps `upload-assets` (dotfiles `bin/upload-assets`) with a staging step that
strips image and video metadata and detects overwrites. Scripts below live in this
skill's base directory. To build an HTML page to publish here, see the
`static-page` skill.

## Workflow

### 1. Gather inputs

Three inputs are required. Ask for whichever the user has not already given.

- **Folder**: destination under the assets root, used exactly as given, never
  renamed. Allowed: letters, digits, `.`, `_`, `-`, and `/` for subfolders
  (`prez-editeurs`, `clients/acme`). Never upload at the root. Public
  folders are only as private as their name: for a page, `static-page`
  appends a random suffix to the slug.
- **What to copy**: one or more local files and/or directories, optionally
  narrowed to a subset (see Selection).
- **Access**: public, or behind a password (see Access). When republishing
  to an existing folder, its current access is kept unless the user asks
  otherwise: no need to ask again.

Existing folders, useful to reuse one or avoid a clash:

```bash
ssh deploy@apps 'ls /var/www/assets'
```

### Selection

When the user wants only part of a directory ("only the html and pdf", "not
the markdown sources"), look at what it holds first to pick patterns:

```bash
find <dir> -name '.*' -prune -o -type f -print
```

Then translate the request into patterns passed to `prepare.sh`:

- `--only PATTERN` (repeatable): keep only matching files.
- `--except PATTERN` (repeatable): drop matching files, applied after
  `--only`.

Patterns match paths relative to each source directory, case-insensitively.
`*` also crosses `/`, so `*.pdf` matches `docs/annexes/a.pdf`. A directory
name matches everything below it (`docs` or `docs/`). Files passed explicitly
as sources are always uploaded. An `--only` pattern matching nothing is an
error (likely a typo). Always quote patterns.

Examples: `--only '*.html' --only '*.pdf'`, `--except '*.md' --except drafts`,
`--only docs --only index.html`.

Rules applied by the scripts, mention them only when relevant:

- A directory's **contents** go into the folder: `slides/` to folder `prez`
  gives `prez/index.html`, not `prez/slides/index.html`.
- Hidden entries inside directories (`.env`, `.git`, `.DS_Store`...) are
  skipped.
- File names are kept as-is (spaces, accents); URLs are percent-encoded.
- Symlinks are replaced by the files they point to.

### Access

- `--protect`: put a password on the folder. The password is the one the user gave, passed through the
  `ASSETS_PASSWORD` environment variable (never on the command line),
  otherwise a random one is generated. On a protected folder, it replaces
  the password.
- `--public`: remove the folder's password. Refused when the password
  comes from a parent folder.
- Neither: keep the current access. A folder inside a protected one
  inherits its password.

To change the access of a folder already online, run both scripts with
`--protect` or `--public` and no source: nothing is uploaded.

The folder must be at most 3 levels deep to be protected
(`clients/acme/2026`). The key lands on the server before the files, so
they are never public in between. Replacing a password invalidates the
old one at once.

### 2. Prepare

```bash
[ASSETS_PASSWORD=...] scripts/prepare.sh [--only PATTERN]... [--except PATTERN]... \
  [--protect | --public] <folder> <source> [<source>...]
```

Copies the selected files into a temporary staging dir (originals untouched),
strips EXIF/XMP/IPTC from images (keeps ICC profile and orientation) and the
metadata of MOV, MP4, M4V, QT, 3GP and 3G2 videos (keeps the rotation), refuses
if GPS data remains, then compares with the server. Prints the staging dir,
the access the folder will have, files to upload, files that will be overwritten, remote files left untouched,
hidden entries skipped, and **broken local links**: `href`/`src` in uploaded
HTML pointing to a file neither uploaded nor already on the server, typically
a file left out by the selection.

Exit code 2 means invalid input: fix it with the user and re-run. To change
the selection, `rm -rf <stage>` and re-run with new patterns.

### 3. Confirm, only when something is left to decide

When the user asked for the publication (in their words, or by invoking a
skill whose workflow publishes, such as `pr-review-guide` or
`static-page`), that request is the go: print the recap and publish
without asking again. Asking "je publie ?" after "fais un guide de revue"
only costs a round trip.

Stop and ask only for what the user has not decided:

- **overwrites** of files this session did not publish: existing URLs
  would serve new content;
- **broken local links**, with a suggested pattern change to include the
  missing files;
- the **access**, when it was not given and the folder is new (see
  Access);
- anything personal, a token or a real identity found in the files.

The recap, printed either way:

- destination URL
- access: public, protected (new or replaced password), or protected by an
  existing password
- files to upload (full list if short, count otherwise)
- overwrites, stated explicitly
- hidden entries skipped, if any

If the user declines, `rm -rf <stage>`.

### 4. Publish

```bash
scripts/publish.sh <folder> <stage>
```

Sets or removes the password, uploads with `upload-assets`, checks every
URL answers HTTP 200 with the key, that one anonymous request per
folder is locked out (401) and, for a new password, that its access
cookie opens the folder from outside the tailnet, deletes the
staging dir on success and keeps it on failure for a retry. The
anonymous request goes from the server to its public address, outside
the tailnet. Prints the access, with the password and the direct link
when it set one; on failure the files are already online, and the
password it set is still printed.

### 5. Report

Give the URLs, and the password and the direct link when the folder was
just protected (an existing password cannot be shown: only its hash is
stored). For a static site with an `index.html` at the folder root, lead
with `https://assets.delmai.re/<folder>/`: nginx serves the `index.html` there
(and redirects `/<folder>` to it). Other pages are linked by full path. Many
files: entry points plus a count.

## Limits

- A password is shared by everyone who gets it: to revoke it, re-run with
  `--protect` to replace it. The hash is unsalted: prefer the generated
  password to a short one chosen by hand.
- Upload never deletes: remote files absent locally stay on the server.
  Remove them only when explicitly asked:
  `ssh deploy@apps 'rm /var/www/assets/<folder>/<file>'`.
- `exiftool` cannot rewrite MKV, WebM, AVI, MTS and M2TS videos, nor remove
  the GPS track a drone or an action camera writes along the picture: those
  videos are refused when a position is found, with the `ffmpeg` command
  that makes a clean copy. Without a position they are published with
  their other metadata (software, device). Other video formats are not checked.
- PDF and office documents keep their metadata (author, software...).
- The link check only reads `href`/`src` attributes in HTML: CSS `url()`,
  `srcset` and links built by JavaScript are not checked. Absolute links
  outside `/<folder>/` are ignored.
- Requires `exiftool`, `jq`, `python3` and `openssl`, and SSH access to
  `deploy@apps`.
