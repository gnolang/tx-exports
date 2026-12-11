// Package pnyx is the on-chain part of Pnyx: a thin
// subscription registry plus a verifiable archive of digests for GovDAO
// proposals (gno.land/r/gov/dao).
//
// The realm holds no funds and takes no payments. Anyone can subscribe or
// unsubscribe their own address. Only the archiver address may store a
// digest, and only the archiver may hand that role to another address.
// Each digest stores its text and its SHA-256 hex hash, so anyone can
// recompute the hash off chain and check the stored text was not altered.
//
// DEV-KEY DEPLOY staging copy (2026-11-28): this copy deploys under the
// dev key address (g1ymjfurwadae8aa50gewt3330d3gdert5c4up38), so its
// package path is gno.land/r/<DEV_ADDRESS>/pnyx. The canonical repo copy
// still names the Adena address.
package pnyx

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// NOTE (2026-11-28): the subscriber set used to be gno.land/p/nt/addrset/v0,
// but that package is not deployed on Onyx, so the approval check rejected
// the import ("does not compile") and the realm stayed inert. The set is a
// plain map instead; only the stdlib and sanitize (which is on Onyx) are
// imported now.

// Limits keep one digest from eating unbounded storage.
const (
	maxTitleLen   = 200
	maxSummaryLen = 2000
	maxTextLen    = 8000
	maxListCount  = 20
	sha256HexLen  = 64
)

// defaultArchiver is the address that may archive digests until the
// archiver role is handed over with SetArchiver. It is the worker key the
// project runs on; the worker holds it and signs archive transactions
// with it. It is a testnet-only key.
const defaultArchiver = "g1ymjfurwadae8aa50gewt3330d3gdert5c4up38"

// Digest is one archived digest of a GovDAO proposal.
type Digest struct {
	ID         int
	ProposalID int64
	Title      string
	Summary    string
	Text       string
	Hash       string
}

var (
	// subscribers is the subscription registry: a plain map because the
	// addrset package is not deployed on Onyx (see the import note above).
	subscribers  map[address]bool
	archiver     address
	digests      []Digest
	nextDigestID int
)

func init() {
	archiver = address(defaultArchiver)
	subscribers = map[address]bool{}
}

// The caller of a crossing function is cur.Previous(). A direct user
// call is required: a realm calling us would subscribe or archive as its
// own realm address, which is never what a user asked for. The check is
// inlined in each crossing function because Gno only allows cur (or
// cross(rlm)) as the first argument to a crossing function, so a helper
// cannot receive the caller realm as an argument.
func callerIsUser(cur realm) bool {
	return cur.Previous().IsUserCall()
}

// Subscribe adds the caller's own address to the subscription registry.
// Returns true when the address was newly added.
func Subscribe(cur realm) bool {
	if !callerIsUser(cur) {
		panic("only a direct user call is allowed")
	}
	addr := cur.Previous().Address()
	if subscribers[addr] {
		return false
	}
	subscribers[addr] = true
	return true
}

// Unsubscribe removes the caller's own address from the registry.
// Returns true when the address was present.
func Unsubscribe(cur realm) bool {
	if !callerIsUser(cur) {
		panic("only a direct user call is allowed")
	}
	addr := cur.Previous().Address()
	if !subscribers[addr] {
		return false
	}
	delete(subscribers, addr)
	return true
}

// IsSubscribed reports whether addr is in the subscription registry.
func IsSubscribed(addr address) bool {
	return subscribers[addr]
}

// SubscriberCount returns the number of subscribed addresses.
func SubscriberCount() int {
	return len(subscribers)
}

// SubscriberList returns up to count subscribed addresses in sorted
// order, starting at offset. Count is capped so one call cannot ask for
// an unbounded list.
func SubscriberList(offset, count int) []string {
	if count < 0 {
		count = 0
	}
	if count > maxListCount {
		count = maxListCount
	}
	if offset < 0 {
		offset = 0
	}
	addrs := make([]string, 0, len(subscribers))
	for addr := range subscribers {
		addrs = append(addrs, string(addr))
	}
	sort.Strings(addrs)
	if offset >= len(addrs) {
		return []string{}
	}
	end := offset + count
	if end > len(addrs) {
		end = len(addrs)
	}
	return addrs[offset:end]
}

// Archiver returns the address currently allowed to archive digests.
func Archiver() address {
	return archiver
}

// SetArchiver hands the archiver role to newArchiver. Only the current
// archiver may call it, so the role can move to the Adena address (or any
// other address) without redeploying the realm.
func SetArchiver(cur realm, newArchiver address) {
	if !callerIsUser(cur) {
		panic("only a direct user call is allowed")
	}
	if cur.Previous().Address() != archiver {
		panic("only the archiver can hand over the archiver role")
	}
	archiver = newArchiver
}

// ArchiveDigest stores one digest and returns its archive id. Only the
// archiver may call it. The worker computes the SHA-256 hex hash of text
// off chain and passes it in; anyone can recompute it and compare.
func ArchiveDigest(cur realm, proposalID int64, title, summary, text, hash string) int {
	if !callerIsUser(cur) {
		panic("only a direct user call is allowed")
	}
	if cur.Previous().Address() != archiver {
		panic("only the archiver can archive a digest")
	}
	if proposalID < 0 {
		panic("proposal id must be positive")
	}
	if title == "" {
		panic("title must not be empty")
	}
	if len(title) > maxTitleLen {
		panic("title is too long")
	}
	if len(summary) > maxSummaryLen {
		panic("summary is too long")
	}
	if text == "" {
		panic("digest text must not be empty")
	}
	if len(text) > maxTextLen {
		panic("digest text is too long")
	}
	if len(hash) != sha256HexLen {
		panic("hash must be a 64 character SHA-256 hex digest")
	}
	id := nextDigestID
	nextDigestID++
	digests = append(digests, Digest{
		ID:         id,
		ProposalID: proposalID,
		Title:      title,
		Summary:    summary,
		Text:       text,
		Hash:       hash,
	})
	return id
}

// DigestCount returns the number of archived digests.
func DigestCount() int {
	return len(digests)
}

// GetDigest returns the digest with the given archive id.
func GetDigest(id int) Digest {
	if id < 0 || id >= len(digests) {
		panic("digest id out of range")
	}
	return digests[id]
}

// LatestDigests returns up to count archived digests, newest first.
// Count is capped so one call cannot ask for an unbounded list.
func LatestDigests(count int) []Digest {
	if count < 0 {
		count = 0
	}
	if count > maxListCount {
		count = maxListCount
	}
	out := []Digest{}
	for i := len(digests) - 1; i >= 0 && len(out) < count; i-- {
		out = append(out, digests[i])
	}
	return out
}

// Render renders the realm as markdown. The path comes from the URL and
// is attacker-controlled, so nothing from it is ever written raw: ids are
// parsed as numbers and every stored string goes through the sanitizer.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 1 && parts[0] == "" {
		return renderHome()
	}
	switch parts[0] {
	case "digests":
		if len(parts) == 2 {
			return renderDigest(parts[1])
		}
		return renderDigestList()
	case "subscribers":
		return renderSubscribers()
	default:
		return "# Not found\n\nNo page here: " + sanitize.HTMLEscape(path) + "\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Pnyx\n\n")
	b.WriteString("Plain-English digests of GovDAO proposals, archived on chain so anyone can check them.\n\n")
	b.WriteString("Subscribers: " + strconv.Itoa(SubscriberCount()) + "\n\n")
	b.WriteString("Digests archived: " + strconv.Itoa(DigestCount()) + "\n\n")
	latest := LatestDigests(5)
	if len(latest) == 0 {
		b.WriteString("No digests archived yet.\n")
		return b.String()
	}
	b.WriteString("## Latest digests\n\n")
	for _, d := range latest {
		b.WriteString("- Digest #" + strconv.Itoa(d.ID) + " - Prop #" + strconv.FormatInt(d.ProposalID, 10) + " - " + sanitize.InlineText(d.Title) + "\n")
	}
	return b.String()
}

func renderDigestList() string {
	var b strings.Builder
	b.WriteString("# Archived digests\n\n")
	if len(digests) == 0 {
		b.WriteString("No digests archived yet.\n")
		return b.String()
	}
	for _, d := range LatestDigests(maxListCount) {
		b.WriteString("- Digest #" + strconv.Itoa(d.ID) + " - Prop #" + strconv.FormatInt(d.ProposalID, 10) + " - " + sanitize.InlineText(d.Title) + "\n")
	}
	return b.String()
}

func renderDigest(idPart string) string {
	id, err := strconv.Atoi(idPart)
	if err != nil {
		return "# Not found\n\nNo digest with id: " + sanitize.HTMLEscape(idPart) + "\n"
	}
	if id < 0 || id >= len(digests) {
		return "# Not found\n\nNo digest with id: " + strconv.Itoa(id) + "\n"
	}
	d := digests[id]
	var b strings.Builder
	b.WriteString("# Digest #" + strconv.Itoa(d.ID) + " - Prop #" + strconv.FormatInt(d.ProposalID, 10) + "\n\n")
	b.WriteString("## " + sanitize.InlineText(d.Title) + "\n\n")
	b.WriteString(sanitize.Block(d.Summary) + "\n\n")
	b.WriteString(sanitize.Block(d.Text) + "\n\n")
	b.WriteString("SHA-256: " + sanitize.InlineCode(d.Hash) + "\n")
	return b.String()
}

func renderSubscribers() string {
	var b strings.Builder
	b.WriteString("# Subscribers\n\n")
	b.WriteString(strconv.Itoa(SubscriberCount()) + " subscribed addresses.\n\n")
	for _, addr := range SubscriberList(0, maxListCount) {
		b.WriteString("- " + sanitize.InlineCode(addr) + "\n")
	}
	return b.String()
}
