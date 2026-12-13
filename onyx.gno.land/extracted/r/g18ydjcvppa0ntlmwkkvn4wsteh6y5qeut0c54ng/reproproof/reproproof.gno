// Package reproproof is ReproProof, a public ledger for bug reports that
// protects the reporter before it protects the report.
//
// Testers lose money and credit in three ordinary ways. Somebody files the
// same bug an hour later and nobody can prove who was first. A maintainer
// says a report cannot be reproduced, with no record of who actually tried
// and on what device. Or the details leak in public before there is a fix.
//
// ReproProof answers all three on chain, without ever asking a tester to
// publish an unpatched bug:
//
//  1. Commit. The tester posts only a SHA-256 commitment to the full report
//     plus a short component fingerprint. The block height is the priority
//     timestamp. A later report with the same fingerprint in the same
//     program is linked to the first one at commit time, so duplicates are
//     visible before anyone wastes a triage cycle on them.
//  2. Reproduce. Other registered testers attest that they reproduced it,
//     or could not, and name the device or environment they used. Nobody
//     can attest to their own report, and nobody attests twice.
//  3. Triage. Only the program owner accepts, rejects or marks a report
//     fixed, and sets the final severity.
//  4. Reveal. After triage the reporter may reveal the title and summary.
//     The realm hashes the reveal with the reporter's salt and refuses it
//     unless it matches the original commitment exactly. Priority is
//     therefore proved, not claimed.
//
// Reputation is computed from that record on every read. There is no admin
// who can edit a score, no token, and no money in the realm. It is evidence
// a tester can point a client to.
package reproproof

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	maxPrograms = 200
	maxReports  = 2000
	maxTesters  = 1000
	pageSize    = 25
)

type tester struct {
	addr    address
	handle  string
	gear    string // device or setup they test on, in their own words
	joined  int64
}

type program struct {
	id     int
	owner  address
	name   string
	scope  string
	opened int64
}

type attestation struct {
	who     address
	verdict string // reproduced or couldnot
	where   string // device, build or environment
	height  int64
}

type report struct {
	id          int
	programID   int
	reporter    address
	fingerprint string // component key, for example wallet/send/retry
	commitment  string // hex sha256 of salt|title|summary
	claimed     string // severity claimed by the reporter
	status      string // committed, accepted, fixed, rejected
	severity    string // final severity, set at triage
	duplicateOf int    // 0 when this fingerprint was seen first here
	height      int64
	attests     []attestation
	title       string // empty until a verified reveal
	summary     string
}

var (
	testers  []tester
	programs []program
	reports  []report
)

// ---------- helpers ----------

func caller(cur realm) address {
	return cur.Previous().Address()
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("empty field")
	}
	if len(s) > max {
		panic("field too long")
	}
	// User text is rendered as markdown. Strip the characters that would
	// let one report break a table or fake a heading on somebody's page.
	r := strings.NewReplacer("|", "/", "\n", " ", "\r", " ", "<", "(", ">", ")", "`", "'")
	return r.Replace(s)
}

func validSeverity(s string) bool {
	return s == "critical" || s == "high" || s == "medium" || s == "low"
}

func severityPoints(s string) int {
	switch s {
	case "critical":
		return 100
	case "high":
		return 50
	case "medium":
		return 25
	case "low":
		return 10
	}
	return 0
}

func findTester(a address) int {
	for i := range testers {
		if testers[i].addr == a {
			return i
		}
	}
	return -1
}

func handleOf(a address) string {
	if i := findTester(a); i >= 0 {
		return testers[i].handle
	}
	return a.String()
}

func mustReport(id int) int {
	if id < 1 || id > len(reports) {
		panic("no such report")
	}
	return id - 1
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
		if !ok {
			return false
		}
	}
	return true
}

// CommitmentFor shows the exact string a tester hashes off chain, so nobody
// has to guess the format and then fail their own reveal.
func CommitmentFor(salt, title, summary string) string {
	sum := sha256.Sum256([]byte(salt + "|" + title + "|" + summary))
	return hex.EncodeToString(sum[:])
}

// ---------- actions ----------

// RegisterTester claims a handle and records what you test on. One profile
// per address, and handles are unique so credit cannot be impersonated.
func RegisterTester(cur realm, handle, gear string) {
	a := caller(cur)
	if findTester(a) >= 0 {
		panic("already registered")
	}
	if len(testers) >= maxTesters {
		panic("tester registry is full")
	}
	handle = clean(handle, 32)
	for i := range testers {
		if strings.EqualFold(testers[i].handle, handle) {
			panic("handle taken")
		}
	}
	testers = append(testers, tester{a, handle, clean(gear, 80), runtime.ChainHeight()})
}

// OpenProgram registers something worth testing. The caller becomes the
// only address that can triage its reports.
func OpenProgram(cur realm, name, scope string) int {
	if len(programs) >= maxPrograms {
		panic("program registry is full")
	}
	id := len(programs) + 1
	programs = append(programs, program{id, caller(cur), clean(name, 60), clean(scope, 200), runtime.ChainHeight()})
	return id
}

// CommitReport stakes priority without publishing the bug. commitment is
// the hex SHA-256 of salt|title|summary, computed on the tester's own
// machine. fingerprint names the component, never the exploit, and is what
// duplicate detection runs on.
func CommitReport(cur realm, programID int, fingerprint, commitment, claimed string) int {
	a := caller(cur)
	if findTester(a) < 0 {
		panic("register as a tester first")
	}
	if programID < 1 || programID > len(programs) {
		panic("no such program")
	}
	if len(reports) >= maxReports {
		panic("report ledger is full")
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if !isHex64(commitment) {
		panic("commitment must be 64 hex characters")
	}
	if !validSeverity(claimed) {
		panic("severity must be critical, high, medium or low")
	}
	fingerprint = strings.ToLower(clean(fingerprint, 64))
	dup := 0
	for i := range reports {
		if reports[i].commitment == commitment {
			panic("that exact report is already committed")
		}
		if dup == 0 && reports[i].programID == programID && reports[i].fingerprint == fingerprint && reports[i].status != "rejected" {
			dup = reports[i].id
		}
	}
	id := len(reports) + 1
	reports = append(reports, report{
		id: id, programID: programID, reporter: a, fingerprint: fingerprint,
		commitment: commitment, claimed: claimed, status: "committed",
		duplicateOf: dup, height: runtime.ChainHeight(),
	})
	return id
}

// Attest records an independent reproduction attempt. A couldnot result is
// kept, not hidden, because a bug that only fires on one Android build is
// still a bug and the pattern of who could and could not is the clue.
func Attest(cur realm, reportID int, verdict, where string) {
	a := caller(cur)
	if findTester(a) < 0 {
		panic("register as a tester first")
	}
	if verdict != "reproduced" && verdict != "couldnot" {
		panic("verdict must be reproduced or couldnot")
	}
	i := mustReport(reportID)
	if reports[i].reporter == a {
		panic("you cannot attest to your own report")
	}
	for _, at := range reports[i].attests {
		if at.who == a {
			panic("you already attested to this report")
		}
	}
	reports[i].attests = append(reports[i].attests, attestation{a, verdict, clean(where, 80), runtime.ChainHeight()})
}

// Triage is the program owner's call, and only theirs. status is accepted,
// fixed or rejected. Final severity can differ from the claim, and both stay
// on the record so inflation and quiet downgrades are equally visible.
func Triage(cur realm, reportID int, status, severity string) {
	i := mustReport(reportID)
	if programs[reports[i].programID-1].owner != caller(cur) {
		panic("only the program owner can triage")
	}
	if status != "accepted" && status != "fixed" && status != "rejected" {
		panic("status must be accepted, fixed or rejected")
	}
	if status != "rejected" && !validSeverity(severity) {
		panic("severity must be critical, high, medium or low")
	}
	reports[i].status = status
	if status != "rejected" {
		reports[i].severity = severity
	}
}

// Reveal publishes the report after triage, and only if it is word for word
// the report that was committed. This is the step that turns a timestamp
// into proof.
func Reveal(cur realm, reportID int, salt, title, summary string) {
	i := mustReport(reportID)
	if reports[i].reporter != caller(cur) {
		panic("only the reporter can reveal")
	}
	if reports[i].status == "committed" {
		panic("wait for triage before revealing an unpatched bug")
	}
	if reports[i].title != "" {
		panic("already revealed")
	}
	if CommitmentFor(salt, title, summary) != reports[i].commitment {
		panic("reveal does not match the commitment")
	}
	reports[i].title = clean(title, 120)
	reports[i].summary = clean(summary, 500)
}

// ---------- reads ----------

// Score is a tester's reputation, recomputed from the ledger every time.
// Accepted and fixed reports earn severity points, halved when the report
// was a later duplicate. Independent reproductions that agreed with the
// final verdict earn 5. Rejected reports cost 5, so spraying guesses is a
// losing strategy.
func Score(a address) int {
	total := 0
	for i := range reports {
		r := reports[i]
		if r.reporter == a {
			if r.status == "accepted" || r.status == "fixed" {
				p := severityPoints(r.severity)
				if r.duplicateOf != 0 {
					p = p / 2
				}
				total += p
				if r.status == "fixed" {
					total += 10
				}
			}
			if r.status == "rejected" {
				total -= 5
			}
		}
		for _, at := range r.attests {
			if at.who != a {
				continue
			}
			good := r.status == "accepted" || r.status == "fixed"
			if (at.verdict == "reproduced" && good) || (at.verdict == "couldnot" && r.status == "rejected") {
				total += 5
			}
		}
	}
	return total
}

func reproCount(r report) (int, int) {
	yes, no := 0, 0
	for _, at := range r.attests {
		if at.verdict == "reproduced" {
			yes++
		} else {
			no++
		}
	}
	return yes, no
}

// Stats returns testers, programs, reports, accepted or fixed, duplicates.
func Stats() string {
	good, dups := 0, 0
	for i := range reports {
		if reports[i].status == "accepted" || reports[i].status == "fixed" {
			good++
		}
		if reports[i].duplicateOf != 0 {
			dups++
		}
	}
	return "testers=" + strconv.Itoa(len(testers)) + " programs=" + strconv.Itoa(len(programs)) +
		" reports=" + strconv.Itoa(len(reports)) + " confirmed=" + strconv.Itoa(good) +
		" duplicates=" + strconv.Itoa(dups)
}

func reportRow(r report) string {
	yes, no := reproCount(r)
	name := "sealed until reveal"
	if r.title != "" {
		name = r.title
	}
	dup := "first"
	if r.duplicateOf != 0 {
		dup = "dup of #" + strconv.Itoa(r.duplicateOf)
	}
	return "| #" + strconv.Itoa(r.id) + " | " + name + " | " + r.fingerprint + " | " +
		handleOf(r.reporter) + " | " + r.status + " | " + r.claimed + " | " +
		strconv.Itoa(yes) + " yes, " + strconv.Itoa(no) + " no | " + dup + " | " +
		strconv.FormatInt(r.height, 10) + " |\n"
}

const tableHead = "| Report | Title | Component | Tester | Status | Claimed | Reproduced | Priority | Block |\n|---|---|---|---|---|---|---|---|---|\n"

func Render(path string) string {
	if strings.HasPrefix(path, "report/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "report/"))
		if err != nil || id < 1 || id > len(reports) {
			return "# ReproProof\n\nNo such report.\n"
		}
		r := reports[id-1]
		s := "# Report #" + strconv.Itoa(r.id) + "\n\n"
		if r.title != "" {
			s += "## " + r.title + "\n\n" + r.summary + "\n\nReveal verified against the original commitment.\n\n"
		} else {
			s += "Sealed. The details stay with the reporter until triage, then a reveal has to hash to the commitment below.\n\n"
		}
		s += "* Program: " + programs[r.programID-1].name + "\n* Component: " + r.fingerprint +
			"\n* Tester: " + handleOf(r.reporter) + "\n* Committed at block " + strconv.FormatInt(r.height, 10) +
			"\n* Status: " + r.status + "\n* Severity claimed: " + r.claimed
		if r.severity != "" {
			s += "\n* Severity final: " + r.severity
		}
		if r.duplicateOf != 0 {
			s += "\n* Same component as earlier report #" + strconv.Itoa(r.duplicateOf)
		}
		s += "\n* Commitment: " + r.commitment + "\n\n## Independent reproduction\n\n"
		if len(r.attests) == 0 {
			s += "Nobody has tried yet.\n"
		}
		for _, at := range r.attests {
			s += "* " + handleOf(at.who) + ": " + at.verdict + " on " + at.where + " (block " + strconv.FormatInt(at.height, 10) + ")\n"
		}
		return s
	}
	if strings.HasPrefix(path, "tester/") {
		h := strings.TrimPrefix(path, "tester/")
		for i := range testers {
			if strings.EqualFold(testers[i].handle, h) {
				t := testers[i]
				s := "# " + t.handle + "\n\nTests on " + t.gear + ". Reputation " +
					strconv.Itoa(Score(t.addr)) + ", computed from the ledger, not awarded by anyone.\n\n" + tableHead
				n := 0
				for j := range reports {
					if reports[j].reporter == t.addr && n < pageSize {
						s += reportRow(reports[j])
						n++
					}
				}
				if n == 0 {
					s += "\nNo reports yet.\n"
				}
				return s
			}
		}
		return "# ReproProof\n\nNo such tester.\n"
	}
	s := "# ReproProof\n\n" +
		"Bug reports you can prove were yours, without publishing the bug before it is fixed.\n\n" +
		"Commit a hash, get independent testers to reproduce it, let the program owner triage, then reveal. " +
		"The reveal only lands if it hashes to the commitment you made first, so priority is evidence, not an argument.\n\n" +
		Stats() + "\n\n## Programs\n\n"
	if len(programs) == 0 {
		s += "None yet. Open one with OpenProgram.\n"
	}
	for i := range programs {
		if i >= pageSize {
			break
		}
		s += "* **" + programs[i].name + "** (#" + strconv.Itoa(programs[i].id) + ") " + programs[i].scope + "\n"
	}
	s += "\n## Latest reports\n\n" + tableHead
	start := len(reports) - pageSize
	if start < 0 {
		start = 0
	}
	for i := len(reports) - 1; i >= start; i-- {
		s += reportRow(reports[i])
	}
	s += "\n## Testers\n\n| Tester | Tests on | Reputation |\n|---|---|---|\n"
	for i := range testers {
		if i >= pageSize {
			break
		}
		s += "| " + testers[i].handle + " | " + testers[i].gear + " | " + strconv.Itoa(Score(testers[i].addr)) + " |\n"
	}
	s += "\nOpen report/1 or tester/yourhandle for a full record. " +
		"Built by George Terlumun, an Android tester and bug hunter in Nigeria who got tired of duplicates being decided by whoever shouted first.\n"
	return s
}
