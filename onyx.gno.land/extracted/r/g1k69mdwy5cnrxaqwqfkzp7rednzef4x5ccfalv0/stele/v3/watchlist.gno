package stele

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

const (
	maxWatchlistName    = 64
	maxWatchlistTargets = 20
	minWatchMinutes     = 60
	maxWatchMinutes     = 7 * 24 * 60
)

// watchlists holds every watchlist by id. Ids start at 1 and are never removed.
var watchlists = avl.NewTree()

// Watchlist is a set of pages checked every EveryMinutes and X accounts whose
// posts can be tracked. Its pot pays the witnesses of each certified receipt of
// its pages.
type Watchlist struct {
	ID           uint64
	Name         string
	Creator      address
	EveryMinutes int
	Pot          int64    // ugnot left to pay receipts.
	Pages        []uint64 // capture ids, one page capture per page target.
	Accounts     []string // X handles, lowercase.
}

// CreateWatchlist creates a watchlist and opens a page capture for each page
// target. targets holds one target per line: a page URL or an X account
// (https://x.com/<handle>). The ugnot sent with the call starts the pot and
// must cover one receipt per target, so a list costs at least what the same
// captures would. Returns the watchlist id.
func CreateWatchlist(cur realm, name string, targets string, everyMinutes int) uint64 {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("watchlist creation requires a direct wallet call")
	}
	validateWatchlistName(name)
	if everyMinutes < minWatchMinutes || everyMinutes > maxWatchMinutes || everyMinutes%5 != 0 {
		panic("everyMinutes must be a multiple of 5 between 60 and 10080")
	}
	pages, accounts := parseWatchlistTargets(targets)
	sent := unsafe.OriginSend()
	minPot := minCapturePrice * int64(len(pages)+len(accounts))
	if len(sent) != 1 || sent[0].Denom != captureEscrowDenom || sent[0].Amount < minPot {
		panic("send at least the minimum capture price in ugnot for each target")
	}
	runtime.AssertOriginCall()

	list := &Watchlist{
		ID:           uint64(watchlists.Size()) + 1,
		Name:         name,
		Creator:      caller.Address(),
		EveryMinutes: everyMinutes,
		Pot:          sent[0].Amount,
		Accounts:     accounts,
	}
	start := nextWindowStart(time.Now().Unix())
	for _, page := range pages {
		id := uint64(captures.Size()) + 1
		captures.Set(captureKey(id), &CaptureRecord{
			ID:           id,
			Kind:         "page",
			URL:          page,
			EveryMinutes: everyMinutes,
			StartWindow:  start,
			Requester:    caller.Address(),
			ListID:       list.ID,
		})
		list.Pages = append(list.Pages, id)
		chain.Emit("CaptureRequested",
			"id", strconv.FormatUint(id, 10),
			"url", page,
			"windowStart", strconv.FormatInt(start, 10),
		)
	}
	watchlists.Set(captureKey(list.ID), list)
	chain.Emit("WatchlistCreated",
		"listID", strconv.FormatUint(list.ID, 10),
		"pages", strconv.Itoa(len(pages)),
		"accounts", strconv.Itoa(len(accounts)),
		"everyMinutes", strconv.Itoa(everyMinutes),
		"pot", strconv.FormatInt(list.Pot, 10),
	)
	return list.ID
}

// Fund adds the ugnot sent with the call to the pot of a watchlist. Anyone may
// fund any watchlist. The pot cannot be withdrawn: it only pays witnesses.
func Fund(cur realm, listID uint64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("funding requires a direct wallet call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != captureEscrowDenom || sent[0].Amount <= 0 {
		panic("send a positive amount of ugnot")
	}
	list := getWatchlist(listID)
	runtime.AssertOriginCall()

	list.Pot += sent[0].Amount
	chain.Emit("WatchlistFunded",
		"listID", strconv.FormatUint(listID, 10),
		"amount", strconv.FormatInt(sent[0].Amount, 10),
		"funder", caller.Address().String(),
	)
}

// GetWatchlist returns a copy of a watchlist. false means it does not exist.
func GetWatchlist(listID uint64) (Watchlist, bool) {
	list, ok := watchlists.Get(captureKey(listID)).(*Watchlist)
	if !ok {
		return Watchlist{}, false
	}
	out := *list
	out.Pages = append([]uint64(nil), list.Pages...)
	out.Accounts = append([]string(nil), list.Accounts...)
	return out, true
}

// payFromPot moves the receipt price from the pot of a watchlist capture into
// its escrow, while the pot holds that much, so the receipt pays its signers.
func payFromPot(record *CaptureRecord) {
	if record.ListID == 0 {
		return
	}
	list := getWatchlist(record.ListID)
	if list.Pot < minCapturePrice {
		return
	}
	list.Pot -= minCapturePrice
	record.Escrow += minCapturePrice
}

func getWatchlist(listID uint64) *Watchlist {
	list, ok := watchlists.Get(captureKey(listID)).(*Watchlist)
	if !ok {
		panic("unknown watchlist")
	}
	return list
}

func validateWatchlistName(name string) {
	if name == "" || len(name) > maxWatchlistName || !utf8.ValidString(name) {
		panic("name must be valid UTF-8 and 1 to 64 bytes")
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			panic("name must not contain control characters")
		}
	}
}

// parseWatchlistTargets splits targets into page URLs and lowercase X handles.
// Empty lines are ignored and a trailing carriage return is dropped.
func parseWatchlistTargets(targets string) (pages []string, accounts []string) {
	seen := map[string]bool{}
	for _, line := range strings.Split(targets, "\n") {
		line = strings.TrimSuffix(line, "\r")
		if line == "" {
			continue
		}
		if len(pages)+len(accounts) == maxWatchlistTargets {
			panic("a watchlist has at most 20 targets")
		}
		target := line
		if handle, ok := xAccountHandle(line); ok {
			target = "x:" + handle
			accounts = append(accounts, handle)
		} else {
			validateCaptureURL(line)
			if isXHost(line) {
				panic("an X target must be an account, https://x.com/<handle>")
			}
			pages = append(pages, line)
		}
		if seen[target] {
			panic("duplicate target " + strconv.Quote(line))
		}
		seen[target] = true
	}
	if len(pages)+len(accounts) == 0 {
		panic("a watchlist needs at least one target")
	}
	return pages, accounts
}

// xAccountHandle reports whether target is https://x.com/<handle>, with an
// optional trailing slash, and returns the lowercase handle.
func xAccountHandle(target string) (string, bool) {
	u, err := url.Parse(target)
	if err != nil || u.Scheme != "https" || strings.ToLower(u.Host) != "x.com" ||
		u.RawQuery != "" || u.Fragment != "" || u.User != nil {
		return "", false
	}
	handle := strings.TrimSuffix(strings.TrimPrefix(u.Path, "/"), "/")
	if handle == "" || len(handle) > 15 {
		return "", false
	}
	for _, r := range handle {
		if !(r == '_' || r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z') {
			return "", false
		}
	}
	return strings.ToLower(handle), true
}

// isXHost reports whether rawURL is on x.com or twitter.com, where a page
// capture cannot be certified: X posts are tracked with TrackPost.
func isXHost(rawURL string) bool {
	u, err := url.Parse(rawURL)
	if err != nil {
		return false
	}
	host := strings.TrimPrefix(strings.ToLower(u.Hostname()), "www.")
	host = strings.TrimPrefix(host, "mobile.")
	return host == "x.com" || host == "twitter.com"
}
