// Package footfall is an on-chain registry of usage snapshots for Gno.land
// realms: product analytics that live where the product lives.
//
// A realm owner registers their realm. An attestor (the Footfall collector)
// reads the realm's call history from the public tx-indexer, computes calls,
// unique callers, active users, week-1 retention and the organic share, and
// publishes a snapshot here with the exact block range it was computed from.
// Anyone can rerun the open-source collector on that range and check it.
//
// Other realms can read the latest numbers with Latest or Badge, so a
// project can show live, verifiable traction on its own page.
package footfall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

// MaxSnapshots is how many snapshots each project keeps (one a week is a year).
const MaxSnapshots = 52

const (
	EventRegistered  = "FootfallRegistered"
	EventAttested    = "FootfallAttested"
	EventAttestorSet = "FootfallAttestorSet"
)

// Snapshot is one measurement of a realm over a block range.
// Ratios are stored in permille (0 to 1000) to stay integer.
type Snapshot struct {
	FromHeight   int64
	ToHeight     int64
	Date         string // UTC day the range ends, YYYY-MM-DD
	Calls        int64
	Users        int64 // unique callers in the range
	WAU          int64 // active in the last 7 days of the range
	MAU          int64 // active in the last 30 days of the range
	OrganicUsers int64 // users that are not the team or wallets it funded
	OrganicShare int64 // permille of calls made by organic users
	RetentionW1  int64 // permille of a weekly cohort that came back the next week
	Top1Share    int64 // permille of calls made by the single busiest wallet
	TopFuncs     string
	Method       string // collector version, network and team list: what it takes to recompute
	Attestor     address
}

// Project is a registered realm and its history.
type Project struct {
	Path       string
	Registrant address
	Height     int64 // block height of registration
	Snapshots  []Snapshot
}

var (
	projects  avl.Tree // realm path -> *Project
	attestors avl.Tree // address string -> true
	admin     = ownable.NewWithAddress(Admin)
)

// Register adds a realm to Footfall. Anyone can register any realm path;
// the numbers come from the chain, not from the registrant.
func Register(cur realm, path string) {
	path = strings.TrimSpace(path)
	if err := validatePath(path); err != "" {
		panic(err)
	}
	if projects.Has(path) {
		panic("already registered: " + path)
	}
	caller := cur.Previous().Address()
	projects.Set(path, &Project{
		Path:       path,
		Registrant: caller,
		Height:     runtime.ChainHeight(),
	})
	chain.Emit(EventRegistered, "path", path, "by", caller.String())
}

// Attest publishes a snapshot for a registered realm. Only attestors can call it.
// Arguments mirror the collector's output, in the same order.
func Attest(
	cur realm,
	path string,
	fromHeight, toHeight int64,
	date string,
	calls, users, wau, mau, organicUsers int64,
	organicShare, retentionW1, top1Share int64,
	topFuncs, method string,
) {
	caller := cur.Previous().Address()
	if !IsAttestor(caller) {
		panic("not an attestor: " + caller.String())
	}
	p := mustProject(path)
	if fromHeight <= 0 || toHeight < fromHeight {
		panic("invalid block range")
	}
	if n := len(p.Snapshots); n > 0 && toHeight <= p.Snapshots[n-1].ToHeight {
		panic("snapshot must end after the previous one")
	}
	if len(date) != 10 {
		panic("date must be YYYY-MM-DD")
	}
	for _, v := range []int64{calls, users, wau, mau, organicUsers} {
		if v < 0 {
			panic("counts cannot be negative")
		}
	}
	if users > calls || wau > users || mau > users || organicUsers > users {
		panic("inconsistent counts")
	}
	for _, v := range []int64{organicShare, retentionW1, top1Share} {
		if v < 0 || v > 1000 {
			panic("ratios are permille, 0 to 1000")
		}
	}
	if len(topFuncs) > 300 || len(method) > 300 {
		panic("topFuncs and method are limited to 300 bytes")
	}
	if strings.ContainsAny(topFuncs+method, "|<>`\n") {
		panic("invalid characters in topFuncs or method")
	}

	p.Snapshots = append(p.Snapshots, Snapshot{
		FromHeight:   fromHeight,
		ToHeight:     toHeight,
		Date:         date,
		Calls:        calls,
		Users:        users,
		WAU:          wau,
		MAU:          mau,
		OrganicUsers: organicUsers,
		OrganicShare: organicShare,
		RetentionW1:  retentionW1,
		Top1Share:    top1Share,
		TopFuncs:     topFuncs,
		Method:       method,
		Attestor:     caller,
	})
	if len(p.Snapshots) > MaxSnapshots {
		p.Snapshots = p.Snapshots[len(p.Snapshots)-MaxSnapshots:]
	}
	chain.Emit(EventAttested,
		"path", path,
		"to", strconv.FormatInt(toHeight, 10),
		"users", strconv.FormatInt(users, 10),
		"mau", strconv.FormatInt(mau, 10),
	)
}

// SetAttestor adds or removes an attestor. Admin only.
func SetAttestor(cur realm, addr address, allowed bool) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	if allowed {
		attestors.Set(addr.String(), true)
	} else {
		attestors.Remove(addr.String())
	}
	chain.Emit(EventAttestorSet, "addr", addr.String(), "allowed", strconv.FormatBool(allowed))
}

// TransferAdmin hands the admin role to another address. Admin only.
func TransferAdmin(cur realm, newAdmin address) {
	if err := admin.TransferOwnership(0, cur, newAdmin); err != nil {
		panic(err)
	}
}

// IsAttestor reports whether addr may publish snapshots. The admin always may.
func IsAttestor(addr address) bool {
	return admin.OwnedBy(addr) || attestors.Has(addr.String())
}

// IsRegistered reports whether a realm path is registered.
func IsRegistered(path string) bool {
	return projects.Has(path)
}

// Latest returns the newest snapshot of a realm. Other realms can call it
// to show their own traction.
func Latest(path string) (Snapshot, bool) {
	v := projects.Get(path)
	if v == nil {
		return Snapshot{}, false
	}
	p := v.(*Project)
	if len(p.Snapshots) == 0 {
		return Snapshot{}, false
	}
	return p.Snapshots[len(p.Snapshots)-1], true
}

// History returns up to n newest snapshots of a realm, oldest first.
func History(path string, n int) []Snapshot {
	v := projects.Get(path)
	if v == nil || n <= 0 {
		return nil
	}
	s := v.(*Project).Snapshots
	if n < len(s) {
		s = s[len(s)-n:]
	}
	out := make([]Snapshot, len(s))
	copy(out, s)
	return out
}

// Badge returns a one-line Markdown badge with the latest numbers of a realm,
// ready to embed in another realm's Render.
func Badge(path string) string {
	s, ok := Latest(path)
	if !ok {
		return "Footfall: no data yet"
	}
	return "Footfall: **" + fmtInt(s.Users) + "** users, **" + fmtInt(s.MAU) +
		"** monthly active, **" + fmtInt(s.Calls) + "** calls (" + s.Date + ", blocks " +
		fmtInt(s.FromHeight) + " to " + fmtInt(s.ToHeight) + ")"
}

// Count returns how many realms are registered.
func Count() int {
	return projects.Size()
}

func mustProject(path string) *Project {
	v := projects.Get(path)
	if v == nil {
		panic("not registered: " + path)
	}
	return v.(*Project)
}

func validatePath(path string) string {
	if !strings.HasPrefix(path, "gno.land/r/") {
		return "path must start with gno.land/r/"
	}
	if len(path) > 200 {
		return "path too long"
	}
	if strings.ContainsAny(path, " \t\n|<>()[]`*") {
		return "invalid characters in path"
	}
	parts := strings.Split(path, "/")
	if len(parts) < 4 {
		return "path must include a namespace and a name"
	}
	for _, part := range parts {
		if part == "" {
			return "empty path segment"
		}
	}
	return ""
}
