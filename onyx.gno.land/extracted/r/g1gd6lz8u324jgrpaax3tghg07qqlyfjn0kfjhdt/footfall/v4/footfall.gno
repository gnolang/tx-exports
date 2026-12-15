// Package footfall is an on-chain registry of usage snapshots for Gno.land
// realms: product analytics that live where the product lives.
//
// The Footfall collector reads a realm's call history from the public
// tx-indexer, computes calls, unique callers, active users, week-1 retention
// and the organic share, and publishes a snapshot here. Each snapshot stores
// the exact block range, the method, and a SHA-256 hash of the input it was
// computed from, so anyone can rerun the collector, compare the hash, and file
// a dispute on-chain if it does not match.
//
// The realm owner declares the team wallets on-chain with SetTeam, so the
// "organic" numbers exclude what the owner says is theirs, in public.
//
// Other realms read the numbers with Latest, History or Badge to show live,
// verifiable traction on their own page.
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

// NA marks a ratio or count that could not be measured (for example week-1
// retention before a realm has two weeks of users, or the organic share of a
// realm whose team is not declared).
const NA = -1

const (
	maxTeam     = 20
	maxDisputes = 10
	maxConfirms = 20
	maxProjects = 500
	maxPerOwner = 10 // realms a namespace owner can register without an attestor
)

const (
	EventRegistered  = "FootfallRegistered"
	EventAttested    = "FootfallAttested"
	EventAttestorSet = "FootfallAttestorSet"
	EventTeamSet     = "FootfallTeamSet"
	EventDisputed    = "FootfallDisputed"
	EventRevoked     = "FootfallRevoked"
	EventConfirmed   = "FootfallConfirmed"
	EventUnregistered = "FootfallUnregistered"
)

// Objection is a public dispute filed against a snapshot.
type Objection struct {
	By     address
	Height int64
	Reason string
}

// Snapshot is one measurement of a realm over a block range.
// Ratios are stored in permille (0 to 1000) to stay integer; NA means not measured.
type Snapshot struct {
	FromHeight   int64
	ToHeight     int64
	Date         string // UTC day the range ends, YYYY-MM-DD
	Calls        int64
	Users        int64 // unique callers in the range
	WAU          int64 // active in the last 7 days of the range
	MAU          int64 // active in the last 30 days of the range
	OrganicUsers int64 // users that are not the team or wallets it funded, or NA
	OrganicMAU   int64 // organic users active in the last 30 days, or NA
	OrganicShare int64 // permille of calls made by organic users, or NA
	RetentionW1  int64 // permille of a weekly cohort that came back the next week, or NA
	Top1Share    int64 // permille of calls made by the single busiest wallet
	TopFuncs     string // "Func:calls:callers,..." sorted by calls
	Method       string // collector version and options: what it takes to recompute
	DataHash     string // hex SHA-256 of the collector's canonical input
	Team         string // the team declared when it was attested, so verify can recompute it later
	Attestor     address
	SelfReported bool // attested by the realm's own namespace owner, not by an attestor
	Revoked      bool
	Disputes     []Objection
	Confirmed    []address // wallets that recomputed it and got the same hash
}

// Project is a registered realm on a network, with its team and history.
type Project struct {
	Network    string // where the realm lives: "onyx", "mainnet"
	Path       string
	Registrant address
	Height     int64  // block height of registration
	Team       string // comma-separated team wallets, declared on-chain by the owner
	TeamBy     address
	Snapshots  []Snapshot
}

// Key is how a project is addressed: "network:path".
func (p *Project) Key() string { return p.Network + ":" + p.Path }

var (
	projects  avl.Tree // "network:path" -> *Project
	attestors avl.Tree // address string -> true
	admin     = ownable.NewWithAddress(Admin)
)

// Register adds a realm to Footfall. Attestors can register any realm; on the
// home network a namespace owner can register realms under their namespace.
func Register(cur realm, network, path string) {
	caller := cur.Previous().Address()
	network, path = strings.TrimSpace(network), strings.TrimSpace(path)
	if err := validateNetwork(network); err != "" {
		panic(err)
	}
	if err := validatePath(path); err != "" {
		panic(err)
	}
	if !IsAttestor(caller) && !(network == HomeNetwork && ownsNamespace(caller, path)) {
		panic("only an attestor or the namespace owner can register " + path)
	}
	k := network + ":" + path
	if projects.Has(k) {
		panic("already registered: " + k)
	}
	if !IsAttestor(caller) && registeredBy(caller) >= maxPerOwner {
		panic("a namespace owner can register at most 10 realms")
	}
	if projects.Size() >= maxProjects {
		panic("registry is full")
	}
	projects.Set(k, &Project{
		Network:    network,
		Path:       path,
		Registrant: caller,
		Height:     runtime.ChainHeight(),
	})
	chain.Emit(EventRegistered, "key", k, "by", caller.String())
}

// SetTeam declares the team wallets of a realm, comma-separated, up to 20.
// The collector excludes them, and wallets they funded, from the organic
// numbers. Callable by the namespace owner (home network) or an attestor.
func SetTeam(cur realm, network, path, wallets string) {
	caller := cur.Previous().Address()
	p := mustProject(network + ":" + path)
	owner := network == HomeNetwork && ownsNamespace(caller, path)
	if !IsAttestor(caller) && !owner {
		panic("only an attestor or the namespace owner can set the team of " + path)
	}
	// once the namespace owner has declared the team, only the owner changes it
	if !owner && p.TeamBy != "" && network == HomeNetwork && ownsNamespace(p.TeamBy, path) {
		panic("the namespace owner declared this team; only the owner can change it")
	}
	var clean []string
	seen := map[string]bool{}
	for _, w := range strings.Split(wallets, ",") {
		w = strings.TrimSpace(w)
		if w == "" || seen[w] {
			continue
		}
		if !address(w).IsValid() {
			panic("invalid address: " + w)
		}
		seen[w] = true
		clean = append(clean, w)
	}
	if len(clean) > maxTeam {
		panic("at most 20 team wallets")
	}
	p.Team = strings.Join(clean, ",")
	p.TeamBy = caller
	chain.Emit(EventTeamSet, "key", p.Key(), "wallets", strconv.Itoa(len(clean)))
}

// Attest publishes a snapshot for a registered realm. Only attestors can call it.
// Arguments mirror the collector's output, in the same order.
func Attest(
	cur realm,
	network, path string,
	fromHeight, toHeight int64,
	date string,
	calls, users, wau, mau, organicUsers, organicMAU int64,
	organicShare, retentionW1, top1Share int64,
	topFuncs, method, dataHash string,
) {
	caller := cur.Previous().Address()
	// the owner of an address namespace can publish its own numbers; the page
	// marks them self-reported, and verify, Confirm and Dispute work the same
	self := !IsAttestor(caller)
	if self && !(network == HomeNetwork && ownsNamespace(caller, path)) {
		panic("only an attestor or the namespace owner can attest " + path)
	}
	p := mustProject(network + ":" + path)
	// once an attestor measures a realm, the owner can no longer add its own
	// snapshots, so self-reported ones can never evict or block attested ones
	if self && attestedOnce(p) {
		panic("an attestor measures this realm now; self-reported snapshots are closed")
	}
	if fromHeight <= 0 || toHeight < fromHeight {
		panic("invalid block range")
	}
	if network == HomeNetwork && toHeight > runtime.ChainHeight() {
		panic("block range ends in the future")
	}
	// a revoked snapshot does not block its corrected replacement
	if last, ok := latestOf(p); ok && toHeight <= last.ToHeight {
		panic("snapshot must end after the previous one")
	}
	if !validDate(date) {
		panic("date must be YYYY-MM-DD")
	}
	for _, v := range []int64{calls, users, wau, mau} {
		if v < 0 {
			panic("counts cannot be negative")
		}
	}
	if users > calls || mau > users || wau > mau {
		panic("inconsistent counts")
	}
	if organicUsers < NA || organicUsers > users || organicMAU < NA || organicMAU > mau ||
		(organicUsers == NA) != (organicMAU == NA) {
		panic("inconsistent organic counts")
	}
	if (organicShare == NA) != (organicUsers == NA) {
		panic("inconsistent organic counts")
	}
	for _, v := range []int64{organicShare, retentionW1} {
		if v < NA || v > 1000 {
			panic("ratios are permille, 0 to 1000, or NA")
		}
	}
	if top1Share < 0 || top1Share > 1000 {
		panic("ratios are permille, 0 to 1000, or NA")
	}
	if calls == 0 && (users != 0 || top1Share != 0) {
		panic("inconsistent counts")
	}
	if len(topFuncs) > 300 || len(method) > 300 {
		panic("topFuncs and method are limited to 300 bytes")
	}
	if !safeText(topFuncs) || !safeText(method) {
		panic("invalid characters in topFuncs or method")
	}
	if !validHash(dataHash) {
		panic("dataHash must be 64 lowercase hex characters")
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
		OrganicMAU:   organicMAU,
		OrganicShare: organicShare,
		RetentionW1:  retentionW1,
		Top1Share:    top1Share,
		TopFuncs:     topFuncs,
		Method:       method,
		DataHash:     dataHash,
		Team:         p.Team,
		Attestor:     caller,
		SelfReported: self,
	})
	if len(p.Snapshots) > MaxSnapshots {
		p.Snapshots = p.Snapshots[len(p.Snapshots)-MaxSnapshots:]
	}
	chain.Emit(EventAttested,
		"key", p.Key(),
		"to", strconv.FormatInt(toHeight, 10),
		"users", strconv.FormatInt(users, 10),
		"mau", strconv.FormatInt(mau, 10),
		"hash", dataHash,
	)
}

// Dispute files a public objection to the snapshot of a realm that ends at
// toHeight. Anyone can dispute; the objection shows on the realm's page.
func Dispute(cur realm, network, path string, toHeight int64, reason string) {
	caller := cur.Previous().Address()
	p := mustProject(network + ":" + path)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 || !safeText(reason) || strings.Contains(reason, "://") {
		panic("reason must be 1 to 200 characters, no markdown or links")
	}
	i := snapshotIndex(p, toHeight)
	if len(p.Snapshots[i].Disputes) >= maxDisputes {
		panic("too many disputes on this snapshot")
	}
	for _, d := range p.Snapshots[i].Disputes {
		if d.By == caller {
			panic("one dispute per address per snapshot")
		}
	}
	p.Snapshots[i].Disputes = append(p.Snapshots[i].Disputes, Objection{
		By: caller, Height: runtime.ChainHeight(), Reason: reason,
	})
	chain.Emit(EventDisputed, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10), "by", caller.String())
}

// Confirm records that the caller recomputed the snapshot that ends at
// toHeight (footfall.py verify) and got the same input hash. Anyone but the
// attestor can confirm, once per snapshot; the page shows how many did.
func Confirm(cur realm, network, path string, toHeight int64, dataHash string) {
	caller := cur.Previous().Address()
	p := mustProject(network + ":" + path)
	i := snapshotIndex(p, toHeight)
	s := p.Snapshots[i]
	if s.Revoked {
		panic("this snapshot was revoked")
	}
	if dataHash != s.DataHash {
		panic("hash does not match this snapshot: file a Dispute instead")
	}
	if caller == s.Attestor || caller == p.Registrant || namespaceAddress(p.Path) == caller ||
		strings.Contains(","+s.Team+",", ","+caller.String()+",") {
		panic("the attestor, the owner and the team cannot confirm this snapshot")
	}
	if len(s.Confirmed) >= maxConfirms {
		panic("this snapshot has enough confirmations")
	}
	for _, a := range s.Confirmed {
		if a == caller {
			panic("already confirmed by this address")
		}
	}
	p.Snapshots[i].Confirmed = append(p.Snapshots[i].Confirmed, caller)
	chain.Emit(EventConfirmed, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10), "by", caller.String())
}

// SnapshotTeam returns the team a snapshot was computed with, as declared
// when it was attested. The namespace owner of an address namespace is always
// team too, and is not repeated here.
func SnapshotTeam(network, path string, toHeight int64) string {
	p := mustProject(network + ":" + path)
	return p.Snapshots[snapshotIndex(p, toHeight)].Team
}

// Unregister removes a realm and its history. Admin only, for spam and
// mistakes; the events of its snapshots stay on-chain.
func Unregister(cur realm, network, path string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	k := network + ":" + path
	mustProject(k)
	projects.Remove(k)
	chain.Emit(EventUnregistered, "key", k)
}

// Revoke marks a snapshot as withdrawn. It stays visible, struck out. Admin only.
func Revoke(cur realm, network, path string, toHeight int64) {
	admin.AssertOwnedBy(cur.Previous().Address())
	p := mustProject(network + ":" + path)
	i := snapshotIndex(p, toHeight)
	p.Snapshots[i].Revoked = true
	chain.Emit(EventRevoked, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10))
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

// IsRegistered reports whether a realm is registered on a network.
func IsRegistered(network, path string) bool {
	return projects.Has(network + ":" + path)
}

// Team returns the declared team wallets of a realm, comma-separated.
func Team(network, path string) string {
	v := projects.Get(network + ":" + path)
	if v == nil {
		return ""
	}
	return v.(*Project).Team
}

// Latest returns the newest snapshot of a realm that is not revoked.
func Latest(network, path string) (Snapshot, bool) {
	v := projects.Get(network + ":" + path)
	if v == nil {
		return Snapshot{}, false
	}
	return latestOf(v.(*Project))
}

// History returns up to n newest snapshots of a realm, oldest first.
func History(network, path string, n int) []Snapshot {
	v := projects.Get(network + ":" + path)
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

// MAUs returns the monthly active users of up to n newest snapshots, oldest
// first, as plain numbers: handy for trend lines in other realms.
func MAUs(network, path string, n int) []int64 {
	var out []int64
	for _, s := range History(network, path, n) {
		if !s.Revoked {
			out = append(out, s.MAU)
		}
	}
	return out
}

// SnapshotLine returns the snapshot of a realm that ends at toHeight as one
// line of space-separated fields, for the collector's verify command:
// from to calls users wau mau organicUsers organicMAU organicShare retentionW1 top1Share dataHash revoked
func SnapshotLine(network, path string, toHeight int64) string {
	p := mustProject(network + ":" + path)
	s := p.Snapshots[snapshotIndex(p, toHeight)]
	f := []int64{s.FromHeight, s.ToHeight, s.Calls, s.Users, s.WAU, s.MAU, s.OrganicUsers,
		s.OrganicMAU, s.OrganicShare, s.RetentionW1, s.Top1Share}
	parts := make([]string, 0, len(f)+2)
	for _, v := range f {
		parts = append(parts, strconv.FormatInt(v, 10))
	}
	parts = append(parts, s.DataHash, strconv.FormatBool(s.Revoked))
	return strings.Join(parts, " ")
}

// SnapshotMethod returns the method string of the snapshot that ends at
// toHeight: collector version, window, funding mode and a hash of the team it
// used. verify reads it to recompute with the same options.
func SnapshotMethod(network, path string, toHeight int64) string {
	p := mustProject(network + ":" + path)
	return p.Snapshots[snapshotIndex(p, toHeight)].Method
}

// Badge returns a one-line Markdown badge with the latest numbers of a realm
// on this network, ready to embed in another realm's Render.
func Badge(path string) string {
	return BadgeOn(HomeNetwork, path)
}

// BadgeOn is Badge for a realm on another network.
func BadgeOn(network, path string) string {
	s, ok := Latest(network, path)
	if !ok {
		return "Footfall: no data yet"
	}
	out := "Footfall: **" + fmtInt(s.MAU) + "** monthly active"
	if s.OrganicMAU != NA {
		out += " (**" + fmtInt(s.OrganicMAU) + "** organic)"
	}
	out += ", **" + fmtInt(s.Calls) + "** calls"
	if s.RetentionW1 != NA {
		out += ", **" + fmtPermille(s.RetentionW1) + "** come back"
	}
	out += ", as of " + s.Date + ", blocks " + fmtInt(s.FromHeight) + " to " + fmtInt(s.ToHeight)
	if s.SelfReported {
		out += ", self-reported"
	}
	return out
}

// Count returns how many realms are registered.
func Count() int {
	return projects.Size()
}

func latestOf(p *Project) (Snapshot, bool) {
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		if !p.Snapshots[i].Revoked {
			return p.Snapshots[i], true
		}
	}
	return Snapshot{}, false
}

func snapshotIndex(p *Project, toHeight int64) int {
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		if p.Snapshots[i].ToHeight == toHeight {
			return i
		}
	}
	panic("no snapshot ends at block " + strconv.FormatInt(toHeight, 10))
}

func mustProject(k string) *Project {
	v := projects.Get(k)
	if v == nil {
		panic("not registered: " + k)
	}
	return v.(*Project)
}

// ownsNamespace reports whether addr owns the address namespace of path,
// as in gno.land/r/<addr>/....
func attestedOnce(p *Project) bool {
	for _, s := range p.Snapshots {
		if !s.SelfReported {
			return true
		}
	}
	return false
}

func registeredBy(addr address) int {
	n := 0
	projects.Iterate("", "", func(_ string, v any) bool {
		if v.(*Project).Registrant == addr {
			n++
		}
		return false
	})
	return n
}

// namespaceAddress returns the address that owns an address namespace
// (gno.land/r/g1.../app), or "" for named namespaces like gno.land/r/gnoswap.
func namespaceAddress(path string) address {
	parts := strings.Split(path, "/")
	if len(parts) >= 4 && address(parts[2]).IsValid() {
		return address(parts[2])
	}
	return ""
}

func ownsNamespace(addr address, path string) bool {
	parts := strings.Split(path, "/")
	return len(parts) >= 4 && parts[2] == addr.String()
}

func validateNetwork(n string) string {
	if n == "" || len(n) > 20 {
		return "network must be 1 to 20 characters"
	}
	for _, c := range n {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return "network must be lowercase letters, digits or -"
		}
	}
	return ""
}

func validatePath(path string) string {
	if !strings.HasPrefix(path, "gno.land/r/") {
		return "path must start with gno.land/r/"
	}
	if len(path) > 200 {
		return "path too long"
	}
	for _, c := range path {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == '/' || c == '_' || c == '-' || c == '.') {
			return "invalid characters in path"
		}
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

func validDate(d string) bool {
	if len(d) != 10 || d[4] != '-' || d[7] != '-' {
		return false
	}
	for i, c := range d {
		if i == 4 || i == 7 {
			continue
		}
		if c < '0' || c > '9' {
			return false
		}
	}
	m, _ := strconv.Atoi(d[5:7])
	day, _ := strconv.Atoi(d[8:10])
	return m >= 1 && m <= 12 && day >= 1 && day <= 31
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// safeText rejects characters that could break the Markdown tables and links.
func safeText(s string) bool {
	return !strings.ContainsAny(s, "|<>`[]()*\\\n\r")
}
