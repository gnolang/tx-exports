package issuesteward

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

var maintainer = unsafe.OriginCaller()
var proposer, worker address
var repo, repoID, webPath string
var entries []proposal

type proposal struct {
	IssueID    string
	Number     int
	Digest     string
	Label      string
	Reason     string
	Status     string
	ProposedAt int64
	DecidedAt  int64
	ReportedAt int64
}

func requireCaller(cur realm, expected address) {
	prev := cur.Previous()
	if !prev.IsUserCall() || prev.Address() != expected {
		panic("wrong signer")
	}
}

func decimal(s string) bool {
	return len(s) > 0 && len(s) <= 20 && s[0] != '0' && strings.Trim(s, "0123456789") == ""
}

func Configure(cur realm, repository, repositoryID string, proposerKey, workerKey address) {
	requireCaller(cur, maintainer)
	parts := strings.Split(repository, "/")
	if repo != "" || len(parts) != 2 || parts[0] == "" || parts[1] == "" || len(repository) > 150 || !decimal(repositoryID) {
		panic("invalid repository or already configured")
	}
	for _, p := range parts {
		if p == "." || p == ".." || strings.Trim(p, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != "" {
			panic("invalid repository name")
		}
	}
	if proposerKey == "" || workerKey == "" || maintainer == workerKey {
		panic("use a separate worker key")
	}
	webPath = strings.TrimPrefix(cur.PkgPath(), runtime.ChainDomain())
	repo, repoID, proposer, worker = repository, repositoryID, proposerKey, workerKey
}

func Propose(cur realm, issueID string, number int, digest, label, reason string) int {
	requireCaller(cur, proposer)
	if repo == "" || !decimal(issueID) || number < 1 || len(digest) != 64 || strings.Trim(digest, "abcdef0123456789") != "" {
		panic("invalid issue or digest")
	}
	if label != "bug" && label != "documentation" && label != "enhancement" {
		panic("unsupported label")
	}
	if strings.TrimSpace(reason) == "" || len(reason) > 240 || !utf8.ValidString(reason) {
		panic("invalid reason")
	}
	for _, ch := range reason {
		if !unicode.IsPrint(ch) {
			panic("invalid reason")
		}
	}
	entries = append(entries, proposal{IssueID: issueID, Number: number, Digest: digest, Label: label,
		Reason: reason, Status: "pending", ProposedAt: runtime.ChainHeight()})
	return len(entries)
}

func at(id int) *proposal {
	if id < 1 || id > len(entries) {
		panic("unknown proposal")
	}
	return &entries[id-1]
}

func Decide(cur realm, id int, approve bool) {
	requireCaller(cur, maintainer)
	p := at(id)
	if p.Status != "pending" {
		panic("decision already recorded")
	}
	p.DecidedAt = runtime.ChainHeight()
	if approve {
		p.Status = "approved"
	} else {
		p.Status = "rejected"
	}
}

func RecordOutcome(cur realm, id int, outcome string) {
	requireCaller(cur, worker)
	p := at(id)
	if p.Status != "approved" {
		panic("proposal is not approved")
	}
	if outcome != "observed" && outcome != "already_present" && outcome != "stale" {
		panic("invalid outcome")
	}
	p.ReportedAt = runtime.ChainHeight()
	p.Status = outcome
}

func history(p *proposal) string {
	text := ""
	if p.ProposedAt > 0 {
		text += "\n- Proposed at block " + strconv.FormatInt(p.ProposedAt, 10)
	}
	if p.DecidedAt > 0 {
		decision := "Approved"
		if p.Status == "rejected" {
			decision = "Rejected"
		}
		text += "\n- " + decision + " at block " + strconv.FormatInt(p.DecidedAt, 10)
	}
	if p.ReportedAt > 0 {
		text += "\n- Worker receipt at block " + strconv.FormatInt(p.ReportedAt, 10)
	}
	return text
}

func Reason(id int) string { return at(id).Reason }

func statusText(status string) string {
	switch status {
	case "pending":
		return "Awaiting the maintainer’s decision."
	case "approved":
		return "Approved by the maintainer. The worker can now apply the label."
	case "rejected":
		return "Declined by the maintainer. The worker will leave the issue alone."
	case "observed":
		return "The worker reported seeing the label after its write. Open the issue to check its current labels."
	case "already_present":
		return "The worker found this label already present. Its origin is unknown."
	case "stale":
		return "The issue or label changed. Start fresh triage before making another decision."
	}
	return "Unknown status."
}

func RepositoryID() string { return repoID }

// Wire returns a versioned, delimited record of validated fields for the worker.
// Reason is intentionally omitted. It is display text and cannot control execution.
func Wire(id int) string {
	p := at(id)
	return strings.Join([]string{"1", repo, repoID, p.IssueID, strconv.Itoa(p.Number), p.Digest, p.Label, p.Status}, "|")
}

func Render(path string) string {
	header := "# Issue Steward\n\n"
	if repo == "" {
		return header + "Awaiting repository configuration."
	}
	header += "Review a proposed GitHub label and see what happened after the decision.\n\nRepository [" + repo + "](https://github.com/" + repo + ")\n\n"
	roles := "Repository ID: " + repoID +
		"\n\nMaintainer: " + string(maintainer) + "\n\nProposer: " + string(proposer) + "\n\nWorker: " + string(worker) +
		"\n\nAllowed labels: bug, documentation, enhancement.\n\n"
	if strings.HasPrefix(path, "p/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "p/"))
		if err != nil || id < 1 || id > len(entries) {
			return header + "Unknown proposal."
		}
		p := at(id)
		n := strconv.Itoa(p.Number)
		return header + "## Proposal " + strconv.Itoa(id) + "\n\nIssue [#" + n + "](https://github.com/" + repo + "/issues/" + n +
			") · Add **" + p.Label + "**\n\n**Reason for the suggestion**\n\n    " + p.Reason + "\n\n**Decision and outcome**\n\n" + statusText(p.Status) + "\n" + history(p) + "\n\n[All proposals](" + webPath + ")\n\n### Verification details\n\nIssue content digest: `" + p.Digest + "`\n\n" + roles
	}
	page := 0
	if path != "" {
		if !strings.HasPrefix(path, "page/") {
			return header + "Unknown page."
		}
		n, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || n < 0 || (n > 0 && n > (len(entries)-1)/20) {
			return header + "Unknown page."
		}
		page = n
	}
	result := header + "## Proposals\n\n"
	if len(entries) == 0 {
		return result + "No proposals yet. A proposer can triage an open issue to create the first one.\n\n" + roles
	}
	start := len(entries) - 20*page
	for i := start; i > 0 && i > start-20; i-- {
		p := at(i)
		s := strconv.Itoa(i)
		result += "- [Proposal " + s + "](" + webPath + ":p/" + s + ") · #" + strconv.Itoa(p.Number) + " · " + p.Label + " · " + p.Status + "\n"
	}
	if start > 20 {
		result += "\n[Older proposals](" + webPath + ":page/" + strconv.Itoa(page+1) + ")"
	}
	return result + "\n\n" + roles
}
