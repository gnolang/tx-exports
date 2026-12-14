// Realm shipmark2 is Shipmark v2: an on-chain release attestation board.
//
// A project registers once, then posts versioned release attestations
// (version label + SHA-256 of the released artifact + short note). Every
// attestation is stored as a structured record with the block height and
// timestamp at which it was posted, and stays readable through Render, so
// anyone can verify what a project shipped, in what order, and whether a
// downloaded artifact matches the hash its owner attested — without
// trusting a website the project controls.
//
// v2 supersedes the v1 realm (r/.../shipmark). What changed, and why:
//   - Render now actually escapes user-controlled text. v1 shipped an
//     esc() helper but never called it, so a project name or note could
//     inject arbitrary markdown links into the board.
//   - The realm imports the pure shipmarklogic package for validation and
//     version ordering instead of duplicating those rules inline; v1's
//     package was deployed but unused by the realm.
//   - Attestations are structured records (height + timestamp + status),
//     not space-joined strings, so notes can contain anything safely.
//   - Verify() answers "does this artifact hash match version X?" in one
//     read-only call; Latest() and the counters make the board queryable
//     by other realms and tools, not just human-readable.
//   - Yank() lets an owner mark a compromised release as yanked. The
//     record stays visible forever — hiding a bad release is exactly the
//     failure mode Shipmark exists to prevent — but Verify() refuses it.
//   - Project names are restricted to [a-z0-9-]{3,32} so they are safe in
//     Render paths and cannot impersonate another project's page.
package shipmark2

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ywcgll38fx0pp6vurvhur0jm69f6yf2w2wqs5k/shipmarklogic"
)

// Record is one release attestation as stored on-chain.
type Record struct {
	Version string
	Hash    string // 64 lowercase hex chars (SHA-256 of the artifact)
	Note    string
	Height  int64  // block height when attested
	At      string // RFC3339 UTC timestamp when attested
	Yanked  bool   // owner marked this release compromised/withdrawn
	Reason  string // yank reason, empty unless Yanked
}

type project struct {
	owner       string
	description string
	records     []Record
}

var (
	projects = map[string]*project{}
	order    []string // registration order, for a stable board
	total    int      // total attestations across all projects
)

// Register claims a project name for the caller. Names are lowercase
// letters, digits and hyphens, 3-32 chars, not starting or ending with a
// hyphen. The description (max 280 chars) is shown on the board.
func Register(cur realm, name, description string) string {
	if err := validName(name); err != "" {
		panic(err)
	}
	if len(description) > 280 {
		panic("description must be at most 280 characters")
	}
	if _, exists := projects[name]; exists {
		panic("project already registered")
	}
	caller := cur.Previous().Address().String()
	projects[name] = &project{owner: caller, description: description}
	order = append(order, name)
	chain.Emit("ProjectRegistered", "name", name, "owner", caller)
	return "registered " + name + " to " + caller
}

// Attest posts a release attestation for a project the caller owns.
// Version labels must strictly increase (dotted-numeric comparison via
// shipmarklogic), the hash must be a SHA-256 hex digest, and the note is
// capped at 280 characters.
func Attest(cur realm, name, version, hash, note string) string {
	p := mustOwn(cur, name)
	if err := shipmarklogic.Validate(shipmarklogic.Attestation{
		Version: version, Hash: hash, Note: note,
	}); err != nil {
		panic(err.Error())
	}
	if n := len(p.records); n > 0 {
		if !shipmarklogic.IsNewer(p.records[n-1].Version, version) {
			panic("version must increase")
		}
	}
	p.records = append(p.records, Record{
		Version: version,
		Hash:    hash,
		Note:    note,
		Height:  runtime.ChainHeight(),
		At:      time.Now().UTC().Format("2006-01-02T15:04:05Z"),
	})
	total++
	chain.Emit("ReleaseAttested", "name", name, "version", version, "hash", hash)
	return "attested " + name + " " + version
}

// Yank marks one attested version as compromised or withdrawn. The record
// is never deleted — it stays on the board with its reason — but Verify
// will no longer vouch for it. Only the project owner can yank.
func Yank(cur realm, name, version, reason string) string {
	p := mustOwn(cur, name)
	if strings.TrimSpace(reason) == "" {
		panic("yank reason must not be empty")
	}
	if len(reason) > 280 {
		panic("yank reason must be at most 280 characters")
	}
	for i := range p.records {
		if p.records[i].Version == version {
			if p.records[i].Yanked {
				panic("version already yanked")
			}
			p.records[i].Yanked = true
			p.records[i].Reason = reason
			chain.Emit("ReleaseYanked", "name", name, "version", version)
			return "yanked " + name + " " + version
		}
	}
	panic("unknown version")
}

// Transfer hands a project to a new owner address (e.g. key rotation or a
// maintainer change). Past attestations stay attributed to the project;
// only the new owner can attest or yank from then on.
func Transfer(cur realm, name, newOwner string) string {
	p := mustOwn(cur, name)
	if len(newOwner) != 39 || !strings.HasPrefix(newOwner, "g1") {
		panic("new owner must be a g1... address")
	}
	old := p.owner
	p.owner = newOwner
	chain.Emit("ProjectTransferred", "name", name, "from", old, "to", newOwner)
	return "transferred " + name + " to " + newOwner
}

// Verify reports whether hash is exactly the artifact hash the owner
// attested for name@version, and that the release has not been yanked.
// This is the one-call check a downloader (or another realm) runs before
// trusting a release artifact.
func Verify(name, version, hash string) bool {
	p, ok := projects[name]
	if !ok {
		return false
	}
	for _, r := range p.records {
		if r.Version == version {
			return !r.Yanked && r.Hash == hash
		}
	}
	return false
}

// Latest returns the newest non-yanked attestation of a project as
// "version hash", or "" if the project is unknown or has none.
func Latest(name string) string {
	p, ok := projects[name]
	if !ok {
		return ""
	}
	for i := len(p.records) - 1; i >= 0; i-- {
		if !p.records[i].Yanked {
			return p.records[i].Version + " " + p.records[i].Hash
		}
	}
	return ""
}

// ProjectCount and AttestationCount expose board size to other realms.
func ProjectCount() int     { return len(order) }
func AttestationCount() int { return total }

// Render shows the board, or one project's full history when path names
// it. Every user-controlled string (names, descriptions, notes, yank
// reasons) passes through esc() before reaching the page.
func Render(path string) string {
	if path != "" {
		p, ok := projects[path]
		if !ok {
			return "# Shipmark\n\nUnknown project.\n\n[← all projects](:)\n"
		}
		var b strings.Builder
		b.WriteString("# Shipmark — " + esc(path) + "\n\n")
		if p.description != "" {
			b.WriteString(esc(p.description) + "\n\n")
		}
		b.WriteString("Owner: `" + p.owner + "`\n\n")
		if len(p.records) == 0 {
			b.WriteString("No releases attested yet.\n")
		} else {
			b.WriteString("| Version | SHA-256 | Attested (UTC) | Height | Note |\n")
			b.WriteString("| --- | --- | --- | --- | --- |\n")
			for _, r := range p.records {
				note := esc(r.Note)
				status := ""
				if r.Yanked {
					status = " **YANKED: " + esc(r.Reason) + "**"
				}
				b.WriteString("| " + esc(r.Version) + " | `" + r.Hash + "` | " +
					r.At + " | " + strconv.FormatInt(r.Height, 10) + " | " +
					note + status + " |\n")
			}
		}
		b.WriteString("\n[← all projects](:)\n")
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# Shipmark — on-chain release attestations\n\n")
	b.WriteString("A project registers once, then posts versioned release " +
		"attestations — version, SHA-256 of the artifact, note — that its " +
		"owner cannot quietly rewrite afterwards. Versions must strictly " +
		"increase, only the owner can attest, and a yanked (compromised) " +
		"release stays visible with its reason instead of disappearing.\n\n")
	b.WriteString(strconv.Itoa(len(order)) + " projects · " +
		strconv.Itoa(total) + " attestations\n\n")
	if len(order) == 0 {
		b.WriteString("No projects registered yet.\n")
	}
	for _, name := range order {
		p := projects[name]
		latest := "no releases yet"
		if l := Latest(name); l != "" {
			latest = "latest " + esc(strings.Split(l, " ")[0])
		}
		b.WriteString("- [" + esc(name) + "](:" + name + ") — " + latest +
			" · " + strconv.Itoa(len(p.records)) + " releases · owner `" +
			p.owner + "`")
		if p.description != "" {
			b.WriteString("\n  " + esc(p.description))
		}
		b.WriteString("\n")
	}
	b.WriteString("\n## Attest your own release\n\n")
	b.WriteString("```sh\ngnokey maketx call -pkgpath <this realm> -func Register \\\n" +
		"  -args \"myproject\" -args \"what it is\" ...\n" +
		"gnokey maketx call -pkgpath <this realm> -func Attest \\\n" +
		"  -args \"myproject\" -args \"1.0.0\" -args \"<sha256 of artifact>\" -args \"first stable\" ...\n```\n")
	return b.String()
}

func mustOwn(cur realm, name string) *project {
	p, ok := projects[name]
	if !ok {
		panic("unknown project")
	}
	if cur.Previous().Address().String() != p.owner {
		panic("only the project owner can do that")
	}
	return p
}

func validName(name string) string {
	if len(name) < 3 || len(name) > 32 {
		return "project name must be 3-32 characters"
	}
	if name[0] == '-' || name[len(name)-1] == '-' {
		return "project name must not start or end with a hyphen"
	}
	for _, c := range name {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return "project name must be lowercase letters, digits and hyphens"
		}
	}
	return ""
}

// esc neutralizes markdown-significant characters in user-controlled
// strings before they reach Render output. Project names, descriptions,
// notes and yank reasons are attacker-controlled input; the official
// sanitize package would not resolve in our toolchain setup, so this
// stays dependency-free — and, unlike v1, it is actually called.
func esc(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"|", "\\|",
		"<", "&lt;",
		">", "&gt;",
		"\n", " ",
		"\r", " ",
	)
	return r.Replace(s)
}
