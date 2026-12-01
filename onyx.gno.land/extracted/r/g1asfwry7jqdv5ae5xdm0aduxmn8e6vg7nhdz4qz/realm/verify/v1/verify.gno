package verify

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/access/v1"
	"gno.land/r/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/project/v1"
)

type receipt struct {
	projectID string
	report    string
	source    string
	target    string
	publisher address
	created   int64
	revoked   bool
}

var receipts = make(map[string]*receipt)
var history = make(map[string][]string)

func maintainer(cur realm, id string) address {
	caller := cur.Previous()
	if !caller.IsUserCall() || len(unsafe.OriginSend()) != 0 || !project.HasRole(id, caller.Address(), access.Maintainer) {
		panic("expected a project maintainer's direct wallet call without funds")
	}
	return caller.Address()
}

func targetOK(path string) bool {
	if len(path) > 128 || !(strings.HasPrefix(path, "gno.land/r/") || strings.HasPrefix(path, "gno.land/p/")) {
		return false
	}
	parts := strings.Split(path, "/")
	for _, part := range parts[2:] {
		if len(part) == 0 {
			return false
		}
		for i := 0; i < len(part); i++ {
			c := part[i]
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
				return false
			}
		}
	}
	return true
}

func Publish(cur realm, projectID string, reportHash string, sourceHash string, target string) {
	actor := maintainer(cur, projectID)
	if !access.Digest(reportHash) || !access.Digest(sourceHash) || !targetOK(target) {
		panic("invalid report hash, source hash, or Gno package path")
	}
	key := projectID + "/" + reportHash
	if receipts[key] != nil {
		panic("receipt already exists")
	}
	receipts[key] = &receipt{projectID: projectID, report: reportHash, source: sourceHash, target: target, publisher: actor, created: time.Now().Unix()}
	history[projectID] = append(history[projectID], key)
	chain.Emit("VerificationPublished", "project", projectID, "report", reportHash, "source", sourceHash, "target", target)
}

func Revoke(cur realm, projectID string, reportHash string) {
	maintainer(cur, projectID)
	r := receipts[projectID+"/"+reportHash]
	if r == nil || r.revoked {
		panic("active receipt not found")
	}
	r.revoked = true
	chain.Emit("VerificationRevoked", "project", projectID, "report", reportHash)
}

func encode(r *receipt) string {
	return `{"project":` + strconv.Quote(r.projectID) + `,"report":` + strconv.Quote(r.report) +
		`,"source":` + strconv.Quote(r.source) + `,"target":` + strconv.Quote(r.target) +
		`,"publisher":` + strconv.Quote(string(r.publisher)) + `,"created":` + strconv.FormatInt(r.created, 10) +
		`,"revoked":` + strconv.FormatBool(r.revoked) + "}"
}

func Read(projectID string, hash string) string {
	if r := receipts[projectID+"/"+hash]; r != nil {
		return encode(r)
	}
	return "null"
}

func List(projectID string, offset int) string {
	if offset < 0 {
		panic("invalid offset")
	}
	keys := history[projectID]
	entries := make([]string, 0, 20)
	for i := len(keys)-1-offset; i >= 0 && len(entries) < 20; i-- {
		entries = append(entries, encode(receipts[keys[i]]))
	}
	return "[" + strings.Join(entries, ",") + "]"
}

func Render(path string) string {
	pieces := strings.Split(path, "/")
	if len(pieces) != 2 {
		return "# Realm Verification\n\nOpen a receipt using its project ID and report hash."
	}
	r := receipts[path]
	if r == nil {
		return "# Receipt unavailable"
	}
	status := "Active"
	if r.revoked {
		status = "Revoked"
	}
	return "# Verification receipt\n\nProject: " + r.projectID + "\n\nStatus: " + status +
		"\n\nReport SHA-256: " + r.report + "\n\nSource SHA-256: " + r.source +
		"\n\nPublisher: " + string(r.publisher)
}
