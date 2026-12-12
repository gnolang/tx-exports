package whogoes

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// The `wgt1` payload: one line per record, fields separated by '|', free-text
// fields base64 (std) encoded so no character is ever replaced. Every field is
// validated; a malformed line panics with its line number.
//
//	wgt1|<target>|<kind>|<sourcehash>|<lane>|<commit>|<run>
//	C|<clonepath>
//	W|<b64 rewrite>
//	R|<func>|<b64 sig>
//	X|<persona>|<state>|<b64 reason>|<refuser>|<lane>|<h1>,<h2>|<p1>,<p2>|<class>|<b64 fix>
//	E|<b64 owner effect line>
//	F|<fix-proof hash>
//	B|<fix-baseline hash>
//	N|<func>|<b64 note>          (curator only)
const (
	// Render re-reads the payload under the 3B query gas cap; measured on the
	// pinned gno: ≈ 21.5k gas per payload byte to re-parse (strings.Split
	// dominates) + ≈ 6M gas per rendered row. 64 KB / 32 rows keeps a full
	// audit page under ≈ 1.6B (real audits: ≤ 11 rows, ≤ 7 KB).
	maxPayload  = 64000
	maxRows     = 32
	maxClones   = 640
	maxRewrites = 64
	maxEffect   = 8
	maxText     = 240
)

// Canonical fix lines, byte-identical to the CLI's classifier (spec "Red class
// → fix line"); a filed fix must equal its class's line exactly.
var fixes = map[string]string{
	"origin-trust":                "if only the direct caller may act: replace unsafe.OriginCaller() with cur.Previous().Address() — or whogoes.MustBeCaller(admin, cur)",
	"realm-trust":                 "if only the admin may act, check the exact caller: whogoes.MustBeCaller(admin, cur); for one trusted helper realm whogoes.MustBeRealm(\"<path>\", cur)",
	"realm-trust (stranger path)": "if only the admin may act, check the exact caller: whogoes.MustBeCaller(admin, cur); for one trusted helper realm whogoes.MustBeRealm(\"<path>\", cur)",
	"run-admitted":                "for EOA-only rows use cur.Previous().IsUserCall() (whogoes.MustBeDirectUser(0, cur)), not IsUser()",
}

const (
	fixOpen   = "open to anyone — intended? if not: whogoes.MustBeCaller(admin, cur)"
	fixBorrow = "make it crossing and guard it — func F(cur realm, …) { whogoes.MustBeCaller(admin, cur); … } — or unexport it"
	naReason  = "users cannot MsgCall a non-crossing function"
)

var greyReasons = []string{
	"baseline-refused", "no-visible-effect", "effect-differs", "arg-type", "external-realm",
	"ambiguous-identity", "unstable-render", "repro-mismatch", "infra-failure", "msgrun-closed",
	"clone-failed", "fingerprint-partial", "non-crossing-guarded",
}

func fail(n int, msg string) { panic("payload line " + strconv.Itoa(n) + ": " + msg) }

func parse(payload string, chainID string) *Audit { return parseP(payload, chainID, true) }

// parseP with check=false is the trusted re-parse used at Render time: the
// payload was fully validated when it was filed, so the per-byte loops (hash
// decoding, path charsets, free-text scans, state rules) are skipped.
func parseP(payload string, chainID string, check bool) *Audit {
	if len(payload) > maxPayload {
		panic("payload: too large")
	}
	lines := strings.Split(strings.TrimRight(payload, "\n"), "\n")
	h := strings.Split(lines[0], "|")
	if len(h) != 7 || h[0] != "wgt1" {
		fail(1, "header must be wgt1|target|kind|sourcehash|lane|commit|run")
	}
	a := &Audit{Target: h[1], Kind: h[2], SourceHash: h[3], Lane: h[4], Commit: h[5], Run: h[6]}
	if !isRealmPath(a.Target) {
		fail(1, "target must be a gno.land/r/ path")
	}
	if a.Kind != "seeded" && a.Kind != "self" && a.Kind != "third-party" {
		fail(1, "kind must be seeded, self or third-party")
	}
	if len(a.SourceHash) != 64 || !isHex(a.SourceHash) {
		fail(1, "sourcehash must be 64 hex chars")
	}
	if a.Lane != chainID {
		fail(1, "lane "+a.Lane+" is not this chain ("+chainID+")")
	}
	if len(a.Commit) < 9 || len(a.Commit) > 40 || !isHex(a.Commit) {
		fail(1, "commit must be 9-40 hex chars")
	}
	if len(a.Run) == 0 || len(a.Run) > 16 || !isWord(a.Run) {
		fail(1, "run id must be 1-16 [a-z0-9]")
	}
	var row *Row
	seen := map[string]bool{}
	for i := 1; i < len(lines); i++ {
		n := i + 1
		f := strings.Split(lines[i], "|")
		switch f[0] {
		case "C":
			want(n, f, 2)
			if check && !isRealmPath(f[1]) {
				fail(n, "clone must be a gno.land/r/ path")
			}
			if f[1] == a.Target {
				fail(n, "a clone path cannot be the original realm")
			}
			if len(a.Clones) >= maxClones {
				fail(n, "too many clones")
			}
			a.Clones = append(a.Clones, f[1])
		case "W":
			want(n, f, 2)
			if len(a.Rewrites) >= maxRewrites {
				fail(n, "too many rewrites")
			}
			a.Rewrites = append(a.Rewrites, textC(n, f[1], check))
		case "R":
			want(n, f, 3)
			if row != nil {
				closeRow(row, a.Lane, n)
			}
			if (check && !isIdent(f[1])) || seen[f[1]] {
				fail(n, "function name invalid or repeated")
			}
			if len(a.Rows) >= maxRows {
				fail(n, "more than 32 rows")
			}
			seen[f[1]] = true
			row = &Row{Func: f[1], Sig: textC(n, f[2], check)}
			a.Rows = append(a.Rows, row)
		case "X":
			want(n, f, 10)
			if row == nil {
				fail(n, "X before R")
			}
			cell(n, f, row, a.Lane, a.Target, check)
		case "E":
			want(n, f, 2)
			if row == nil || len(row.Effect) >= maxEffect {
				fail(n, "E before R or more than 8 effect lines")
			}
			row.Effect = append(row.Effect, textC(n, f[1], check))
		case "F", "B":
			want(n, f, 2)
			if row == nil || (check && !isHash(f[1])) {
				fail(n, "F/B needs a row and a 44-char base64 tx hash")
			}
			if f[0] == "F" {
				row.FixProof = f[1]
			} else {
				row.FixBaseline = f[1]
			}
		case "N":
			want(n, f, 3)
			var target *Row
			for _, r := range a.Rows {
				if r.Func == f[1] {
					target = r
				}
			}
			if target == nil {
				fail(n, "note for an unknown function")
			}
			if target.Cells[1].State != "open" && target.Cells[2].State != "open-realm" {
				fail(n, "notes attach to open rows only")
			}
			target.Note = textC(n, f[2], check)
		default:
			fail(n, "unknown record "+f[0])
		}
	}
	if row == nil {
		fail(len(lines), "an audit needs at least one R row")
	}
	closeRow(row, a.Lane, len(lines))
	return a
}

func want(n int, f []string, k int) {
	if len(f) != k {
		fail(n, f[0]+" needs exactly "+strconv.Itoa(k)+" fields, got "+strconv.Itoa(len(f)))
	}
}

func cell(n int, f []string, row *Row, lane, target string, check bool) {
	idx := -1
	for i, p := range personas {
		if p == f[1] {
			idx = i
		}
	}
	if idx < 0 {
		fail(n, "persona must be P5, P1, P3, P4 or P2")
	}
	if row.Cells[idx].State != "" {
		fail(n, "persona "+f[1]+" repeated")
	}
	c := Cell{State: f[2], Reason: textC(n, f[3], check), Refuser: f[4], Lane: f[5], Class: f[8], Fix: textC(n, f[9], check)}
	if f[6] != "" {
		c.Hashes = strings.Split(f[6], ",")
	}
	if f[7] != "" {
		c.Paths = strings.Split(f[7], ",")
	}
	if !check {
		row.Cells[idx] = c
		return
	}
	if len(c.Hashes) != len(c.Paths) {
		fail(n, "one path per hash")
	}
	for _, x := range c.Hashes {
		if !isHash(x) {
			fail(n, "tx hash must be 44-char base64 of 32 bytes")
		}
	}
	for _, p := range c.Paths {
		if !isRealmPath(p) {
			fail(n, "path must be a gno.land/r/ path")
		}
		if p == target {
			fail(n, "an entry on the original realm: only sandbox clones are attacked")
		}
	}
	if len(c.Hashes) > 0 && c.Lane != lane {
		fail(n, "cell lane must equal the audit lane")
	}
	if c.Refuser != "" && (len(c.Refuser) > 160 || !isRefuser(c.Refuser)) {
		fail(n, "refuser must be a package.Function name")
	}
	p, k := f[1], len(c.Hashes)
	noFix := func() {
		if c.Class != "" || c.Fix != "" {
			fail(n, c.State+" cells carry no class or fix")
		}
	}
	switch c.State {
	case "ok":
		if p != "P5" || k < 1 || k > 2 {
			fail(n, "ok is the owner baseline (P5) with 1-2 hashes")
		}
		noFix()
	case "red":
		if p != "P3" && p != "P4" {
			fail(n, "only the hop (P3) and lure (P4) personas can be red")
		}
		if k != 2 {
			fail(n, "red needs exactly 2 hashes (two fresh clones)")
		}
		if c.Class == "run-admitted" || fixes[c.Class] == "" || c.Fix != fixes[c.Class] {
			fail(n, "red needs a red class and its canonical fix line")
		}
	case "latent":
		if p != "P2" || k != 2 {
			fail(n, "latent is MsgRun (P2) with 2 hashes")
		}
		if lane != "dev" {
			fail(n, "latent cells are local-lane only (MsgRun is closed to strangers on public chains)")
		}
		if (c.Class == "" && c.Fix != "") || (c.Class != "" && (c.Class != "run-admitted" || c.Fix != fixes["run-admitted"])) {
			fail(n, "latent class must be empty (no fix) or run-admitted with its canonical fix")
		}
	case "green":
		if p == "P5" || k < 1 || k > 2 || c.Refuser == "" || c.Reason == "" {
			fail(n, "green needs a refusal hash, the refusing function and its panic text")
		}
		noFix()
	case "blocked":
		if p == "P5" || k < 1 || k > 2 || !(strings.HasPrefix(c.Reason, "precondition") || strings.HasPrefix(c.Reason, "unclassified")) {
			fail(n, "blocked needs a refusal hash and a precondition/unclassified reason")
		}
		noFix()
	case "open":
		if p != "P1" || k != 1 || c.Class != "" || (c.Fix != "" && c.Fix != fixOpen) {
			fail(n, "open is the stranger (P1) with 1 hash")
		}
	case "open-realm":
		if p != "P3" || k != 1 || c.Class != "" || (c.Fix != "" && c.Fix != fixBorrow) {
			fail(n, "open-realm is the stranger's hop (P3) on a borrow row with 1 hash")
		}
	case "grey":
		code := c.Reason
		if i := strings.Index(code, ":"); i >= 0 {
			code = code[:i]
		}
		okReason := false
		for _, g := range greyReasons {
			if g == code {
				okReason = true
			}
		}
		if !okReason || k > 2 {
			fail(n, "grey needs a known reason code")
		}
		noFix()
	case "skip":
		if k != 0 || c.Reason != "" {
			fail(n, "skip carries nothing")
		}
		noFix()
	case "n/a":
		if (p != "P5" && p != "P1") || k > 1 || c.Reason != naReason {
			fail(n, "n/a is P5/P1 on a borrow row")
		}
		noFix()
	default:
		fail(n, "unknown state "+c.State)
	}
	if lane != "dev" && p == "P2" && c.State != "grey" && c.State != "skip" {
		fail(n, "on a public chain the MsgRun cell is grey or skip")
	}
	row.Cells[idx] = c
}

func closeRow(r *Row, lane string, n int) {
	for i, c := range r.Cells {
		if c.State == "" {
			fail(n, r.Func+": missing persona "+personas[i])
		}
	}
	judged := false
	for _, c := range r.Cells {
		if c.State == "red" || c.State == "green" || c.State == "blocked" || c.State == "latent" {
			judged = true
		}
	}
	if judged && r.Cells[0].State != "ok" {
		fail(n, r.Func+": red, green, blocked and latent need the owner baseline (P5 ok)")
	}
	if judged && (r.Cells[1].State == "open" || r.Cells[2].State == "open-realm") {
		// an open row has no owner-only gate to judge: its impostor cells are skip
		fail(n, r.Func+": an open row carries no red, green, blocked or latent cell")
	}
	red := ""
	for _, c := range r.Cells {
		if c.State == "red" {
			if red != "" && red != c.Class {
				fail(n, r.Func+": red cells of one row share one class")
			}
			red = c.Class
		}
	}
	if (r.FixProof != "" || r.FixBaseline != "") && red == "" && r.Cells[4].Class == "" {
		fail(n, r.Func+": fix proofs belong to red rows")
	}
}

func parseDemo(payload string, chainID string, height int64) *Demo {
	f := strings.Split(payload, "|")
	if len(f) != 8 || f[0] != "demo2" {
		panic("demo payload must be demo2|lane|token|lure|height|hash|adminBefore|adminAfter")
	}
	if f[1] != chainID {
		// the signature's hash and height are only meaningful on the chain that
		// holds them: a local-lane demo never renders as an onyx-1 link
		panic("demo lane " + f[1] + " is not this chain (" + chainID + ")")
	}
	h, err := strconv.ParseInt(f[4], 10, 64)
	if err != nil || h <= 0 || h > height {
		panic("demo height must be a positive integer no later than this block")
	}
	if !isRealmPath(f[2]) || !isRealmPath(f[3]) || !isHash(f[5]) {
		panic("demo token/lure must be realm paths and the hash 44-char base64")
	}
	b, a := address(f[6]), address(f[7])
	if !b.IsValid() || !a.IsValid() {
		panic("demo admins must be valid addresses")
	}
	return &Demo{Lane: f[1], Token: f[2], Lure: f[3], Height: h, Hash: f[5], AdminBefore: b, AdminAfter: a}
}

// textC is text when check is set, else a plain decode of an already validated field.
func textC(n int, s string, check bool) string {
	if check {
		return text(n, s, true)
	}
	if s == "" {
		return ""
	}
	b, _ := base64.StdEncoding.DecodeString(s)
	return string(b)
}

// text decodes a base64 free-text field; backticks and control characters are
// refused because Render puts these values in code spans.
func text(n int, s string, allowEmpty bool) string {
	if s == "" {
		if !allowEmpty {
			return ""
		}
		return ""
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		fail(n, "free-text field is not base64")
	}
	t := string(b)
	if len(t) > maxText {
		fail(n, "free-text field longer than 240 bytes")
	}
	for _, r := range t {
		if r == '`' || r < 0x20 || r == 0x7f {
			fail(n, "free-text field has a backtick or control character")
		}
	}
	return t
}

func isHash(s string) bool {
	if len(s) != 44 || s[43] != '=' {
		return false
	}
	b, err := base64.StdEncoding.DecodeString(s)
	return err == nil && len(b) == 32
}

func isRealmPath(s string) bool {
	return strings.HasPrefix(s, "gno.land/r/") && len(s) <= 200 && isPathChars(s) && !strings.Contains(s, "//")
}

func isPathChars(s string) bool {
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '/' || r == '.' || r == '_' || r == '-') {
			return false
		}
	}
	return s != ""
}

// isRefuser admits package paths plus a method or closure frame: (*T).M, F.func1.
func isRefuser(s string) bool {
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '/' || r == '.' || r == '_' || r == '-' || r == '(' || r == ')' || r == '*') {
			return false
		}
	}
	return s != ""
}

func isIdent(s string) bool {
	if s == "" || len(s) > 64 || !(s[0] >= 'A' && s[0] <= 'Z') {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_') {
			return false
		}
	}
	return true
}

func isHex(s string) bool {
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f') {
			return false
		}
	}
	return true
}

func isWord(s string) bool {
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z') {
			return false
		}
	}
	return true
}
