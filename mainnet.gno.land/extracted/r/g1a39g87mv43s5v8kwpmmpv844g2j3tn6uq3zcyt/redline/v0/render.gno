package redline

import (
	"chain/markdown"
	"strconv"
	"strings"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/chunk"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/policy"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	realmPath = "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"
	realmURL  = "/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"

	repoGraphRows = 16 // commits drawn on the repo page
	fullGraphRows = 60 // commits drawn on {repo}/-/graph

	// flags shared by every gnokey example; 100M gas covers every tx
	// measured in docs/design.md §5 (the largest, OpenMR, used 38.4M) and
	// the fee is 100M gas at onyx's 1 ugnot per 1000 gas. $CHAINID and
	// $REMOTE are shell variables, set as the gnokeyEnv line says.
	gnokeyTail = " -gas-fee 100000ugnot -gas-wanted 100000000 -broadcast -chainid $CHAINID -remote $REMOTE YOURKEY"
	gnokeyEnv  = "# gnodev: CHAINID=dev REMOTE=127.0.0.1:26657 · onyx: CHAINID=onyx-1 REMOTE=https://rpc.onyx.testnets.gno.land:443\n"
)

// Render routes. A repo id is "<namespace>/<name>" where the namespace is
// the creator's address (users) or package path (realms), so ids contain
// "/"; "/-/" separates the id from the page (as on GitLab):
//
//	""                                  help + repo list
//	"{namespace}"                       repos of one creator
//	"{repo}"                            graph, branches, files, signatures, forms
//	"{repo}/-/graph"                    commit graph (60 newest commits)
//	"{repo}/-/blob/{ref}/{path}"        file at ref + patch form
//	"{repo}/-/log[/{ref}]"              first-parent history
//	"{repo}/-/commit/{id}"              commit + diff vs its first parent
//	"{repo}/-/diff/{a}..{b}/{path}"     redline between two refs
//	"{repo}/-/blame/{ref}/{path}"       per-line origin commit and author
//	"{repo}/-/mrs"                      merge requests + open form
//	"{repo}/-/mr/{n}"                   merge request !n: policy, reviews, conflicts, forms
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome("")
	}
	id, page := path, ""
	if i := strings.Index(path, "/-/"); i >= 0 {
		id, page = path[:i], path[i+3:]
	}
	r, ok := repos[id]
	if !ok {
		if page == "" && hasNamespace(id) {
			return renderHome(id)
		}
		return crumbs(nil) + "# Not found\n\nNo repo " + sanitize.InlineCode(id) + ". [All repos](" + realmURL + ")\n"
	}
	if page == "" {
		return renderRepo(r)
	}
	parts := strings.Split(page, "/")
	rest := parts[1:]
	switch parts[0] {
	case "graph":
		return renderGraph(r)
	case "blob":
		if ref, p, ok := r.splitRef(rest); ok {
			return renderBlob(r, ref, p)
		}
	case "log":
		ref := MainBranch
		if len(rest) >= 1 {
			ref = strings.Join(rest, "/")
		}
		return renderLog(r, ref)
	case "commit":
		if len(rest) == 1 {
			return renderCommit(r, rest[0])
		}
	case "diff":
		if len(rest) >= 2 {
			ab := strings.SplitN(rest[0], "..", 2)
			if len(ab) == 2 {
				return renderDiff(r, ab[0], ab[1], strings.Join(rest[1:], "/"))
			}
		}
	case "blame":
		if ref, p, ok := r.splitRef(rest); ok {
			return renderBlame(r, ref, p)
		}
	case "mrs":
		return renderMRs(r)
	case "mr":
		if len(rest) == 1 {
			if n, err := strconv.Atoi(rest[0]); err == nil {
				if m, ok := r.mr(n); ok {
					return renderMR(r, m)
				}
			}
		}
	}
	return crumbs(r) + "# Not found\n\nUnknown route " + sanitize.InlineCode(path) + ".\n"
}

// splitRef splits "ref.../path..." where the ref may itself contain "/"
// (branch "alice/fees"): the longest leading run naming a branch wins,
// else the first segment is the ref.
func (r *Repo) splitRef(rest []string) (string, string, bool) {
	if len(rest) < 2 {
		return "", "", false
	}
	for k := len(rest) - 1; k >= 2; k-- {
		if _, ok := r.refs[strings.Join(rest[:k], "/")]; ok {
			return strings.Join(rest[:k], "/"), strings.Join(rest[k:], "/"), true
		}
	}
	return rest[0], strings.Join(rest[1:], "/"), true
}

// ---------------------------------------------------------------------------
// small helpers

func link(text, p string) string {
	return "[" + text + "](" + realmURL + ":" + p + ")"
}

func itoa(n int) string { return strconv.Itoa(n) }

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// crumbs is the breadcrumb line at the top of every page:
// Redline / g1jg8m…sqf5 / charter / tail...
func crumbs(r *Repo, tail ...string) string {
	s := "[Redline](" + realmURL + ")"
	if r != nil {
		s += " / " + link(shortNS(r.Namespace), r.Namespace) + " / " + link(r.Name, r.ID)
	}
	for _, t := range tail {
		s += " / " + t
	}
	return s + "\n\n"
}

// shortNS shortens an address namespace to g1jg8m…sqf5; package paths
// are kept whole.
func shortNS(ns string) string {
	if strings.HasPrefix(ns, "g1") && len(ns) == 40 {
		return shortAddr(ns)
	}
	return ns
}

func shortAddr(a string) string {
	if len(a) < 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func commitLink(r *Repo, raw string) string {
	if raw == "" {
		return "(none)"
	}
	return link(short(hexID(raw)), r.ID+"/-/commit/"+hexID(raw))
}

func hasNamespace(ns string) bool {
	for _, id := range repoOrder {
		if repos[id].Namespace == ns {
			return true
		}
	}
	return false
}

// form renders a <gno-form> calling fn; fields are "name=value" (readonly),
// "name~placeholder" (editable, empty) or "name?value" (editable, prefilled).
func form(fn string, fields ...string) string {
	var sb strings.Builder
	sb.WriteString("<gno-form exec=\"" + fn + "\">\n")
	for _, f := range fields {
		if i := strings.IndexAny(f, "=~?"); i > 0 {
			name, val := f[:i], attr(f[i+1:])
			switch f[i] {
			case '=':
				sb.WriteString("<gno-input name=\"" + name + "\" value=\"" + val + "\" readonly=\"true\" />\n")
			case '~':
				sb.WriteString("<gno-input name=\"" + name + "\" placeholder=\"" + val + "\" />\n")
			default:
				sb.WriteString("<gno-input name=\"" + name + "\" value=\"" + val + "\" />\n")
			}
		}
	}
	sb.WriteString("</gno-form>\n")
	return sb.String()
}

// gnokey returns a gnokey command line calling fn with args (each in
// double quotes; callers pass ids, numbers and placeholders only).
func gnokey(fn string, args ...string) string {
	s := "gnokey maketx call -pkgpath " + realmPath + " -func " + fn
	for _, a := range args {
		s += " -args \"" + a + "\""
	}
	return s + gnokeyTail
}

// formLink links gnoweb's generated form (and command) for fn.
func formLink(fn string) string { return "[form](" + realmURL + "$help&func=" + fn + ")" }

// codeBlock fences stored document text. It is sanitize.LanguageCodeBlock
// minus two interpreted passes that cost ~12,000 gas per byte (150M gas for
// the 12 KB demo charter): folding NEL/U+2028/U+2029 to "\n" and NUL to
// U+FFFD. Inside a fence those separators are not line endings, and
// CommonMark itself replaces NUL, so what keeps the text inside the block
// is the native fence (one backtick longer than any run in the text);
// bidi controls are still stripped natively.
func codeBlock(lang, content string) string {
	content = markdown.StripBidiAndZeroWidth(markdown.NormalizeBreaks(content))
	fence := markdown.CodeFence(content, 3)
	return fence + lang + "\n" + content + "\n" + fence + "\n"
}

// inline escapes one line of document text (stored lines contain no line
// break) for inline markdown outside a table, with native passes only
// (EscapeInline also maps NUL). Table cells would also need '|' escaped,
// and finding it is an interpreted byte loop: ~4,300 gas per byte, 55M gas
// for the 12.6 KB demo charter. So per-line document text never goes into
// a table: blame lines sit in a code fence, the word redline is a list.
func inline(s string) string {
	return markdown.EscapeInline(markdown.StripBidiAndZeroWidth(s))
}

// attr escapes a value for an HTML attribute of a gnoweb form tag. Values
// without & < > " ' or a line break are returned as is; others go through
// sanitize.HTMLEscape (html.EscapeString is interpreted).
func attr(s string) string {
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&', '<', '>', '"', '\'', '\n', '\r':
			return sanitize.HTMLEscape(s)
		}
	}
	return markdown.StripBidiAndZeroWidth(s)
}

// checkMark renders a pass/fail cell.
func checkMark(ok bool) string {
	if ok {
		return "✅"
	}
	return "❌"
}

// ---------------------------------------------------------------------------
// home

// renderHome lists every repo (with the help text), or only those of
// namespace ns.
func renderHome(ns string) string {
	var sb strings.Builder
	if ns == "" {
		sb.WriteString("# Redline\n\n")
		sb.WriteString("Versioned documents on gno.land: commit, branch, redline (diff), blame, merge requests with " +
			"three-way merge, and signatures on exact versions. Diff, merge and blame run inside this realm; " +
			"other realms can gate on `HasSignedHead(repo, branch, addr)`.\n\n")
		sb.WriteString("Repo ids are `<creator>/<name>`: the creator's address, or its package path when a realm creates the repo.\n\n")
	} else {
		sb.WriteString(crumbs(nil, sanitize.InlineCode(ns)))
		sb.WriteString("# Repos of " + sanitize.InlineCode(ns) + "\n\n")
	}
	if len(repoOrder) == 0 {
		sb.WriteString("_No repositories yet._ Create one with `CreateRepo(name, policySpec)`.\n\n")
	} else {
		sb.WriteString("| repo | owner | commits | branches | open MRs | signatures | chunks | chunk bytes |\n" +
			"|---|---|---:|---:|---:|---:|---:|---:|\n")
		for _, id := range repoOrder {
			r := repos[id]
			if ns != "" && r.Namespace != ns {
				continue
			}
			sb.WriteString("| " + link(r.ID, r.ID) + " | `" + shortAddr(r.Owner.String()) + "` | " +
				itoa(r.seq) + " | " + itoa(len(r.refs)) + " | " + itoa(r.openMRs()) + " | " + itoa(len(r.sigs)) +
				" | " + itoa(r.nChunks) + " | " + itoa(r.chunkBytes) + " |\n")
		}
		sb.WriteString("\n")
	}
	if ns != "" {
		return sb.String()
	}

	sb.WriteString("## How to use it\n\n")
	sb.WriteString("Every action is a transaction on this realm. The pages below carry forms (gnoweb shows the " +
		"`gnokey` command to sign, or a wallet signs it), or call gnokey directly. Local gnodev: " +
		"`-chainid dev -remote 127.0.0.1:26657`. onyx-1: `-chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443`.\n\n")
	sb.WriteString("| action | function | where |\n|---|---|---|\n")
	help := func(what, sig, where string) {
		sb.WriteString("| " + what + " | `" + sig + "` | " + where + " |\n")
	}
	fl := formLink
	help("create a repo", "CreateRepo(name, policySpec)", "form below · "+fl("CreateRepo"))
	help("edit a line range", "Patch(repo, branch, path, from, to, text, parentHash, msg)", "form on every file page · "+fl("Patch"))
	help("commit a whole file", "Commit(repo, branch, path, content, parentHash, msg)", "`redline push` CLI (any size) · "+fl("Commit"))
	help("branch", "Branch(repo, from, name)", "form on the repo page · "+fl("Branch"))
	help("sign an exact version", "Sign(repo, ref)", "form on the repo page · "+fl("Sign"))
	help("open a merge request", "OpenMR(repo, src, dst, title)", "form on the merge requests page · "+fl("OpenMR"))
	help("review", "Review(repo, mr, approve, note)", "form on the merge request page")
	help("resolve a conflict", "ResolveRegion(repo, mr, path, text)", "form on the merge request page")
	help("resolve with a whole file", "Resolve(repo, mr, path, content)", "gnokey · "+fl("Resolve"))
	help("recompute a stale MR", "Refresh(repo, mr)", "form on the merge request page")
	help("merge", "Merge(repo, mr)", "form on the merge request page")
	sb.WriteString("\nMerge policy specs: `owner` (default), `nofm:2:g1…,g1…,g1…`, `unanimous:g1…,g1…`, " +
		"`timelock:100:<spec>` (blocks), `timelock:3600s:<spec>` (seconds), `allof:<spec>|<spec>`.\n\n")
	sb.WriteString("Read-only queries (no gas): `Head`, `Read`, `Log`, `Diff`, `Blame`, `Signatures`, `Version`, " +
		"`HasSignedHead`, `MRInfo`, `MergeBase` via `gnokey query vm/qeval -data '" + realmPath + ".Head(\"<repo>\",\"main\")'`.\n\n")
	sb.WriteString(codeBlock("", gnokeyEnv+
		"# create a repo with an owner-only merge policy\n"+
		gnokey("CreateRepo", "charter", "")+"\n"+
		"# commit or patch a local file: fetches the head, diffs, picks Patch or Commit (dry run prints the gnokey command)\n"+
		"redline push -repo <creator>/charter -branch main -msg \"amend article 4\" -key YOURKEY CHARTER.md\n"+
		"# replace lines 12..13 of a file on a branch (parentHash = the branch head, shown on the file page)\n"+
		gnokey("Patch", "<creator>/charter", "main", "CHARTER.md", "12", "13", "<new lines>", "<head hash>", "amend 4.2")+"\n"+
		"# sign the current head of main\n"+
		gnokey("Sign", "<creator>/charter", "main")+"\n"+
		"# branch off main, commit to the branch, then ask for a merge into main\n"+
		gnokey("Branch", "<creator>/charter", "main", "yourname/topic")+"\n"+
		gnokey("OpenMR", "<creator>/charter", "yourname/topic", "main", "what it changes")+"\n"))
	sb.WriteString("\n### Create a repo\n\n")
	sb.WriteString(form("CreateRepo", "name~lowercase name, e.g. charter", "policySpec~empty = owner only"))
	return sb.String()
}

func (r *Repo) openMRs() int {
	n := 0
	for _, m := range r.mrs {
		if m.State == MROpen {
			n++
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// repo

func renderRepo(r *Repo) string {
	var sb strings.Builder
	sb.WriteString(crumbs(nil, link(shortNS(r.Namespace), r.Namespace)))
	sb.WriteString("# " + r.Name + "\n\n")
	sb.WriteString("Repo `" + r.ID + "` · owner `" + r.Owner.String() + "`")
	if r.Namespace != r.Owner.String() {
		sb.WriteString(" (realm `" + r.Namespace + "`)")
	}
	sb.WriteString(" · merge policy `" + r.Policy.String() + "`")
	if r.Protected {
		sb.WriteString(" · 🔒 main protected (changes only by merge request; policy frozen)")
	}
	sb.WriteString("\n\n")
	sb.WriteString("**" + itoa(r.seq) + "** commits · **" + itoa(len(r.refs)) +
		"** branches · **" + itoa(r.nChunks) + "** chunks stored (" + itoa(r.chunkBytes) +
		" record bytes) · **" + itoa(len(r.sigs)) + "** signatures · " +
		link(itoa(len(r.mrs))+" merge requests", r.ID+"/-/mrs") + " (" + itoa(r.openMRs()) + " open)\n\n")
	if total := r.refsShared + r.refsNew; total > 0 {
		sb.WriteString("Structural sharing: " + itoa(r.refsShared) + " of " + itoa(total) +
			" chunk references reused an existing chunk (" + itoa(r.refsShared*100/total) + "%).\n\n")
	}
	if img, n := r.graphImage(repoGraphRows); img != "" {
		sb.WriteString(img + "\n\n_Newest " + itoa(n) + " of " + itoa(r.seq) + " commits, all branches. " +
			link("Full graph", r.ID+"/-/graph") + " · " + link("history of main", r.ID+"/-/log") + "._\n\n")
	}

	sb.WriteString("## Branches\n\n| branch | head | message | creator | |\n|---|---|---|---|---|\n")
	mainPath := ""
	if mb, ok := r.branch(MainBranch); ok && mb.Head != "" {
		if h := r.loadCommit(mb.Head); len(h.Files) > 0 {
			mainPath = h.Files[0].Path
		}
	}
	for _, name := range sortedKeys(r.refs) {
		b, _ := r.branch(name)
		head, msg, acts := "(empty)", "", ""
		if b.Head != "" {
			c := r.loadCommit(b.Head)
			head = commitLink(r, c.ID)
			msg = sanitize.TableCell(c.Msg)
			acts = link("log", r.ID+"/-/log/"+name)
			if len(c.Files) > 0 {
				acts += " · " + link("files", r.ID+"/-/blob/"+name+"/"+c.Files[0].Path)
			}
			if name != MainBranch && mainPath != "" {
				acts += " · " + link("diff vs main", r.ID+"/-/diff/main.."+short(hexID(c.ID))+"/"+mainPath)
			}
		}
		sb.WriteString("| " + link(b.Name, r.ID+"/-/log/"+b.Name) + " | " + head + " | " + msg +
			" | `" + shortAddr(b.Creator.String()) + "` | " + acts + " |\n")
	}

	var head *commit
	if mb, ok := r.branch(MainBranch); ok && mb.Head != "" {
		head = r.loadCommit(mb.Head)
		sb.WriteString("\n## Files on main\n\n| path | lines | bytes | chunks | |\n|---|---:|---:|---:|---|\n")
		for _, f := range head.Files {
			sb.WriteString("| " + link(sanitize.InlineText(f.Path), r.ID+"/-/blob/main/"+f.Path) + " | " + itoa(f.Lines) + " | " +
				itoa(f.Bytes) + " | " + itoa(len(r.manifest(f))/chunk.EntrySize) + " | " +
				link("blame", r.ID+"/-/blame/main/"+f.Path) + " · " + link("history", r.ID+"/-/log/main") + " |\n")
		}
	}
	sb.WriteString(r.signaturesSection(head, mainPath))

	sb.WriteString("\n## Act\n\n")
	sb.WriteString("**Sign** the current head of a branch (signing again replaces your earlier signature):\n\n")
	sb.WriteString(form("Sign", "repo="+r.ID, "ref?"+MainBranch))
	sb.WriteString("\n**Branch** (anyone; the creator may commit to it, then open a merge request):\n\n")
	sb.WriteString(form("Branch", "repo="+r.ID, "from?"+MainBranch, "name~e.g. yourname/topic"))
	sb.WriteString("\nLarge edits: `redline push -repo " + r.ID + " -branch <branch> -msg \"...\" FILE` " +
		"(prints or broadcasts the Commit or Patch tx).\n")
	sb.WriteString("\nThe same with gnokey (gnoweb forms: " + formLink("Sign") + " · " + formLink("Branch") + "):\n\n")
	sb.WriteString(codeBlock("", gnokeyEnv+
		gnokey("Sign", r.ID, MainBranch)+"\n"+
		gnokey("Branch", r.ID, MainBranch, "yourname/topic")+"\n"))
	return sb.String()
}

// signaturesSection lists every signature with the version of main it
// covers; stale ones link to the redline from the signed version to head.
func (r *Repo) signaturesSection(head *commit, path string) string {
	if len(r.sigs) == 0 {
		return "\n## Signatures\n\n_Nobody has signed yet._\n"
	}
	versions := r.firstParentVersions(MainBranch)
	var sb strings.Builder
	sb.WriteString("\n## Signatures\n\n| signer | signed | version of main | status | height |\n|---|---|---|---|---:|\n")
	for _, k := range sortedKeys(r.sigs) {
		s, _ := r.signature(address(k))
		who := "`" + shortAddr(k) + "`"
		if s.PkgPath != "" {
			who += " (realm `" + s.PkgPath + "`)"
		}
		ver, status := "not on main", "—"
		if v, ok := versions[s.Commit]; ok {
			ver = "v" + itoa(v)
		}
		if head != nil {
			switch {
			case s.Commit == head.ID:
				status = "✅ signed the head"
			case path != "":
				status = "⚠️ stale: " + link("redline since signed", r.ID+"/-/diff/"+short(hexID(s.Commit))+"..main/"+path)
			default:
				status = "⚠️ stale"
			}
		}
		sb.WriteString("| " + who + " | " + commitLink(r, s.Commit) + " | " + ver + " | " + status + " | " + i64(s.Height) + " |\n")
	}
	return sb.String()
}

// firstParentVersions maps each commit on the first-parent history of
// branch to its version number (1 = root).
func (r *Repo) firstParentVersions(branch string) map[string]int {
	out := map[string]int{}
	b, ok := r.branch(branch)
	if !ok || b.Head == "" {
		return out
	}
	var ids []string
	c := r.loadCommit(b.Head)
	for {
		ids = append(ids, c.ID)
		if len(c.Parents) == 0 {
			break
		}
		c = r.loadCommit(c.Parents[0])
	}
	for i, id := range ids {
		out[id] = len(ids) - i
	}
	return out
}

func renderGraph(r *Repo) string {
	var sb strings.Builder
	sb.WriteString(crumbs(r, "graph"))
	sb.WriteString("# " + r.Name + " commit graph\n\n")
	img, n := r.graphImage(fullGraphRows)
	if img == "" {
		return sb.String() + "_No commits yet._\n"
	}
	sb.WriteString(img + "\n\n_Newest " + itoa(n) + " of " + itoa(r.seq) + " commits, one row per commit, newest first. " +
		"Big dots are merge commits; bold labels are branch heads._\n")
	return sb.String()
}

// ---------------------------------------------------------------------------
// files and history

func renderBlob(r *Repo, ref, p string) string {
	c := r.resolve(ref)
	f, ok := c.file(p)
	if !ok {
		return crumbs(r) + "# Not found\n\nNo file " + sanitize.InlineCode(p) + " at " + sanitize.InlineCode(ref) + ".\n"
	}
	es := chunk.Entries(r.manifest(f))
	id := hexID(c.ID)
	var sb strings.Builder
	sb.WriteString(crumbs(r, link(ref, r.ID+"/-/log/"+ref), sanitize.InlineText(p)))
	sb.WriteString("# " + r.Name + " / " + sanitize.InlineText(p) + "\n\n")
	sb.WriteString("At " + sanitize.InlineCode(ref) + " = " + link(short(id), r.ID+"/-/commit/"+id) +
		" · " + itoa(f.Lines) + " lines · " + itoa(f.Bytes) + " bytes · " + itoa(len(es)) +
		" chunks · " + link("blame", r.ID+"/-/blame/"+ref+"/"+p) + " · " + link("history", r.ID+"/-/log/"+ref))
	if len(c.Parents) > 0 {
		sb.WriteString(" · " + link("last change", r.ID+"/-/commit/"+id))
	}
	sb.WriteString("\n\n")
	sb.WriteString(codeBlock("", r.textOf(es)))
	sb.WriteString("\n")
	if _, isBranch := r.branch(ref); isBranch {
		sb.WriteString("## Patch lines\n\nReplace lines `from`..`to` (1-based, inclusive; `to = from-1` inserts; empty text deletes). " +
			"Only the repo owner or the branch creator can commit directly; others branch and open a merge request. " +
			"The form shows 10 rows; for longer edits use `redline push -repo " + r.ID + " -branch " + ref +
			" -path " + p + " FILE`.\n\n")
		sb.WriteString("<gno-form exec=\"Patch\">\n")
		sb.WriteString("<gno-input name=\"repo\" value=\"" + r.ID + "\" readonly=\"true\" />\n")
		sb.WriteString("<gno-input name=\"branch\" value=\"" + ref + "\" readonly=\"true\" />\n")
		sb.WriteString("<gno-input name=\"path\" value=\"" + p + "\" readonly=\"true\" />\n")
		sb.WriteString("<gno-input name=\"from\" type=\"number\" placeholder=\"from line\" />\n")
		sb.WriteString("<gno-input name=\"to\" type=\"number\" placeholder=\"to line\" />\n")
		sb.WriteString("<gno-textarea name=\"text\" rows=\"8\" placeholder=\"replacement lines\" />\n")
		sb.WriteString("<gno-input name=\"parentHash\" value=\"" + id + "\" readonly=\"true\" />\n")
		sb.WriteString("<gno-input name=\"msg\" placeholder=\"commit message\" />\n")
		sb.WriteString("</gno-form>\n")
		sb.WriteString("\nThe same with gnokey (gnoweb form: " + formLink("Patch") + "). The `-args` after the path are " +
			"from, to, the new lines, parentHash (this head) and the message:\n\n")
		sb.WriteString(codeBlock("", gnokeyEnv+
			gnokey("Patch", r.ID, ref, p, "<from>", "<to>", "<new lines>", id, "<message>")+"\n"))
	}
	return sb.String()
}

func renderLog(r *Repo, ref string) string {
	var sb strings.Builder
	sb.WriteString(crumbs(r, "history of "+sanitize.InlineCode(ref)))
	sb.WriteString("# " + r.Name + " history: " + sanitize.InlineCode(ref) + "\n\n")
	sb.WriteString("First-parent history, newest first. " + link("Graph of all branches", r.ID+"/-/graph") + ".\n\n")
	sb.WriteString("| seq | commit | message | author | lines | new chunks | shared | new bytes | height |\n")
	sb.WriteString("|---:|---|---|---|---|---:|---:|---:|---:|\n")
	c := r.resolve(ref)
	for i := 0; i < 50; i++ {
		id := hexID(c.ID)
		msg := sanitize.TableCell(c.Msg)
		if c.MR > 0 {
			msg += " (" + link("!"+itoa(c.MR), r.ID+"/-/mr/"+itoa(c.MR)) + ")"
		}
		sb.WriteString("| " + itoa(c.Seq) + " | " + link(short(id), r.ID+"/-/commit/"+id) + " | " +
			msg + " | `" + shortAddr(c.Author.String()) + "` | +" + itoa(c.Ins) + " −" + itoa(c.Del) + " | " + itoa(c.NewChunks) +
			" | " + itoa(c.Shared) + " | " + itoa(c.NewBytes) + " | " + i64(c.Height) + " |\n")
		if len(c.Parents) == 0 {
			break
		}
		c = r.loadCommit(c.Parents[0])
	}
	return sb.String()
}

func renderCommit(r *Repo, ref string) string {
	c := r.resolve(ref)
	id := hexID(c.ID)
	var sb strings.Builder
	sb.WriteString(crumbs(r, link("history", r.ID+"/-/log"), short(id)))
	sb.WriteString("# Commit " + short(id) + "\n\n")
	sb.WriteString("> " + sanitize.InlineText(c.Msg) + "\n\n")
	sb.WriteString("- id: `" + id + "`\n- seq: " + itoa(c.Seq) + " · height: " + i64(c.Height) + "\n")
	sb.WriteString("- author: `" + c.Author.String() + "`")
	if c.AuthorPkg != "" {
		sb.WriteString(" (realm `" + c.AuthorPkg + "`)")
	}
	sb.WriteString("\n- changed: " + sanitize.InlineCode(c.Path) + " · +" + itoa(c.Ins) + " −" + itoa(c.Del) + " lines\n")
	sb.WriteString("- storage: " + itoa(c.NewChunks) + " new chunks (" + itoa(c.NewBytes) + " record bytes), " +
		itoa(c.Shared) + " chunks shared with earlier versions\n")
	if c.MR > 0 {
		sb.WriteString("- merges " + link("!"+itoa(c.MR), r.ID+"/-/mr/"+itoa(c.MR)) + "\n")
	}
	if len(c.Files) > 0 {
		sb.WriteString("- files at this commit:")
		for _, f := range c.Files {
			sb.WriteString(" " + link(sanitize.InlineText(f.Path), r.ID+"/-/blob/"+id+"/"+f.Path) + " (" +
				link("blame", r.ID+"/-/blame/"+id+"/"+f.Path) + ")")
		}
		sb.WriteString("\n")
	}
	if len(c.Parents) == 0 {
		sb.WriteString("- root commit\n")
		return sb.String()
	}
	p := r.loadCommit(c.Parents[0])
	sb.WriteString("- parent: " + link(short(hexID(p.ID)), r.ID+"/-/commit/"+hexID(p.ID)))
	if len(c.Parents) > 1 {
		q := r.loadCommit(c.Parents[1])
		sb.WriteString(", " + link(short(hexID(q.ID)), r.ID+"/-/commit/"+hexID(q.ID)))
	}
	sb.WriteString("\n\n")
	for _, f := range c.Files {
		if pf, ok := p.file(f.Path); ok && pf.Hash == f.Hash {
			continue
		}
		if len(c.Parents) > 1 || c.Path == "" {
			sb.WriteString("### " + sanitize.InlineText(f.Path) + "\n\n")
		}
		sb.WriteString(renderDiffBody(r, p, c, f.Path))
	}
	return sb.String()
}

func renderDiff(r *Repo, a, b, p string) string {
	ca, cb := r.resolve(a), r.resolve(b)
	ia, ib := hexID(ca.ID), hexID(cb.ID)
	var sb strings.Builder
	sb.WriteString(crumbs(r, "redline "+sanitize.InlineText(p)))
	sb.WriteString("# Redline " + sanitize.InlineText(p) + "\n\n")
	sb.WriteString(sanitize.InlineCode(a) + " = " + link(short(ia), r.ID+"/-/commit/"+ia) + " → " +
		sanitize.InlineCode(b) + " = " + link(short(ib), r.ID+"/-/commit/"+ib) + " · files: " +
		link("old", r.ID+"/-/blob/"+ia+"/"+p) + ", " + link("new", r.ID+"/-/blob/"+ib+"/"+p) + " · " +
		link("swap", r.ID+"/-/diff/"+short(ib)+".."+short(ia)+"/"+p) + "\n\n")
	sb.WriteString(renderDiffBody(r, ca, cb, p))
	return sb.String()
}

// renderDiffBody prints the stats line, the unified diff (```diff fence,
// colored by gnoweb) and the word-level redline table.
func renderDiffBody(r *Repo, a, b *commit, p string) string {
	ea, _ := r.entries(a, p)
	eb, _ := r.entries(b, p)
	hs, ins, del := r.diffEntries(ea, eb)
	out := "**+" + itoa(ins) + " −" + itoa(del) + "** lines in " + itoa(len(hs)) + " hunks (" +
		itoa(chunk.CountLines(ea)) + " → " + itoa(chunk.CountLines(eb)) + " lines)\n\n"
	if len(hs) == 0 {
		return out + "_No differences._\n"
	}
	out += codeBlock("diff", diff.Unified(hs))
	if t := redlineList(hs); t != "" {
		out += "\n" + t
	}
	return out
}

// renderBlame shows, per line, the commit that last changed it and its
// author. Consecutive lines from the same commit form one run; only the
// first line of a run repeats the commit. An authors table sums lines per
// commit.
func renderBlame(r *Repo, ref, p string) string {
	c := r.resolve(ref)
	es, ok := r.entries(c, p)
	if !ok {
		return crumbs(r) + "# Not found\n\nNo file " + sanitize.InlineCode(p) + ".\n"
	}
	lines := r.linesOf(es)
	type origin struct {
		id, author, msg string
		lines           int
	}
	origins := map[uint32]*origin{}
	var order []uint32
	for _, l := range lines {
		o, ok := origins[l.Origin]
		if !ok {
			o = &origin{}
			if raw := r.idAtSeq(int(l.Origin)); raw != "" {
				oc := r.loadCommit(raw)
				o.id, o.author, o.msg = raw, oc.Author.String(), oc.Msg
			}
			origins[l.Origin] = o
			order = append(order, l.Origin)
		}
		o.lines++
	}
	var sb strings.Builder
	sb.WriteString(crumbs(r, link(ref, r.ID+"/-/log/"+ref), link(sanitize.InlineText(p), r.ID+"/-/blob/"+ref+"/"+p), "blame"))
	sb.WriteString("# Blame " + sanitize.InlineText(p) + " at " + sanitize.InlineCode(ref) + "\n\n")
	sb.WriteString(itoa(len(lines)) + " lines from " + itoa(len(order)) + " commits. Each line keeps the commit that " +
		"introduced it (stored per chunk in the realm, no history walk).\n\n")
	sb.WriteString("| commit | author | lines | message |\n|---|---|---:|---|\n")
	for _, s := range order {
		o := origins[s]
		sb.WriteString("| " + commitLink(r, o.id) + " | `" + shortAddr(o.author) + "` | " + itoa(o.lines) + " | " +
			sanitize.TableCell(clip(o.msg, 60)) + " |\n")
	}
	// per-line view in a code fence: document text needs no escaping there
	// (see inline). Columns: line, commit, author, text.
	w := len(itoa(len(lines)))
	blank := "                     " // width of "c0ffee12  g1abcd…wxyz"
	var body strings.Builder
	prev := uint32(0)
	for i, l := range lines {
		n := itoa(i + 1)
		for k := len(n); k < w; k++ {
			body.WriteString(" ")
		}
		body.WriteString(n + "  ")
		if i == 0 || l.Origin != prev {
			o := origins[l.Origin]
			if o.id != "" {
				body.WriteString(short(hexID(o.id)) + "  " + shortAddr(o.author))
			} else {
				body.WriteString("????????  ???????????")
			}
		} else {
			body.WriteString(blank)
		}
		prev = l.Origin
		body.WriteString("  " + l.Text + "\n")
	}
	sb.WriteString("\n" + codeBlock("", body.String()))
	return sb.String()
}

// sortedKeys returns map keys in byte order (insertion sort: maps here
// hold a handful of branches or signers).
func sortedKeys(m map[string]string) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		i := len(out)
		out = append(out, k)
		for i > 0 && out[i-1] > k {
			out[i] = out[i-1]
			i--
		}
		out[i] = k
	}
	return out
}

// ---------------------------------------------------------------------------
// merge requests

// mrChecks evaluates whether the owner could merge m now: conflicts,
// freshness, then every rule of the policy (policy.Explain).
func (r *Repo) mrChecks(m *MR) []policy.Check {
	stale := r.staleReason(m)
	cs := []policy.Check{
		{Rule: "no unresolved conflicts", OK: m.Conflicts == 0, Detail: itoa(m.Conflicts) + " unresolved conflicts"},
		{Rule: "merge computed on the current branch heads", OK: stale == "", Detail: "up to date"},
	}
	if stale != "" {
		cs[1].Detail = stale + "; call Refresh"
	}
	return append(cs, policy.Explain(r.Policy, r.view(m, r.Owner))...)
}

func firstFailure(cs []policy.Check) (bool, string) {
	for _, c := range cs {
		if !c.OK {
			return false, c.Detail
		}
	}
	return true, "ready"
}

func renderMRs(r *Repo) string {
	var sb strings.Builder
	sb.WriteString(crumbs(r, "merge requests"))
	sb.WriteString("# " + r.Name + " merge requests\n\nMerge policy `" + r.Policy.String() + "`. A merge request runs diff3 once " +
		"when opened and caches the result; pages only read the cache.\n\n")
	if len(r.mrs) == 0 {
		sb.WriteString("_None yet._\n\n")
	} else {
		sb.WriteString("| # | title | branches | state | lines | conflicts | reviews | mergeable now |\n|---:|---|---|---|---|---:|---|---|\n")
		for i := len(r.mrs) - 1; i >= 0; i-- {
			m := r.mrs[i]
			ok, no := 0, 0
			for _, rv := range m.reviewList() {
				if rv.Approve {
					ok++
				} else {
					no++
				}
			}
			state, verdict := m.State, "—"
			if m.State == MROpen {
				if r.staleReason(m) != "" {
					state = "open (stale)"
				}
				can, why := firstFailure(r.mrChecks(m))
				verdict = "no: " + sanitize.TableCell(why)
				if can {
					verdict = "**yes**"
				}
			}
			sb.WriteString("| " + link("!"+itoa(m.ID), r.ID+"/-/mr/"+itoa(m.ID)) + " | " + sanitize.TableCell(m.Title) +
				" | `" + m.Src + "` → `" + m.Dst + "` | " + state + " | +" + itoa(m.Ins) + " −" + itoa(m.Del) +
				" | " + itoa(m.Conflicts) + " | " + itoa(ok) + " approve, " + itoa(no) + " changes | " + verdict + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## Open a merge request\n\nAnyone may open one from a branch with commits that the target lacks.\n\n")
	sb.WriteString(form("OpenMR", "repo="+r.ID, "src~source branch, e.g. yourname/topic", "dst?"+MainBranch, "title~what it changes"))
	sb.WriteString("\nThe same with gnokey (gnoweb form: " + formLink("OpenMR") + "):\n\n")
	sb.WriteString(codeBlock("", gnokeyEnv+gnokey("OpenMR", r.ID, "yourname/topic", MainBranch, "what it changes")+"\n"))
	return sb.String()
}

// renderMR shows the cached merge result; it runs no diff or merge.
func renderMR(r *Repo, m *MR) string {
	id := itoa(m.ID)
	var sb strings.Builder
	sb.WriteString(crumbs(r, link("merge requests", r.ID+"/-/mrs"), "!"+id))
	sb.WriteString("# !" + id + " " + sanitize.InlineText(m.Title) + "\n\n")
	sb.WriteString("`" + m.Src + "` → `" + m.Dst + "` · **" + m.State + "** · opened by `" +
		m.Author.String() + "` at height " + i64(m.OpenedAt) + "\n\n")
	sb.WriteString("- base " + commitLink(r, m.Base) + " · source head " + commitLink(r, m.SrcHead) +
		" · target head " + commitLink(r, m.DstHead) + " (merge computed at height " + i64(m.ComputedAt) + ")\n")
	sb.WriteString("- **+" + itoa(m.Ins) + " −" + itoa(m.Del) + "** lines vs `" + m.Dst + "` · **" + itoa(m.Conflicts) +
		"** unresolved conflicts\n")
	if m.Base != "" && m.SrcHead != "" {
		for _, f := range m.fileList() {
			sb.WriteString("- redline of the source branch for " + sanitize.InlineCode(f.Path) + ": " +
				link("base → source", r.ID+"/-/diff/"+short(hexID(m.Base))+".."+short(hexID(m.SrcHead))+"/"+f.Path) + "\n")
		}
	}
	var checks []policy.Check
	switch m.State {
	case MRMerged:
		sb.WriteString("- merged as " + commitLink(r, m.MergedAs) + "\n")
	case MRClosed:
		sb.WriteString("- closed by `" + m.ClosedBy.String() + "`\n")
	default:
		if why := r.staleReason(m); why != "" {
			sb.WriteString("- **stale**: " + why + ". Call `Refresh` to recompute the merge.\n")
		}
		checks = r.mrChecks(m)
		ok, why := firstFailure(checks)
		verdict := "no"
		if ok {
			verdict, why = "yes", "all checks pass"
		}
		sb.WriteString("- policy `" + r.Policy.String() + "`: can the owner merge now? **" + verdict + "** (" +
			sanitize.InlineText(why) + ")\n")
	}

	if len(checks) > 0 {
		sb.WriteString("\n## Merge checks\n\n| | rule | state |\n|---|---|---|\n")
		for _, c := range checks {
			sb.WriteString("| " + checkMark(c.OK) + " | " + sanitize.TableCell(c.Rule) + " | " + sanitize.TableCell(c.Detail) + " |\n")
		}
	}

	sb.WriteString("\n## Reviews\n\n")
	sb.WriteString(r.reviewTable(m))

	sb.WriteString("\n## Files\n\n| path | result | lines | +/− vs " + m.Dst + " | conflicts |\n|---|---|---:|---|---:|\n")
	fs := m.fileList()
	for _, f := range fs {
		sb.WriteString("| " + sanitize.TableCell(f.Path) + " | " + statusNames[f.Status] + " | " + itoa(f.Lines) +
			" | +" + itoa(f.Ins) + " −" + itoa(f.Del) + " | " + itoa(f.Conflicts) + " |\n")
	}
	regions := map[string][]string{}
	for _, f := range fs {
		if f.Status == fsTheirs {
			continue
		}
		mid := r.region(m, f)
		regions[f.Path] = mid
		n := len(mid)
		sb.WriteString("\n### " + sanitize.InlineText(f.Path) + ": " + statusNames[f.Status] + ", lines " +
			itoa(f.MidStart+1) + "–" + itoa(f.MidStart+n) + "\n\n")
		if f.Status == fsConflict {
			sb.WriteString("`ours` is `" + m.Dst + "`, `theirs` is `" + m.Src + "`, `base` is the merge base. " +
				"Conflict lines: " + conflictLines(mid, f.MidStart) + ".\n\n")
		}
		if n == 0 {
			sb.WriteString("_The region is empty (lines removed)._\n")
			continue
		}
		sb.WriteString(codeBlock("", strings.Join(mid, "\n")))
	}

	if m.State != MROpen {
		return sb.String()
	}
	sb.WriteString("\n## Act\n\n")
	if r.staleReason(m) != "" {
		sb.WriteString("**Refresh** (anyone): recompute the merge on the current heads. New source commits clear the reviews.\n\n")
		sb.WriteString(form("Refresh", "repo="+r.ID, "mr="+id))
		sb.WriteString("\n")
	}
	for _, f := range fs {
		if f.Status != fsConflict {
			continue
		}
		mid := regions[f.Path]
		sb.WriteString("**Resolve " + sanitize.InlineText(f.Path) + "** (MR author or repo owner): edit lines " +
			itoa(f.MidStart+1) + "–" + itoa(f.MidStart+len(mid)) + " below, keep one side or write a compromise, and delete the " +
			"four marker lines. The rest of the file comes from `" + m.Dst + "`. Resolving clears the reviews.\n\n")
		vals := make([]string, len(mid))
		for i, l := range mid {
			vals[i] = attr(l)
		}
		rows := len(mid)
		if rows > 10 {
			rows = 10
		}
		sb.WriteString("<gno-form exec=\"ResolveRegion\">\n<gno-input name=\"repo\" value=\"" + r.ID + "\" readonly=\"true\" />\n" +
			"<gno-input name=\"mr\" value=\"" + id + "\" readonly=\"true\" />\n" +
			"<gno-input name=\"path\" value=\"" + attr(f.Path) + "\" readonly=\"true\" />\n" +
			"<gno-textarea name=\"text\" rows=\"" + itoa(rows) + "\" value=\"" + strings.Join(vals, "\\n") + "\" />\n</gno-form>\n\n")
	}
	sb.WriteString("**Review** (reviewers under the policy, not the author): `approve` = `true` approves, `false` requests changes.\n\n")
	sb.WriteString(form("Review", "repo="+r.ID, "mr="+id, "approve?true", "note~optional note"))
	sb.WriteString("\n**Merge** (when every check above passes):\n\n")
	sb.WriteString(form("Merge", "repo="+r.ID, "mr="+id))
	sb.WriteString("\nThe same with gnokey:\n\n")
	cmds := gnokey("Review", r.ID, id, "true", "looks right") + "\n"
	for _, f := range fs {
		if f.Status == fsConflict {
			cmds += "# region only (text from a file), or the whole file with -func Resolve\n" +
				gnokey("ResolveRegion", r.ID, id, f.Path, "$(cat region.txt)") + "\n"
		}
	}
	cmds += gnokey("Merge", r.ID, id) + "\n"
	sb.WriteString(codeBlock("", cmds))
	return sb.String()
}

// reviewTable lists every reviewer under the policy with their verdict
// (or "pending"), then any other recorded review.
func (r *Repo) reviewTable(m *MR) string {
	rvs := m.reviewList()
	byWho := map[address]review{}
	for _, rv := range rvs {
		byWho[rv.Reviewer] = rv
	}
	var sb strings.Builder
	sb.WriteString("| reviewer | verdict | height | note |\n|---|---|---:|---|\n")
	row := func(a address) {
		who := "`" + a.String() + "`"
		if a == r.Owner {
			who += " (owner)"
		}
		if a == m.Author {
			who += " (author, cannot review)"
		}
		rv, ok := byWho[a]
		switch {
		case !ok:
			sb.WriteString("| " + who + " | ⏳ pending | | |\n")
		case rv.Approve:
			sb.WriteString("| " + who + " | ✅ approved | " + i64(rv.Height) + " | " + sanitize.TableCell(rv.Note) + " |\n")
		default:
			sb.WriteString("| " + who + " | ❌ requested changes | " + i64(rv.Height) + " | " + sanitize.TableCell(rv.Note) + " |\n")
		}
		delete(byWho, a)
	}
	for _, a := range policy.Reviewers(r.Policy) {
		row(a)
	}
	for _, rv := range rvs {
		if _, left := byWho[rv.Reviewer]; left {
			row(rv.Reviewer)
		}
	}
	if len(rvs) == 0 {
		sb.WriteString("\n_No reviews yet._ New source commits and resolutions clear earlier reviews.\n")
	}
	return sb.String()
}

// conflictLines lists the file line ranges of the conflict blocks in a
// merged region that starts at 0-based line start, e.g. "30–36".
func conflictLines(mid []string, start int) string {
	var out []string
	open := -1
	for i, l := range mid {
		switch {
		case strings.HasPrefix(l, "<<<<<<<"):
			open = i
		case strings.HasPrefix(l, ">>>>>>>") && open >= 0:
			out = append(out, itoa(start+open+1)+"–"+itoa(start+i+1))
			open = -1
		}
	}
	if len(out) == 0 {
		return "none"
	}
	return strings.Join(out, ", ")
}
