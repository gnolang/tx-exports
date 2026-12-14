package notes

import (
	"strconv"
	"strings"
)

// self is this realm's gnoweb path. A Render has no cur realm, so the path
// cannot be derived at runtime; it is pinned to the module path in
// gnomod.toml by internal/report's path test. If you deploy under another
// path (for example gno.land/r/<your-address>/foresight/notes/v0), change
// this constant and gnomod.toml together.
const self = "/r/g15fy6ukj6ywd5vgam05gcq94w7jw8az3lujsvvh/foresight/notes/v0"

const homeLimit = 30

// Render serves:
//
//	""                  recent notes
//	"proposal/<id>"     latest note per publisher, with agreement
//	"note/<id>"         latest version of one publisher's note
//	"note/<id>/<n>"     one exact version, kept forever
//	"posters"           who may publish
func Render(path string) string {
	path = strings.TrimSuffix(path, "/")
	switch {
	case path == "":
		return home()
	case path == "posters":
		return postersPage()
	case strings.HasPrefix(path, "proposal/"):
		if id, ok := parseID(strings.TrimPrefix(path, "proposal/")); ok {
			return proposalPage(int64(id))
		}
	case strings.HasPrefix(path, "note/"):
		rest := strings.TrimPrefix(path, "note/")
		idPart, verPart, hasVer := strings.Cut(rest, "/")
		if hasVer && strings.Contains(verPart, "/") {
			break
		}
		id, ok := parseID(idPart)
		if !ok {
			break
		}
		ver := 0
		if hasVer {
			if ver, ok = parseID(verPart); !ok {
				break
			}
		}
		if n, ok := Get(id, ver); ok {
			return notePage(n)
		}
		if hasVer {
			return notFound("Note #" + idPart + " has no version " + verPart + ".")
		}
		return notFound("There is no note #" + idPart + ".")
	}
	return notFound("Unknown page.")
}

func home() string {
	var b strings.Builder
	b.WriteString("# Foresight notes\n\n")
	b.WriteString("What a GovDAO proposal would do if it executed now, simulated on a copy of the chain before anyone votes. " +
		"Every note is pinned to a fork and a height, so anyone can re-run the same preview and compare digests.\n\n")
	b.WriteString("Admin: `" + Admin().String() + "` · Posters: " + strconv.Itoa(PosterCount()) +
		" ([allowlist](" + self + ":posters)) · Proposals: " + strconv.Itoa(ProposalCount()) +
		" · Note versions: " + strconv.Itoa(NoteCount()) + "\n\n")
	if len(recent) == 0 {
		b.WriteString("_No notes yet._\n\n")
		b.WriteString("Run Foresight on a proposal, then `Publish` it: the realm keeps every version.\n")
		return b.String()
	}
	b.WriteString("## Recent versions\n\n")
	b.WriteString("| Proposal | Verdict | Flags | Sim height | Publisher | Note |\n|---|---|---|---|---|---|\n")
	shown := 0
	for i := len(recent) - 1; i >= 0 && shown < homeLimit; i-- {
		n, ok := Get(recent[i].ID, recent[i].Version)
		if !ok {
			continue
		}
		shown++
		pid := strconv.FormatInt(n.Proposal, 10)
		b.WriteString("| [#" + pid + " " + esc(n.Title) + "](" + self + ":proposal/" + pid + ") | " +
			badge(n.Verdict) + " | " + strconv.Itoa(len(n.Flags)) + " | " +
			strconv.FormatInt(n.SimHeight, 10) + " | " + n.Publisher.String() + " | " +
			noteLink(n) + " |\n")
	}
	b.WriteString("\nEach row is one publisher's version. The proposal page shows the latest note from each publisher and whether they agree.\n")
	return b.String()
}

func proposalPage(id int64) string {
	if !proposalSeen[id] {
		return notFound("No notes for proposal #" + strconv.FormatInt(id, 10) + " yet.")
	}
	latest := ForProposal(id)
	notes, results := Agreement(id)
	pid := strconv.FormatInt(id, 10)
	var b strings.Builder
	b.WriteString("# Proposal #" + pid + "\n\n")
	if len(latest) > 0 {
		b.WriteString("**" + esc(latest[0].Title) + "**\n\n")
	}
	if results == 1 {
		if notes == 1 {
			b.WriteString("1 publisher, 1 result so far: nothing to compare it with yet.\n\n")
		} else {
			b.WriteString(strconv.Itoa(notes) + " publishers, latest notes agree (1 distinct result).\n\n")
		}
	} else {
		b.WriteString(strconv.Itoa(notes) + " publishers, " + strconv.Itoa(results) +
			" different results: re-run before trusting any of them.\n\n")
	}
	b.WriteString("| Publisher | Verdict | Flags | Sim height | Fork | Latest | History |\n|---|---|---|---|---|---|---|\n")
	for _, n := range latest {
		b.WriteString("| " + n.Publisher.String() + " | " + badge(n.Verdict) + " | " + strconv.Itoa(len(n.Flags)) +
			" | " + strconv.FormatInt(n.SimHeight, 10) + " | `" + short(n.ForkDigest) + "` | " +
			noteLink(n) + " | " + history(n) + " |\n")
	}
	b.WriteString("\nCanonical link for this page: [`" + self + ":proposal/" + pid + "`](" + self + ":proposal/" + pid + ")\n\n")
	b.WriteString("_A note is a claim about a copy of the chain. `forkDigest` identifies the base state, `digest` the report; " +
		"re-running Foresight on the same fork must reproduce the same report digest._\n")
	return b.String()
}

func notePage(n Note) string {
	latest := Versions(n.ID)
	var b strings.Builder
	b.WriteString("# Foresight note #" + strconv.Itoa(n.ID) + " v" + strconv.Itoa(n.Version) + " — " + esc(n.Title) + "\n\n")
	if n.Version < latest {
		b.WriteString("_Superseded by [v" + strconv.Itoa(latest) + "](" + self + ":note/" +
			strconv.Itoa(n.ID) + "/" + strconv.Itoa(latest) + ") (latest)._\n\n")
	} else if latest > 1 {
		b.WriteString("_Latest of " + strconv.Itoa(latest) + " versions._\n\n")
	}
	pid := strconv.FormatInt(n.Proposal, 10)
	b.WriteString("- Proposal: [#" + pid + "](" + self + ":proposal/" + pid + ")\n")
	b.WriteString("- Verdict: " + badge(n.Verdict) + "\n")
	b.WriteString("- Simulated on: `" + esc(n.Network) + "` at height " + strconv.FormatInt(n.SimHeight, 10) + "\n")
	b.WriteString("- Fork digest: `" + n.ForkDigest + "`\n")
	b.WriteString("- Report digest: `" + n.Digest + "`\n")
	b.WriteString("- Published by: " + n.Publisher.String() + " at height " + strconv.FormatInt(n.PostedAt, 10) + "\n")
	b.WriteString("- Link: [`" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + "`](" +
		self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + ")\n")
	if len(n.Flags) > 0 {
		b.WriteString("- Red flags: ")
		for i, f := range n.Flags {
			if i > 0 {
				b.WriteString("; ")
			}
			b.WriteString(esc(f))
		}
		b.WriteString("\n")
	}
	b.WriteString("\n---\n\n")
	body := reportBody(n.Body)
	b.WriteString(body)
	if !strings.HasSuffix(body, "\n") {
		b.WriteString("\n")
	}
	return b.String()
}

// reportBody drops a leading "# Foresight: ..." heading, which repeats the
// page title. Flags still get a heading inside the report itself; the realm
// prints them once more, compactly, above it.
func reportBody(body string) string {
	if !strings.HasPrefix(body, "# Foresight: ") {
		return body
	}
	if i := strings.IndexByte(body, '\n'); i >= 0 {
		return strings.TrimLeft(body[i+1:], "\n")
	}
	return ""
}

func postersPage() string {
	var b strings.Builder
	b.WriteString("# Poster allowlist\n\n")
	b.WriteString("Only the admin and these addresses may publish a note. The admin transfers the realm with `AdminTransfer` " +
		"and changes this list with `AdminAddPoster` / `AdminRemovePoster`.\n\n")
	b.WriteString("- Admin: `" + Admin().String() + "`\n")
	b.WriteString("- Posters: " + strconv.Itoa(PosterCount()) + "\n\n")
	list := Posters()
	if len(list) == 0 {
		b.WriteString("_The allowlist is empty; only the admin can publish._\n")
		return b.String()
	}
	b.WriteString("| Poster |\n|---|\n")
	for _, a := range list {
		b.WriteString("| " + a.String() + " |\n")
	}
	return b.String()
}

func notFound(why string) string {
	return "# Not found\n\n" + why + "\n\n[All notes](" + self + ")\n"
}

func noteLink(n Note) string {
	return "[v" + strconv.Itoa(n.Version) + "](" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + ")"
}

// history links every version of one series, oldest first.
func history(n Note) string {
	var b strings.Builder
	for v := 1; v <= Versions(n.ID); v++ {
		if v > 1 {
			b.WriteString(" ")
		}
		b.WriteString("[v" + strconv.Itoa(v) + "](" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(v) + ")")
	}
	return b.String()
}

func badge(v Verdict) string {
	if v == Fails {
		return "❌ fails"
	}
	return "✅ succeeds"
}

func parseID(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	n, err := strconv.Atoi(s)
	if err != nil || n <= 0 {
		return 0, false
	}
	return n, true
}

// short is the first 12 hex chars of a digest, for table cells.
func short(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:12]
}

// esc keeps untrusted text from breaking headings, tables or links.
func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "\n", " ", "\r", " ")
	return r.Replace(s)
}
