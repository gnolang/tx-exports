// Package realmcheck is a public record of repository-to-chain checks.
//
// A Gno.land realm cannot be upgraded in place, so the same package name can be
// deployed again with different code and the page still renders. realmcheck.py
// compares a repository directory with the package the node stores; this realm
// keeps those checks where anyone can read them: who checked which package at
// which deployment height, the sha256 digest of the files they compared, and
// whether every file matched.
//
// The realm does not verify anything itself: a realm cannot read another
// package's source at an arbitrary address, and pretending otherwise would be
// the same trust problem in a new place. It records the claim, with the exact
// digest, so the check can be repeated by anyone and compared.
package realmcheck

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime/unsafe"
)

const (
	MaxPkgLen    = 120
	MaxNoteLen   = 160
	MaxRecords   = 200
	minHeight    = 1
)

type Record struct {
	ID       int
	Attester address
	Pkg      string
	Height   int64
	Digest   string // sha256 of the compared files, hex, as the checker computed it
	Files    int
	Note     string
	At       time.Time
}

var (
	records []*Record
)

// Attest records a completed check. It is deliberately open to any caller: an
// attestation is a claim by the address that posted it, not a verdict by this
// realm, so there is no privilege to protect and no owner to appoint. The
// attester comes from the calling account, which is what makes the claim
// attributable.
func Attest(cur realm, pkg string, height int64, digest string, files int, note string) int {
	attester := cur.Previous().Address()
	cleanPkg, cleanNote := checkAttest(pkg, height, digest, files, note, len(records))

	id := len(records) + 1
	records = append(records, &Record{
		ID:       id,
		Attester: attester,
		Pkg:      cleanPkg,
		Height:   height,
		Digest:   strings.ToLower(digest),
		Files:    files,
		Note:     cleanNote,
		At:       time.Now(),
	})
	return id
}

func checkAttest(pkg string, height int64, digest string, files int, note string, soFar int) (string, string) {
	p := strings.TrimSpace(pkg)
	if len(p) < 12 || !strings.HasPrefix(p, "gno.land/") || len(p) > MaxPkgLen {
		panic("package path must start with gno.land/ and be 12-120 characters")
	}
	if !strings.Contains(p, "/r/") && !strings.Contains(p, "/p/") {
		panic("package path must name a realm or a package (/r/ or /p/)")
	}
	if height < minHeight {
		panic("height must be the deployment height, at least 1")
	}
	d := strings.ToLower(strings.TrimSpace(digest))
	if len(d) != 64 || !isHex(d) {
		panic("digest must be 64 hex characters (sha256 of the compared files)")
	}
	if files < 1 || files > 60 {
		panic("files must be between 1 and 60")
	}
	n := strings.TrimSpace(note)
	if len(n) > MaxNoteLen {
		panic("note is longer than 160 characters")
	}
	if soFar >= MaxRecords {
		panic("this record is full; 200 attestations is the bound")
	}
	return p, n
}

func isHex(s string) bool {
	for _, r := range s {
		if (r < '0' || r > '9') && (r < 'a' || r > 'f') {
			return false
		}
	}
	return true
}

func Render(path string) string {
	p := strings.Trim(path, "/")
	if p == "" {
		return renderHome()
	}
	if strings.HasPrefix(p, "check/") {
		return renderRecord(p[len("check/"):])
	}
	return "# realmcheck\n\nNo such page. Try `/` or `/check/<id>`.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# realmcheck\n\n")
	b.WriteString("A public record of repository-to-chain checks on Gno.land. Each entry is one ")
	b.WriteString("wallet's claim that, at a stated deployment height, every file in a repository ")
	b.WriteString("matched the file the node stores for that package, with the sha256 digest it compared.\n\n")
	b.WriteString("Post one with `Attest(pkg, height, digest, files, note)`. The checker that computes ")
	b.WriteString("the digest is https://github.com/simsue-labs/realmcheck; repeat the check and compare.\n\n")
	if len(records) == 0 {
		b.WriteString("_No attestations yet._\n")
		return b.String()
	}
	b.WriteString("## Attestations\n\n")
	b.WriteString("| id | package | height | files | attester | note |\n| --- | --- | --- | --- | --- | --- |\n")
	for _, r := range records {
		b.WriteString("| [" + strconv.Itoa(r.ID) + "](/r/" + selfAddr() + "/realmcheck:check/" + strconv.Itoa(r.ID) + ") | " + r.Pkg + " | " + strconv.FormatInt(r.Height, 10) + " | " + strconv.Itoa(r.Files) + " | " + short(r.Attester) + " | " + r.Note + " |\n")
	}
	return b.String()
}

func renderRecord(raw string) string {
	id, err := strconv.Atoi(raw)
	if err != nil || id < 1 || id > len(records) {
		return "# realmcheck\n\nNo such attestation.\n"
	}
	r := records[id-1]
	var b strings.Builder
	b.WriteString("# Attestation " + strconv.Itoa(r.ID) + "\n\n")
	b.WriteString("**Package:** `" + r.Pkg + "`\n\n")
	b.WriteString("**Deployment height:** " + strconv.FormatInt(r.Height, 10) + "\n\n")
	b.WriteString("**Files compared:** " + strconv.Itoa(r.Files) + "\n\n")
	b.WriteString("**Digest (sha256):** `" + r.Digest + "`\n\n")
	b.WriteString("**Attester:** `" + r.Attester.String() + "`\n\n")
	b.WriteString("**When:** " + r.At.UTC().Format("2006-01-02 15:04 UTC") + "\n\n")
	if r.Note != "" {
		b.WriteString("**Note:** " + r.Note + "\n\n")
	}
	b.WriteString("Repeat it: `realmcheck --pkg " + r.Pkg + " --dir <repository>` and compare the ")
	b.WriteString("digest this page prints with the one the tool computes. A different digest at the ")
	b.WriteString("same height means the repository and the chain disagree.\n")
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// selfAddr reads the deploying address out of the realm's own frame, so the
// render works at whatever path the realm is deployed to.
func selfAddr() string {
	parts := strings.Split(unsafe.CurrentRealm().PkgPath(), "/")
	if len(parts) >= 3 {
		return parts[2]
	}
	return "g1clg66ctg04upf7tpaww5nmt0ymmuq0evm095h8"
}
