package tavern_offers

import (
	"chain"
	"chain/runtime"
	"gno.land/p/nt/grc721/v0"
	"gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/foo721"
	"gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/eventix"
	"strings"
	"strconv"
)

const partnerPath = "gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/foo721"
const applicationLimit = 64

const eventixPath = "gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/eventix"
const reviewer address = "g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd"

type application struct {
	team, path, sample string
	applicant address
	status, rejection, response string
	revision int64
}

var registry = make(map[string]application)
var applications []string
var submissionsByWallet = make(map[address]int)

func requirePartner(path string) {
	if registry[path].status != "Approved" {
		panic("collection application required")
	}
}

// One bounded, public queue for this local chain. Applications never import caller-supplied code.
func ApplyCollection(cur realm, team, path, sample string) {
	runtime.AssertOriginCall()
	applicant := caller(cur)
	unpaid()
	if len(path) > 160 || !strings.HasPrefix(path, "gno.land/r/") {
		panic("invalid realm path")
	}
	for _, part := range strings.Split(path[len("gno.land/r/"):], "/") {
		if len(part) == 0 || strings.Trim(part, "abcdefghijklmnopqrstuvwxyz0123456789_") != "" {
			panic("invalid realm path")
		}
	}
	if len(applications) >= applicationLimit || submissionsByWallet[applicant] >= 8 {
		panic("application limit reached")
	}
	if _, found := registry[path]; found {
		panic("collection already submitted")
	}
	validateDetails(team, path, sample, applicant)
	registry[path] = application{team:team, path:path, sample:sample, applicant:applicant, status:"Pending review", revision:1}
	applications = append(applications, path)
	submissionsByWallet[applicant]++
	chain.Emit("CollectionApplied", "path", path, "applicant", applicant.String(), "status", "Pending review")
}

func validateDetails(team, path, sample string, applicant address) {
	if len(team) < 1 || len(team) > 64 || strings.TrimSpace(team) != team || strings.ContainsAny(team, "|\n\r\t") {
		panic("invalid team name")
	}
	if len(sample) == 0 || len(sample) > 9 || strings.Trim(sample, "0123456789") != "" || (len(sample) > 1 && sample[0] == '0') {
		panic("invalid token ID")
	}
	if path == partnerPath || path == eventixPath {
		if sampleOwner(path, sample) != applicant {
			panic("sample token owner required")
		}
	}
}

func requireNote(note string) {
	if len(note) > 384 || strings.TrimSpace(note) == "" {
		panic("a note of 1 to 384 bytes is required")
	}
}

func reviewable(cur realm, path string, revision int64) application {
	unpaid()
	if caller(cur) != reviewer {
		panic("operator wallet required")
	}
	row := registry[path]
	if row.status != "Pending review" || row.revision != revision {
		panic("pending application revision required")
	}
	return row
}

func RejectCollection(cur realm, path string, revision int64, reason string) {
	runtime.AssertOriginCall()
	row := reviewable(cur, path, revision)
	requireNote(reason)
	row.status = "Rejected"
	row.rejection = reason
	registry[path] = row
	chain.Emit("CollectionRejected", "path", path, "revision", strconv.FormatInt(revision,10), "operator", reviewer.String(), "reason", reason)
}

func ResubmitCollection(cur realm, path string, revision int64, team, sample, response string) {
	runtime.AssertOriginCall()
	unpaid()
	row := registry[path]
	if row.applicant != caller(cur) {
		panic("original applicant wallet required")
	}
	if row.status != "Rejected" || row.revision != revision {
		panic("rejected application revision required")
	}
	requireNote(response)
	validateDetails(team, path, sample, row.applicant)
	row.status = "Pending review"
	row.team, row.sample, row.response = team, sample, response
	row.revision++
	registry[path] = row
	chain.Emit("CollectionResubmitted", "path", path, "revision", strconv.FormatInt(row.revision,10), "applicant", row.applicant.String(), "response", response)
}

func sampleOwner(path, sample string) address {
	switch path {
	case partnerPath:
		return foo721.OwnerOf(grc721.TokenID(sample))
	case eventixPath:
		return eventix.OwnerOf(sample)
	default:
		panic("no reviewed adapter")
	}
}

func ApproveCollection(cur realm, path string) {
	runtime.AssertOriginCall()
	approve(cur, path, 1)
}

func ApproveRevision(cur realm, path string, revision int64) {
	runtime.AssertOriginCall()
	approve(cur, path, revision)
}

func approve(cur realm, path string, revision int64) {
	row := reviewable(cur, path, revision)
	if sampleOwner(path, row.sample) != row.applicant {
		panic("sample ownership changed")
	}
	row.status = "Approved"
	registry[path] = row
	chain.Emit("CollectionApproved", "path", path, "operator", reviewer.String(), "sample", row.sample, "revision", strconv.FormatInt(revision,10))
}

func Applications() string {
	var rows []string
	for _, path := range applications {
		row := registry[path]
		rows = append(rows, strings.Join([]string{row.team, path, row.sample, row.applicant.String(), row.status,
			strconv.FormatInt(row.revision, 10), encodeNote(row.rejection), encodeNote(row.response)}, "|"))
	}
	return strings.Join(rows, "\n")
}


// Keep a note inside a single field of the delimited query response.
func encodeNote(note string) string {
	note = strings.ReplaceAll(note, "%", "%25")
	note = strings.ReplaceAll(note, "|", "%7C")
	note = strings.ReplaceAll(note, "\r", "%0D")
	return strings.ReplaceAll(note, "\n", "%0A")
}
