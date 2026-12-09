"""The Commits and Specification tabs, generated from git by build.py.

Commits: `git log --first-parent --reverse base..sha`, each commit a card with
its full message, its files (status, +/-, GitHub link at the commit) and one
folding diff per file, cut past DIFF_LINES lines; generated files are listed
without diff. Only the « À regarder » line of a commit is written by hand.

Specification: the RSpec examples the PR adds, changes or deletes, read by a
static parse with Prism (spec_tree.rb) of each spec file at the base and at
the head. An example is keyed by its chain of describe/context titles and its
own title: present only at the head, new; only at the base, deleted; at both
with a different source, changed. A renamed title is a deletion plus a new one.
"""

import datetime
import fnmatch
import hashlib
import html
import json
import re
import subprocess
from collections import OrderedDict

DIFF_LINES = 150
GENERATED_NAMES = [
    "Gemfile.lock", "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb", "Podfile.lock",
    "Cargo.lock", "poetry.lock", "uv.lock", "composer.lock", "go.sum", "Package.resolved", "*.min.js", "*.min.css",
    "*.map", "*.snap",
]
GENERATED_PATHS = [
    "db/schema.rb", "db/*_schema.rb", "db/structure.sql", "vendor/*", "node_modules/*", "app/assets/builds/*",
    "__snapshots__/*",
]
SPEC_FILE = re.compile(r"(^|/)spec/.*_spec\.rb$")
MONTHS = {
    "fr": ["janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc."],
    "en": ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
}
LABELS = {
    "fr": {
        "commits": "commits", "files": "fichiers", "file": "fichier", "look": "À regarder :", "skim": "survol",
        "hint": "commit suivant / précédent", "open": "déplier", "diffs": "diffs", "expand": "Tout déplier",
        "collapse": "Tout replier", "message": "Message", "file_list": "Fichiers", "generated": "généré, diff omis",
        "binary": "binaire", "more": "{n} lignes de plus : voir la suite sur GitHub", "merge": "merge, diff omis",
        "sizes": "Taille des commits", "no_diff": "aucune ligne modifiée",
        "touched": "comportements touchés", "new": "nouveaux", "changed": "modifiés", "deleted": "supprimés",
        "all": "Tous", "st_new": "nouveau", "st_changed": "modifié", "st_deleted": "supprimé", "dynamic": "dynamique",
        "dynamic_title": "titre calculé à l'exécution (interpolation, boucle, exemples partagés) : affiché tel qu'écrit",
        "setup_only": "Aucun exemple ajouté, modifié ni supprimé : seul le contexte (let, before, helpers) change.",
        "parse_error": "Prism n'a pas pu lire ce fichier entièrement ({error}) : l'arbre peut être incomplet.",
        "run": "Lancer ces specs", "no_spec": "Cette PR ne touche aucune spec RSpec.",
        "renamed": "renommé depuis", "filters": "Filtrer par statut", "base": "base",
    },
    "en": {
        "commits": "commits", "files": "files", "file": "file", "look": "Look at:", "skim": "skim",
        "hint": "next / previous commit", "open": "expand", "diffs": "diffs", "expand": "Expand all",
        "collapse": "Collapse all", "message": "Message", "file_list": "Files", "generated": "generated, diff left out",
        "binary": "binary", "more": "{n} more lines: see the rest on GitHub", "merge": "merge, diff left out",
        "sizes": "Commit sizes", "no_diff": "no line changed",
        "touched": "behaviours touched", "new": "new", "changed": "changed", "deleted": "deleted",
        "all": "All", "st_new": "new", "st_changed": "changed", "st_deleted": "deleted", "dynamic": "dynamic",
        "dynamic_title": "title computed at run time (interpolation, loop, shared examples): shown as written",
        "setup_only": "No example added, changed or deleted: only the setup (let, before, helpers) changes.",
        "parse_error": "Prism could not read this file entirely ({error}): the tree may be incomplete.",
        "run": "Run these specs", "no_spec": "This PR touches no RSpec spec.",
        "renamed": "renamed from", "filters": "Filter by status", "base": "base",
    },
}


def esc(value):
    return html.escape(str(value), quote=True)


class Repo:
    def __init__(self, checkout, repo, sha, pr, warn, notes):
        self.checkout, self.repo, self.sha, self.pr = checkout, repo, sha, pr
        self.warn, self.notes = warn, notes
        self.base = None

    def git(self, *args, check=True):
        result = subprocess.run(["git", "-C", self.checkout, "-c", "core.quotePath=false", *args],
                                capture_output=True, text=True, errors="replace")
        if check and result.returncode:
            raise RuntimeError(f"git {' '.join(args[:3])}: {result.stderr.strip()[:200]}")
        return result.stdout

    def rev(self, ref):
        result = subprocess.run(["git", "-C", self.checkout, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"],
                                capture_output=True, text=True)
        return result.stdout.strip() if not result.returncode else None

    def ancestor(self, commit, of):
        return not subprocess.run(["git", "-C", self.checkout, "merge-base", "--is-ancestor", commit, of],
                                  capture_output=True).returncode

    def resolve_base(self, declared):
        """`base` of the front matter, else the merge base with the PR's base branch, which stays right when the
        branch merged its base in, else, once the PR is merged with a merge commit, the merge base with the base branch just before that merge,
        else the parent of the PR's first commit."""
        if declared:
            self.base = self.rev(declared)
            if not self.base:
                self.warn(f"front matter: base `{declared}` is not a commit of {self.checkout}")
            return self.base
        pr_info = {}
        if self.pr:
            result = subprocess.run(["gh", "pr", "view", str(self.pr), "-R", self.repo, "--json", "baseRefName,commits,mergeCommit"],
                                    capture_output=True, text=True, timeout=60)
            pr_info = json.loads(result.stdout) if not result.returncode else {}
        ref = pr_info.get("baseRefName")
        candidates = [f"origin/{ref}", ref] if ref else ["origin/HEAD"]
        for candidate in candidates:
            tip = self.rev(candidate)
            if not tip:
                continue
            fork = self.git("merge-base", tip, self.sha, check=False).strip()
            if fork and fork != self.sha:
                self.base = fork
                break
        merged = (pr_info.get("mergeCommit") or {}).get("oid")
        if not self.base and merged and self.rev(merged + "^"):
            fork = self.git("merge-base", merged + "^", self.sha, check=False).strip()
            self.base = fork if fork and fork != self.sha else None
        oids = [c["oid"] for c in pr_info.get("commits", [])]
        own = [oid for oid in oids if self.rev(oid) and self.ancestor(oid, self.sha)]
        if own and not self.base:
            first_parent = self.rev(own[0] + "^")
            if first_parent:
                self.base = first_parent
        if not self.base:
            self.warn("no base found for the Commits and Specification tabs: set `base` in the front matter")
        return self.base

    def exists(self, path):
        return not subprocess.run(["git", "-C", self.checkout, "cat-file", "-e", f"{self.sha}:{path}"],
                                  capture_output=True).returncode

    def commit_url(self, sha):
        base = f"https://github.com/{self.repo}"
        return f"{base}/pull/{self.pr}/commits/{sha}" if self.pr else f"{base}/commit/{sha}"

    def blob_url(self, sha, path, line=None):
        from urllib.parse import quote
        return f"https://github.com/{self.repo}/blob/{sha}/{quote(path, safe='/')}" + (f"#L{line}" if line else "")


def generated(path, extra):
    name = path.rsplit("/", 1)[-1]
    for pattern in GENERATED_NAMES:
        if fnmatch.fnmatch(name, pattern):
            return True
    for pattern in GENERATED_PATHS + extra:
        if fnmatch.fnmatch(path, pattern) or fnmatch.fnmatch(path, "*/" + pattern):
            return True
    return False


def name_status(repo, *args):
    """[(status, old, new)] in git's diff order, renames detected."""
    raw = repo.git(*args, "-M", "--name-status", "-z", "--format=").split("\0")
    entries, i = [], 0
    while i < len(raw) and raw[i]:
        status = raw[i]
        if status[0] in "RC":
            entries.append((status[0], raw[i + 1], raw[i + 2]))
            i += 3
        else:
            entries.append((status[0], raw[i + 1], raw[i + 1]))
            i += 2
    return entries


def file_patches(patch):
    chunks = re.split(r"^(?=diff --git )", patch, flags=re.M)
    return [chunk for chunk in chunks if chunk.startswith("diff --git ")]


def patch_stats(chunk):
    binary = bool(re.search(r"^(Binary files .* differ|GIT binary patch)$", chunk, re.M))
    body = chunk.split("\n@@", 1)
    lines = ("@@" + body[1]).splitlines() if len(body) > 1 else []
    added = sum(1 for line in lines if line.startswith("+"))
    removed = sum(1 for line in lines if line.startswith("-"))
    return lines, added, removed, binary


def diff_html(lines, labels, more_url):
    out, old, new = [], 0, 0
    for line in lines[:DIFF_LINES]:
        hunk = re.match(r"@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@", line)
        if hunk:
            old, new = int(hunk.group(1)), int(hunk.group(2))
            out.append(f'<span class="h"><span class="ln"></span>{esc(line)}</span>')
        elif line.startswith("+"):
            out.append(f'<span class="p"><span class="ln">{new}</span>{esc(line)}</span>')
            new += 1
        elif line.startswith("-"):
            out.append(f'<span class="m"><span class="ln">{old}</span>{esc(line)}</span>')
            old += 1
        elif line.startswith("\\"):
            out.append(f'<span class="c dim"><span class="ln"></span>{esc(line)}</span>')
        else:
            out.append(f'<span class="c"><span class="ln">{new}</span>{esc(line)}</span>')
            old, new = old + 1, new + 1
    cut = ""
    if len(lines) > DIFF_LINES:
        cut = f'<p class="diff-more"><a href="{esc(more_url)}">{esc(labels["more"].format(n=len(lines) - DIFF_LINES))}</a></p>'
    return f'<pre class="diff"><code>{"".join(out)}</code></pre>{cut}'


def unwrap(message):
    """Joins the lines a commit message was hard-wrapped at, keeping paragraphs, lists and indented blocks."""
    paragraphs = []
    for paragraph in re.split(r"\n\s*\n", message):
        lines = paragraph.split("\n")
        joined = lines[:1]
        for line in lines[1:]:
            if re.match(r"\s*([-*+]|\d+[.)])\s|\s{2,}|\t", line) or re.match(r"\s{2,}|\t", joined[-1]):
                joined.append(line)
            else:
                joined[-1] = joined[-1].rstrip() + " " + line.strip()
        paragraphs.append("\n".join(joined))
    return "\n\n".join(paragraphs)


def blocks_gauge(added, removed, largest):
    total = added + removed
    filled = max(1, round(5 * (total / largest) ** .5)) if total and largest else 0
    adds = round(filled * added / total) if total else 0
    cells = ["a"] * adds + ["d"] * (filled - adds) + [""] * (5 - filled)
    return '<span class="blocks" aria-hidden="true">' + "".join(f'<i class="{c}"></i>' if c else "<i></i>" for c in cells) + "</span>"


def path_html(path):
    folder, _, name = path.rpartition("/")
    return (f'<span class="dir">{esc(folder)}/</span>' if folder else "") + esc(name)


def commit_files(repo, sha, merge, labels, extra_generated):
    diff_args = ["show", sha, "--diff-merges=first-parent"] if merge else ["show", sha]
    entries = name_status(repo, *diff_args)
    patches = file_patches(repo.git(*diff_args, "-M", "--format=", "--patch"))
    parent = repo.rev(sha + "^")
    files = []
    for index, (status, old, new) in enumerate(entries):
        chunk = patches[index] if index < len(patches) else ""
        lines, added, removed, binary = patch_stats(chunk)
        files.append({"status": status, "old": old, "new": new, "lines": lines, "added": added, "removed": removed,
                      "binary": binary, "generated": generated(new, extra_generated)})
    if len(patches) != len(entries):
        repo.warn(f"commit {sha[:9]}: {len(entries)} files but {len(patches)} patches, diffs may be misaligned")
    return files, parent


def file_html(repo, sha, parent, item, labels):
    status, old, new = item["status"], item["old"], item["new"]
    link = repo.blob_url(parent, old) if status == "D" and parent else repo.blob_url(sha, new)
    renamed = f' <span class="dim">← {esc(old)}</span>' if status == "R" and old != new else ""
    counts = []
    if item["added"]:
        counts.append(f'<span class="add">+{item["added"]}</span>')
    if item["removed"]:
        counts.append(f'<span class="del">−{item["removed"]}</span>')
    note = ""
    if item["binary"]:
        note = labels["binary"]
    elif item["generated"]:
        note = labels["generated"]
    elif not item["lines"]:
        note = labels["no_diff"]
    count_html = " ".join(counts) or (f'<span class="dim">{esc(note)}</span>' if note else "")
    row = (f'<span class="kind kind-{status}">{status}</span><span class="path">{path_html(new)}{renamed}</span>'
           f'<span class="n">{count_html}</span><a class="gh" href="{esc(link)}">GitHub ↗</a>')
    if note:
        aside = f' <span class="dim">{esc(note)}</span>' if counts else ""
        return f'<li><div class="file nodiff"><div class="file-row">{row}</div>{aside}</div></li>'
    more = repo.commit_url(sha) + "#diff-" + hashlib.sha256(new.encode()).hexdigest()
    return f'<li><details class="file"><summary>{row}</summary>{diff_html(item["lines"], labels, more)}</details></li>'


def look_notes(fragment, repo):
    """`::: commits` of GUIDE.md, rendered: one item per commit, `<code>sha</code>` then the « À regarder » text."""
    notes = {}
    for item in re.findall(r"<li>(.*?)</li>", fragment, re.S):
        match = re.match(r"\s*(?:<p>)?<code>([0-9a-f]{7,40})</code>\s*(.*?)(?:</p>)?\s*$", item, re.S)
        if not match:
            repo.warn(f"::: commits: item without a leading `sha`: {re.sub('<[^>]+>', '', item)[:60]}")
            continue
        text = match.group(2).strip()
        skim = '<span class="skim">' in text
        text = re.sub(r'\s*<span class="skim">.*?</span>\s*', " ", text).strip()
        notes[match.group(1)] = (text, skim)
    return notes


def commits_tab(repo, labels, lang, fragment, extra_generated, taken):
    notes = look_notes(fragment, repo)
    log = repo.git("log", "--first-parent", "--reverse", "--format=%H%x1f%P%x1f%aI%x1f%B%x1e", f"{repo.base}..{repo.sha}")
    commits = []
    for record in log.split("\x1e"):
        if not record.strip():
            continue
        sha, parents, date, message = record.strip("\n").split("\x1f", 3)
        commits.append({"sha": sha, "merge": len(parents.split()) > 1, "date": date, "message": message.strip()})
    for prefix in notes:
        if not any(c["sha"].startswith(prefix) for c in commits):
            repo.warn(f"::: commits: {prefix} is not a commit of {repo.base[:9]}..{repo.sha[:9]} (rebased?)")
    for commit in commits:
        commit["files"], commit["parent"] = commit_files(repo, commit["sha"], commit["merge"], labels, extra_generated)
        commit["added"] = sum(f["added"] for f in commit["files"])
        commit["removed"] = sum(f["removed"] for f in commit["files"])
    largest = max([c["added"] + c["removed"] for c in commits] + [1])
    ids = []
    for number in range(1, len(commits) + 1):
        key = f"commit-{number}"
        while key in taken:
            key += "-"
        taken.add(key)
        ids.append(key)
    total_files = len(set(f["new"] for c in commits for f in c["files"]))
    added = sum(c["added"] for c in commits)
    removed = sum(c["removed"] for c in commits)

    bars = []
    for number, (commit, key) in enumerate(zip(commits, ids), 1):
        subject = commit["message"].splitlines()[0] if commit["message"] else commit["sha"][:9]
        size = commit["added"] + commit["removed"]
        height = (size / largest) ** .5 * 100 if size else 0
        add_h = height * commit["added"] / size if size else 0
        del_h = height - add_h
        bars.append(f'<a href="#{key}" title="{number} · {esc(subject)} · +{commit["added"]} −{commit["removed"]}">'
                    f'<div class="bar-add" style="height:{add_h:.1f}%"></div><div class="bar-del" style="height:{del_h:.1f}%"></div></a>')
    files_word = labels["files"] if total_files != 1 else labels["file"]
    out = [f'<div class="commits-tab">',
           f'<div class="minimap" aria-label="{esc(labels["sizes"])}">{"".join(bars)}</div>',
           f'<div class="minimap-legend"><span>1</span><span>{len(commits)} {labels["commits"]} · '
           f'<span class="add">+{added}</span> <span class="del">−{removed}</span> · {total_files} {files_word}</span>'
           f'<span>{len(commits)}</span></div>',
           f'<div class="toolbar"><span class="hint"><kbd>j</kbd> <kbd>k</kbd> {labels["hint"]} · <kbd>o</kbd> {labels["open"]}'
           f' · <kbd>d</kbd> {labels["diffs"]}</span><button type="button" class="chip expand-all" '
           f'data-collapse="{esc(labels["collapse"])}">{esc(labels["expand"])}</button></div>',
           '<div class="timeline">']
    months = MONTHS.get(lang, MONTHS["en"])
    for number, (commit, key) in enumerate(zip(commits, ids), 1):
        lines = commit["message"].splitlines()
        subject = lines[0] if lines else commit["sha"][:9]
        body = "\n".join(lines[1:]).strip()
        day = datetime.datetime.fromisoformat(commit["date"])
        date = f"{day.day} {months[day.month - 1]}" if lang == "fr" else f"{months[day.month - 1]} {day.day}"
        note = next((value for prefix, value in notes.items() if commit["sha"].startswith(prefix)), None)
        count = len(commit["files"])
        skim = f'<span class="badge badge--info">{esc(labels["skim"])}</span>' if note and note[1] else ""
        look = f'<span class="look">{esc(labels["look"])} {note[0]}</span>' if note and note[0] else ""
        stat = (f'<span class="stat"><span class="add">+{commit["added"]}</span><span class="del">−{commit["removed"]}</span>'
                f'{blocks_gauge(commit["added"], commit["removed"], largest)}</span>')
        meta = (f'<span class="meta"><a href="{esc(repo.commit_url(commit["sha"]))}">{commit["sha"][:7]}</a>'
                f'<span>{count} {labels["files"] if count != 1 else labels["file"]}</span><span>{date}</span>{skim}</span>')
        message = f'<div class="msg">{esc(unwrap(body))}</div>' if body else ""
        if commit["merge"]:
            message += f'<p class="dim">{esc(labels["merge"])}</p>'
            listing = ""
        else:
            items = "".join(file_html(repo, commit["sha"], commit["parent"], f, labels) for f in commit["files"])
            listing = f'<h4>{esc(labels["file_list"])}</h4><ul class="files">{items}</ul>'
        out.append(f'<article class="commit" id="{key}"><span class="dot">{number}</span><details>'
                   f'<summary><span class="subject">{esc(subject)}</span>{stat}{meta}{look}</summary>'
                   f'<div class="body">{message}{listing}</div></details></article>')
    out.append("</div></div>")
    return "\n".join(out), len(commits)


def ruby_tree(sources, skill_dir):
    """Runs spec_tree.rb from the skill's directory, so rbenv or asdf pick the machine's Ruby, not the project's."""
    try:
        result = subprocess.run(["ruby", str(skill_dir / "spec_tree.rb")], input=json.dumps({"files": sources}),
                                capture_output=True, text=True, cwd=skill_dir, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as error:
        return None, str(error)
    if result.returncode:
        return None, result.stderr.strip().splitlines()[-1] if result.stderr.strip() else f"exit {result.returncode}"
    return json.loads(result.stdout), None


def flatten(tree, chain=(), out=None):
    out = [] if out is None else out
    for node in tree:
        flag = node["dynamic"]
        if node["kind"] == "group":
            flatten(node["children"], chain + ((node["keyword"], node["title"], flag),), out)
        else:
            out.append({"chain": chain, "keyword": node["keyword"], "title": node["title"], "line": node["line"],
                        "dynamic": flag, "source": node["source"]})
    keyed, seen = OrderedDict(), {}
    for example in out:
        key = tuple(title for _, title, _ in example["chain"]) + (example["title"],)
        seen[key] = seen.get(key, 0) + 1
        keyed[key + ((seen[key],) if seen[key] > 1 else ())] = example
    return keyed


def spec_files(repo):
    return [(status, old, new) for status, old, new in name_status(repo, "diff", repo.base, repo.sha)
            if SPEC_FILE.search(new) or SPEC_FILE.search(old)]


def uses_rspec(repo):
    listing = repo.git("ls-tree", "-r", "--name-only", repo.sha)
    return any(SPEC_FILE.search(path) for path in listing.splitlines())


def example_html(repo, status, example, labels, sha):
    line_label = f'{labels["base"]}:{example["line"]}' if status == "deleted" else f':{example["line"]}'
    badge = f'<span class="st st-{status}">{esc(labels["st_" + status])}</span>'
    dynamic = (f' <span class="dyn" title="{esc(labels["dynamic_title"])}">{esc(labels["dynamic"])}</span>'
               if example["dynamic"] else "")
    plain = example["keyword"] in ("it", "specify", "example", "scenario") or example["keyword"] == example["title"]
    keyword = "" if plain else f'<span class="kw">{esc(example["keyword"])}</span>'
    return (f'<li class="ex{" deleted" if status == "deleted" else ""}" data-s="{status}">{badge}'
            f'<span class="txt">{keyword}{esc(example["title"])}{dynamic}</span>'
            f'<a class="line" href="{esc(repo.blob_url(sha, example["path"], example["line"]))}">{esc(line_label)}</a></li>')


def tree_html(repo, nodes, labels):
    out = []
    for node in nodes:
        if node["type"] == "group":
            keyword, title, dynamic = node["group"]
            dyn = f' <span class="dyn" title="{esc(labels["dynamic_title"])}">{esc(labels["dynamic"])}</span>' if dynamic else ""
            out.append(f'<li class="grp"><div class="ctx"><span class="kw">{esc(keyword)}</span>{esc(title)}{dyn}</div>'
                       f'<ul>{tree_html(repo, node["children"], labels)}</ul></li>')
        else:
            out.append(example_html(repo, node["status"], node["example"], labels, node["sha"]))
    return "".join(out)


def build_tree(changes):
    root = {"children": [], "index": {}}
    for status, example, sha in changes:
        level = root
        for group in example["chain"]:
            key = group[:2]
            if key not in level["index"]:
                child = {"type": "group", "group": group, "children": [], "index": {}}
                level["index"][key] = child
                level["children"].append(child)
            level = level["index"][key]
        level["children"].append({"type": "example", "status": status, "example": example, "sha": sha})
    return root["children"]


def run_command(repo, paths):
    """bin/rspec when the project has it, else bundle exec rspec, from the folder holding spec/ (monorepos)."""
    groups = OrderedDict()
    for path in paths:
        folder, _, rest = ("", "", path[len("spec/"):]) if path.startswith("spec/") else path.partition("/spec/")
        groups.setdefault(folder, []).append("spec/" + rest)
    commands = []
    for folder, specs in groups.items():
        binstub = f"{folder}/bin/rspec" if folder else "bin/rspec"
        runner = "bin/rspec" if repo.exists(binstub) else "bundle exec rspec"
        line = f"{runner} " + " \\\n  ".join(specs)
        commands.append(f"(cd {folder} && {line})" if folder else line)
    return "\n".join(commands)


def spec_tab(repo, labels, fragment, skill_dir):
    """None when the project has no RSpec spec: the tab is left out."""
    if not uses_rspec(repo):
        repo.notes.append("no RSpec spec in the repository: Specification tab left out")
        return None, 0
    files = spec_files(repo)
    if not files:
        return f'<div class="spec-tab"><p>{esc(labels["no_spec"])}</p>{fragment}</div>', 0
    sources = {}
    for status, old, new in files:
        if status != "A":
            sources[f"base:{old}"] = repo.git("show", f"{repo.base}:{old}", check=False)
        if status != "D":
            sources[f"head:{new}"] = repo.git("show", f"{repo.sha}:{new}")
    trees, error = ruby_tree(sources, skill_dir)
    if trees is None:
        repo.warn(f"Specification tab left out: spec_tree.rb failed ({error}); it needs Ruby 3.3+ or `gem install prism`")
        return None, 0
    blocks, totals = [], {"new": 0, "changed": 0, "deleted": 0}
    for status, old, new in files:
        base_tree = trees.get(f"base:{old}", {"tree": [], "errors": []})
        head_tree = trees.get(f"head:{new}", {"tree": [], "errors": []})
        before, after = flatten(base_tree["tree"]), flatten(head_tree["tree"])
        changes = []
        for key, example in after.items():
            example["path"] = new
            if key not in before:
                changes.append(("new", example, repo.sha))
            elif before[key]["source"] != example["source"]:
                changes.append(("changed", example, repo.sha))
        for key, example in before.items():
            if key not in after:
                example["path"] = old
                changes.append(("deleted", example, repo.base))
        counts = {kind: sum(1 for c in changes if c[0] == kind) for kind in totals}
        for kind in totals:
            totals[kind] += counts[kind]
        chips = "".join(f'<span class="st st-{kind}">{counts[kind]} {esc(labels[kind])}</span>'
                        for kind in ("new", "changed", "deleted") if counts[kind])
        renamed = f' <span class="dim">{esc(labels["renamed"])} {esc(old)}</span>' if status == "R" and old != new else ""
        errors = head_tree["errors"] or base_tree["errors"]
        warning = f'<p class="dim">{esc(labels["parse_error"].format(error=errors[0]))}</p>' if errors else ""
        content = (f'<ul class="tree">{tree_html(repo, build_tree(changes), labels)}</ul>' if changes
                   else f'<p class="dim setup-only">{esc(labels["setup_only"])}</p>')
        blocks.append(f'<details class="spec-file" open data-empty="{"1" if not changes else "0"}">'
                      f'<summary><span>{esc(new)}{renamed}</span><span class="counts">{chips}</span></summary>'
                      f'{warning}{content}</details>')
    touched = sum(totals.values())
    strip = (f'<div class="summary-strip"><span><strong>{touched}</strong>{esc(labels["touched"])}</span>'
             + "".join(f'<span class="tone-{kind}"><strong>{totals[kind]}</strong>{esc(labels[kind])}</span>'
                       for kind in ("new", "changed", "deleted")) + "</div>")
    chips = (f'<div class="chips" role="group" aria-label="{esc(labels["filters"])}">'
             f'<button type="button" class="chip" aria-pressed="true" data-f="all">{esc(labels["all"])}<span class="n">{touched}</span></button>'
             + "".join(f'<button type="button" class="chip" aria-pressed="false" data-f="{kind}">{esc(labels[kind].capitalize())}'
                       f'<span class="n">{totals[kind]}</span></button>' for kind in ("new", "changed", "deleted") if totals[kind])
             + "</div>")
    runnable = [new for status, _, new in files if status != "D"]
    commands = fragment if fragment.strip() else (
        f'<pre class="plain"><code>{esc(run_command(repo, runnable))}</code></pre>' if runnable else "")
    run = f'<h2>{esc(labels["run"])}</h2>{commands}' if commands else ""
    return f'<div class="spec-tab">{strip}{chips}{"".join(blocks)}{run}</div>', touched
