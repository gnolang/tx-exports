package deploy_receipt

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type receipt struct {
	release    string
	pkgPath    string
	repository string
	revision   string
	publisher  address
	reviewer   address
	expected   string
	observed   string
	published  int64
	reviewed   int64
}

var receipts []receipt
var usedReleases = map[string]bool{}

// Publish records a release in a namespace controlled by the signing wallet.
func Publish(cur realm, release, pkgPath, repository, revision, digest string, reviewer address) int {
	caller := cur.Previous()
	publisher := caller.Address()
	if caller.PkgPath() != "" || publisher == "" {
		panic("publish from a wallet")
	}
	if !plainName(release, 36) || !repositoryName(repository) || !sameNamespace(pkgPath, publisher) {
		panic("invalid release, repository, or publisher namespace")
	}
	if !lowerHex(revision, 40) || !lowerHex(digest, 64) {
		panic("use a full Git commit and a SHA-256 digest")
	}
	if reviewer == "" || reviewer == publisher {
		panic("choose a different reviewer wallet")
	}
	key := publisher.String() + "/" + release
	if usedReleases[key] {
		panic("this publisher already recorded that release")
	}
	usedReleases[key] = true
	receipts = append(receipts, receipt{
		release: release, pkgPath: pkgPath, repository: repository, revision: revision,
		publisher: publisher, reviewer: reviewer, expected: digest, published: runtime.ChainHeight(),
	})
	return len(receipts)
}

// Review signs one observation for the release. The realm derives the result.
func Review(cur realm, id int, observed string) string {
	if id < 1 || id > len(receipts) {
		panic("receipt does not exist")
	}
	r := &receipts[id-1]
	caller := cur.Previous()
	if caller.PkgPath() != "" || caller.Address() != r.reviewer {
		panic("only the designated reviewer wallet can review")
	}
	if r.observed != "" {
		panic("this receipt already has a signed review")
	}
	if !lowerHex(observed, 64) {
		panic("use a SHA-256 digest")
	}
	r.observed = observed
	r.reviewed = runtime.ChainHeight()
	return status(*r)
}

func ReceiptCount() int {
	return len(receipts)
}

func Status(id int) string {
	if id < 1 || id > len(receipts) {
		return "unknown"
	}
	return status(receipts[id-1])
}

func status(r receipt) string {
	if r.observed == "" {
		return "pending"
	}
	if r.observed == r.expected {
		return "match"
	}
	return "mismatch"
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderIndex()
	}
	if !strings.HasPrefix(path, "receipt/") {
		return "# Receipt not found\n\nOpen the Deploy Receipt index to find a release."
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "receipt/"))
	if err != nil || id < 1 || id > len(receipts) {
		return "# Receipt not found\n\nOpen the Deploy Receipt index to find a release."
	}
	return renderReceipt(id, receipts[id-1])
}

func renderIndex() string {
	title := "# Deploy Receipt\n\nSigned source checks for Gno.land releases.\n\n"
	if len(receipts) == 0 {
		return title + "A publisher can record a source digest and designate a reviewer with the Publish method."
	}
	linkBase := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	out := title + "## Recent receipts\n\n"
	for index := len(receipts); index > 0 && index > len(receipts)-12; index-- {
		r := receipts[index-1]
		id := strconv.Itoa(index)
		out += "- [" + r.release + " · receipt " + id + "](" + linkBase + ":receipt/" + id + ") · **" + status(r) + "**\n"
	}
	return out + "\nReviews record the digest observed by the designated wallet. Anyone can reproduce the source comparison with the project CLI."
}

func renderReceipt(id int, r receipt) string {
	out := "# " + r.release + "\n\n**" + strings.ToUpper(status(r)) + "** · Receipt " + strconv.Itoa(id) + "\n\n"
	out += "## Release\n\n"
	out += "- [Deployed package](" + strings.TrimPrefix(r.pkgPath, "gno.land") + ")\n"
	out += "- [Git commit](https://github.com/" + r.repository + "/tree/" + r.revision + ")\n"
	out += "- Publisher: " + r.publisher.String() + "\n"
	out += "- Published at block " + strconv.FormatInt(r.published, 10) + "\n\n"
	out += "## Source comparison\n\n"
	out += "Expected SHA-256\n\n" + "~~~\n" + r.expected + "\n~~~\n\n"
	out += "Reviewer: " + r.reviewer.String() + "\n\n"
	if r.observed == "" {
		return out + "Waiting for the designated reviewer to sign an observation."
	}
	return out + "Observed SHA-256 at block " + strconv.FormatInt(r.reviewed, 10) + "\n\n~~~\n" + r.observed + "\n~~~"
}

func sameNamespace(path string, publisher address) bool {
	if len(path) > 256 {
		return false
	}
	parts := strings.Split(path, "/")
	if len(parts) < 4 || parts[0] != "gno.land" || (parts[1] != "r" && parts[1] != "p") || parts[2] != publisher.String() {
		return false
	}
	for _, segment := range parts[3:] {
		if !plainName(segment, 64) {
			return false
		}
	}
	return true
}

func repositoryName(repository string) bool {
	parts := strings.Split(repository, "/")
	return len(parts) == 2 && plainName(parts[0], 64) && plainName(parts[1], 100)
}

func plainName(name string, max int) bool {
	if len(name) == 0 || len(name) > max || strings.Contains(name, "..") {
		return false
	}
	for _, c := range name {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' {
			continue
		}
		return false
	}
	return name[0] != '.'
}

func lowerHex(value string, digits int) bool {
	if len(value) != digits {
		return false
	}
	for _, c := range value {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}
