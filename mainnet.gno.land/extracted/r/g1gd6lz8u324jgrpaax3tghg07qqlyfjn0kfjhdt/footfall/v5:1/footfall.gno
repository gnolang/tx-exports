// Package footfall is an on-chain registry of usage snapshots for Gno.land
// realms. Each snapshot holds the usage numbers of one realm over a block
// range, stored on the chain the registry runs on.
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
	maxPerOwner = 10 // realms a namespace owner can register without an attestor
	// minSelfGap is how many blocks a self-reported snapshot must cover past the
	// previous one, so an owner cannot flood the history with tiny ranges
	minSelfGap = 10000
)

const (
	EventRegistered   = "FootfallRegistered"
	EventAttested     = "FootfallAttested"
	EventAttestorSet  = "FootfallAttestorSet"
	EventTeamSet      = "FootfallTeamSet"
	EventDisputed     = "FootfallDisputed"
	EventRevoked      = "FootfallRevoked"
	EventConfirmed    = "FootfallConfirmed"
	EventHidden       = "FootfallHidden"
	EventCoAttested   = "FootfallCoAttested"
	EventDismissed    = "FootfallDismissed"
	EventUnregistered = "FootfallUnregistered"
	EventCapSet       = "FootfallCapSet"
	EventSuspended    = "FootfallSuspended"
	EventReinstated   = "FootfallReinstated"
)

// Objection is a public dispute filed against a snapshot.
type Objection struct {
	By            address
	Height        int64
	Reason        string
	Dismissed     bool // set by the admin, with a public reason; the objection stays visible
	DismissReason string
	Proven        bool // filed by ChallengeTeamWallet after a proof checked here; cannot be dismissed
	ByAttestor    bool // filed by an attestor; with Proven, the only kind that blocks IsEligible
}

// Snapshot is one measurement of a realm over a block range.
// Ratios are stored in permille (0 to 1000) to stay integer; NA means not measured.
type Snapshot struct {
	FromHeight   int64
	ToHeight     int64
	Date         string // UTC day the range ends, YYYY-MM-DD
	Calls        int64
	Users        int64  // unique callers in the range
	WAU          int64  // active in the last 7 days of the range
	MAU          int64  // active in the last 30 days of the range
	OrganicUsers int64  // users that are not the team or wallets it funded, or NA
	OrganicMAU   int64  // organic users active in the last 30 days, or NA
	OrganicShare int64  // permille of calls made by organic users, or NA
	RetentionW1  int64  // permille of a weekly cohort that came back the next week, or NA
	Top1Share    int64  // permille of calls made by the single busiest wallet
	TopFuncs     string // "Func:calls:callers,..." sorted by calls
	Method       string // collector version and options: what it takes to recompute
	DataHash     string // hex SHA-256 of the collector's canonical input
	Team         string // the team declared when it was attested, so verify can recompute it later
	Attestor     address
	SelfReported bool // attested by the realm's own namespace owner, not by an attestor
	Revoked      bool
	Disputes     []Objection
	Confirmed    []address // wallets that say they recomputed it and got the same hash
	CoAttestors  []address // other attestors that published the identical snapshot
	WalletsRoot  string    // Merkle root of the organic monthly-active wallets, see AttachRoot; "" if none
	AttestedAt   int64     // block height on this chain when it was published
}

// Suspension records that a proof caught a snapshot counting a team wallet as
// organic (ChallengeTeamWallet). Every address that signed that snapshot, the
// attestor and any co-signer, can no longer publish snapshots of this realm
// until the admin revokes the snapshot and calls Reinstate. The record stays
// on the realm's page after it is lifted.
type Suspension struct {
	Attestor     address
	ToHeight     int64  // end height of the snapshot the proof caught
	Height       int64  // block of the proof
	Lifted       bool   // set by Reinstate
	LiftedAt     int64  // block of the Reinstate call
	LiftedReason string // the admin's public reason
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
	Hidden     string // non-empty: the admin hid it from the leaderboard, for this reason
	ByOwner    bool   // registered by its namespace owner or itself, so it counts toward the owner caps
	Suspended  []Suspension
}

// Key is how a project is addressed: "network:path".
func (p *Project) Key() string { return p.Network + ":" + p.Path }

var (
	projects  avl.Tree // "network:path" -> *Project
	attestors avl.Tree // address string -> true
	owned     avl.Tree // registrant address -> int: realms it registered without being an attestor
	admin     = ownable.NewWithAddress(Admin)

	// ownerCap is how many realms namespace owners can register in total.
	// Attestors are not counted and never blocked, so filling the owner slots
	// with paths that do not exist cannot close the registry. Admin can raise it.
	ownerCap   = 500
	ownerTotal = 0
)

// Register adds a realm to Footfall. Attestors can register any realm. On the
// home network a realm can also be registered by whoever controls it (see
// controls), so a new realm can register itself from its own init.
func Register(cur realm, network, path string) {
	caller := cur.Previous().Address()
	callerPkg := cur.Previous().PkgPath()
	network, path = strings.TrimSpace(network), strings.TrimSpace(path)
	if err := validateNetwork(network); err != "" {
		panic(err)
	}
	if err := validatePath(path); err != "" {
		panic(err)
	}
	if !IsAttestor(caller) && !controls(network, path, caller, callerPkg) {
		panic("only an attestor or the namespace owner can register " + path)
	}
	k := network + ":" + path
	if projects.Has(k) {
		panic("already registered: " + k)
	}
	byOwner := !IsAttestor(caller)
	if byOwner {
		if ownedBy(caller) >= maxPerOwner {
			panic("a namespace owner can register at most 10 realms")
		}
		if ownerTotal >= ownerCap {
			panic("the slots for realms registered by their owners are full: ask an attestor to register it")
		}
		owned.Set(caller.String(), ownedBy(caller)+1)
		ownerTotal++
	}
	projects.Set(k, &Project{
		Network:    network,
		Path:       path,
		Registrant: caller,
		Height:     runtime.ChainHeight(),
		ByOwner:    byOwner,
	})
	chain.Emit(EventRegistered, "key", k, "by", caller.String())
}

// SetTeam declares the team wallets of a realm, comma-separated, up to 20.
// The collector excludes them, and wallets they funded, from the organic
// numbers. Callable by an attestor or, on the home network, by whoever
// controls the realm (see controls).
func SetTeam(cur realm, network, path, wallets string) {
	caller := cur.Previous().Address()
	network, path = strings.TrimSpace(network), strings.TrimSpace(path)
	p := mustProject(network + ":" + path)
	owner := controls(network, path, caller, cur.Previous().PkgPath())
	if !IsAttestor(caller) && !owner {
		panic("only an attestor or the namespace owner can set the team of " + path)
	}
	// once the namespace owner has declared the team, only the owner changes it
	if !owner && p.TeamBy != "" && network == HomeNetwork &&
		(ownsNamespace(p.TeamBy, path) || p.TeamBy == chain.PackageAddress(path)) {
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
	// a proof caught this address counting a team wallet as organic here: it
	// cannot publish or co-sign this realm until the admin reinstates it
	if isSuspended(p, caller) {
		panic("suspended from attesting this realm after a proven dispute: the admin must revoke that snapshot and call Reinstate")
	}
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
	// a second attestor that recomputed the same range co-signs the snapshot
	// instead of starting a parallel series; any difference is refused
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		s := p.Snapshots[i]
		if s.Revoked || s.ToHeight != toHeight {
			continue
		}
		if self {
			panic("this range is already published")
		}
		if s.SelfReported {
			// an attestor never co-signs or races a self-reported snapshot; the
			// end height is its key, so the attestor picks a different one
			panic("a self-reported snapshot ends at this height: attest a range that ends at another height")
		}
		if s.FromHeight != fromHeight {
			continue
		}
		if s.Attestor == caller || hasAddress(s.CoAttestors, caller) {
			panic("already attested by this address")
		}
		if s.DataHash != dataHash || s.Calls != calls || s.Users != users || s.WAU != wau || s.MAU != mau ||
			s.OrganicUsers != organicUsers || s.OrganicMAU != organicMAU || s.OrganicShare != organicShare ||
			s.RetentionW1 != retentionW1 || s.Top1Share != top1Share {
			panic("differs from the published snapshot for this range: run verify, then file a Dispute")
		}
		p.Snapshots[i].CoAttestors = append(p.Snapshots[i].CoAttestors, caller)
		chain.Emit(EventCoAttested, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10), "by", caller.String())
		return
	}
	// a revoked snapshot does not block its corrected replacement, and a
	// self-reported one never blocks an attestor: the attested series is
	// ordered only against attested snapshots
	if last, ok := latestFrom(p, self); ok && toHeight <= last.ToHeight {
		panic("snapshot must end after the previous one")
	}
	if last, ok := latestFrom(p, true); self && ok && toHeight-last.ToHeight < minSelfGap {
		panic("a self-reported snapshot must end at least 10000 blocks after the previous one")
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

	var at int
	p.Snapshots, at = insertByHeight(p.Snapshots, Snapshot{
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
		AttestedAt:   runtime.ChainHeight(),
	})
	if len(p.Snapshots) > MaxSnapshots {
		p.Snapshots = evictOldest(p.Snapshots, at)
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
// toHeight. Anyone can dispute, and every objection shows on the realm's page.
// Only a dispute filed by an attestor, or one proven on-chain with
// ChallengeTeamWallet, makes IsEligible answer false: a free-text dispute
// from any address cannot veto a payout, so it cannot be used to grief one.
// Up to 10 open free-text disputes per snapshot; attestors are never capped.
func Dispute(cur realm, network, path string, toHeight int64, reason string) {
	caller := cur.Previous().Address()
	p := mustProject(network + ":" + path)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 || !safeText(reason) || strings.Contains(reason, "://") {
		panic("reason must be 1 to 200 characters, no markdown or links")
	}
	i := snapshotIndex(p, toHeight)
	byAttestor := IsAttestor(caller)
	if !byAttestor && openPlainDisputes(p.Snapshots[i]) >= maxDisputes {
		panic("too many open disputes on this snapshot: an attestor or a proof (ChallengeTeamWallet) can still dispute it")
	}
	for _, d := range p.Snapshots[i].Disputes {
		if d.By == caller {
			panic("one dispute per address per snapshot")
		}
	}
	p.Snapshots[i].Disputes = append(p.Snapshots[i].Disputes, Objection{
		By: caller, Height: runtime.ChainHeight(), Reason: reason, ByAttestor: byAttestor,
	})
	chain.Emit(EventDisputed, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10), "by", caller.String())
}

// Confirm records the caller's statement that it ran footfall.py verify on
// the snapshot that ends at toHeight and got the same input hash. The realm
// cannot check that it did: a confirmation is a signed, public statement,
// not a proof. The attestor, the registrant, the namespace owner and the
// declared team cannot confirm, and each address confirms once.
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
	if caller == s.Attestor || hasAddress(s.CoAttestors, caller) || caller == p.Registrant || namespaceAddress(p.Path) == caller ||
		caller == chain.PackageAddress(p.Path) || (p.TeamBy != "" && caller == p.TeamBy) ||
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

// Hide takes a realm off the leaderboard, for spam or a mistake, with a
// public reason. Its history stays readable on its own page. An empty reason
// shows it again. Admin only.
func Hide(cur realm, network, path, reason string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	p := mustProject(network + ":" + path)
	reason = strings.TrimSpace(reason)
	if len(reason) > 200 || !safeText(reason) || strings.Contains(reason, "://") {
		panic("reason must be up to 200 characters, no markdown or links")
	}
	p.Hidden = reason
	chain.Emit(EventHidden, "key", p.Key(), "hidden", strconv.FormatBool(reason != ""))
}

// Unregister removes a realm that has no snapshots yet, for example a path
// registered by mistake or to fill the registry. A realm with history can
// only be hidden, so published numbers and disputes are never deleted.
// Admin only.
func Unregister(cur realm, network, path string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	k := network + ":" + path
	p := mustProject(k)
	if len(p.Snapshots) > 0 {
		panic("this realm has published snapshots: use Hide instead")
	}
	projects.Remove(k)
	if p.ByOwner {
		if n := ownedBy(p.Registrant); n > 1 {
			owned.Set(p.Registrant.String(), n-1)
		} else {
			owned.Remove(p.Registrant.String())
		}
		ownerTotal--
	}
	chain.Emit(EventUnregistered, "key", k)
}

// SetOwnerCap sets how many realms namespace owners can register in total.
// Attestors are not counted. Admin only.
func SetOwnerCap(cur realm, n int) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if n < ownerTotal {
		panic("the cap cannot go below the " + strconv.Itoa(ownerTotal) + " realms owners already registered")
	}
	ownerCap = n
	chain.Emit(EventCapSet, "ownerCap", strconv.Itoa(n))
}

// OwnerSlots returns how many realms namespace owners registered, and the cap.
func OwnerSlots() (used, limit int) { return ownerTotal, ownerCap }

// DismissDispute marks one objection as dismissed, with a public reason, so
// that spam cannot fill the open-dispute slots of a snapshot. The objection
// and the reason stay on the realm's page. Admin only.
func DismissDispute(cur realm, network, path string, toHeight int64, index int, reason string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	p := mustProject(network + ":" + path)
	i := snapshotIndex(p, toHeight)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 || !safeText(reason) || strings.Contains(reason, "://") {
		panic("reason must be 1 to 200 characters, no markdown or links")
	}
	if index < 0 || index >= len(p.Snapshots[i].Disputes) {
		panic("no such dispute")
	}
	if p.Snapshots[i].Disputes[index].Proven {
		panic("a dispute proven on-chain cannot be dismissed: revoke the snapshot instead")
	}
	p.Snapshots[i].Disputes[index].Dismissed = true
	p.Snapshots[i].Disputes[index].DismissReason = reason
	chain.Emit(EventDismissed, "key", p.Key(), "to", strconv.FormatInt(toHeight, 10), "index", strconv.Itoa(index))
}

// activeDisputes counts the objections the admin has not dismissed.
func activeDisputes(s Snapshot) int {
	n := 0
	for _, d := range s.Disputes {
		if !d.Dismissed {
			n++
		}
	}
	return n
}

// blockingDisputes counts the open objections that stop a payout: the ones
// filed by an attestor and the ones proven on-chain.
func blockingDisputes(s Snapshot) int {
	n := 0
	for _, d := range s.Disputes {
		if !d.Dismissed && (d.Proven || d.ByAttestor) {
			n++
		}
	}
	return n
}

// openPlainDisputes counts the open free-text objections from non-attestors,
// the only kind the per-snapshot cap applies to.
func openPlainDisputes(s Snapshot) int {
	n := 0
	for _, d := range s.Disputes {
		if !d.Dismissed && !d.Proven && !d.ByAttestor {
			n++
		}
	}
	return n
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

// Reinstate lifts the suspension of an address on one realm, with a public
// reason. Every snapshot of the realm that has a proven dispute and that the
// address signed must be revoked first, so the numbers the proof caught never
// count again. The suspension stays on the realm's page, marked lifted.
// Admin only; the admin can reinstate itself, in public, the same way.
func Reinstate(cur realm, network, path string, attestor address, reason string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	p := mustProject(network + ":" + path)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 || !safeText(reason) || strings.Contains(reason, "://") {
		panic("reason must be 1 to 200 characters, no markdown or links")
	}
	if !isSuspended(p, attestor) {
		panic("this address is not suspended on this realm")
	}
	for _, sn := range p.Snapshots {
		if sn.Revoked || (sn.Attestor != attestor && !hasAddress(sn.CoAttestors, attestor)) {
			continue
		}
		for _, d := range sn.Disputes {
			if d.Proven {
				panic("revoke the snapshot ending at block " + strconv.FormatInt(sn.ToHeight, 10) + " first: it has a proven dispute")
			}
		}
	}
	for i := range p.Suspended {
		if p.Suspended[i].Attestor == attestor && !p.Suspended[i].Lifted {
			p.Suspended[i].Lifted = true
			p.Suspended[i].LiftedAt = runtime.ChainHeight()
			p.Suspended[i].LiftedReason = reason
		}
	}
	chain.Emit(EventReinstated, "key", p.Key(), "attestor", attestor.String())
}

// IsSuspended reports whether addr is suspended from publishing snapshots of a
// realm after a proven dispute.
func IsSuspended(network, path string, addr address) bool {
	v := projects.Get(network + ":" + path)
	return v != nil && isSuspended(v.(*Project), addr)
}

// suspend records a suspension of addr on p, unless one is already open.
func suspend(p *Project, addr address, toHeight int64) {
	if isSuspended(p, addr) {
		return
	}
	p.Suspended = append(p.Suspended, Suspension{Attestor: addr, ToHeight: toHeight, Height: runtime.ChainHeight()})
	chain.Emit(EventSuspended, "key", p.Key(), "attestor", addr.String(), "to", strconv.FormatInt(toHeight, 10))
}

func isSuspended(p *Project, addr address) bool {
	for _, x := range p.Suspended {
		if x.Attestor == addr && !x.Lifted {
			return true
		}
	}
	return false
}

// TransferAdmin hands the admin role to another address. Admin only.
func TransferAdmin(cur realm, newAdmin address) {
	if err := admin.TransferOwnership(0, cur, newAdmin); err != nil {
		panic(err)
	}
}

// IsAttestor reports whether addr is an attestor; the admin always is. A suspension still bars it from one realm.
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

// IsEligible reports whether a realm's numbers can back a payout or a grant,
// and why. Other realms call it before they pay (see the grants realm). It
// reads the latest snapshot published by an attestor and refuses when:
//   - the realm is not registered, or the admin hid it;
//   - no attestor has measured it (self-reported numbers never qualify);
//   - that snapshot has an open dispute filed by an attestor (until the admin
//     dismisses it with a public reason) or one proven on-chain with
//     ChallengeTeamWallet (until the snapshot is revoked). Free-text disputes
//     from other addresses show on the page but do not block, so nobody can
//     veto a payout for free;
//   - the address that published that snapshot is suspended on this realm
//     because a proof caught one of its snapshots (see Suspension), so the
//     same attestor cannot clear a proven dispute by publishing a newer one;
//   - organic numbers were not measured: a realm in a named namespace with no
//     declared team (in an address namespace the owner always counts as team);
//   - organic monthly actives or week-1 retention are below the minimums;
//   - no wallets root is attached (AttachRoot), so nobody could challenge the
//     wallets counted.
//
// A minimum of 0 skips that check. The reason is plain text, safe to show.
func IsEligible(network, path string, minOrganicMAU, minRetentionPermille int64) (bool, string) {
	v := projects.Get(network + ":" + path)
	if v == nil {
		return false, "not registered on " + network
	}
	p := v.(*Project)
	if p.Hidden != "" {
		return false, "hidden from the leaderboard: " + p.Hidden
	}
	s, ok := latestFrom(p, false)
	if !ok {
		if _, self := latestOf(p); self {
			return false, "only self-reported snapshots: no attestor has measured this realm"
		}
		return false, "no snapshot yet"
	}
	to := strconv.FormatInt(s.ToHeight, 10)
	if n := blockingDisputes(s); n > 0 {
		return false, "the snapshot ending at block " + to + " has " + strconv.Itoa(n) +
			" open dispute(s) from an attestor or proven on-chain"
	}
	if isSuspended(p, s.Attestor) {
		return false, "the attestor of the snapshot ending at block " + to +
			" is suspended on this realm after a proven dispute"
	}
	if s.OrganicMAU == NA {
		return false, "team not declared, so organic users are unknown"
	}
	if s.OrganicMAU < minOrganicMAU {
		return false, "organic monthly active " + strconv.FormatInt(s.OrganicMAU, 10) +
			" is below " + strconv.FormatInt(minOrganicMAU, 10)
	}
	if minRetentionPermille > 0 {
		if s.RetentionW1 == NA {
			return false, "week-1 retention is not measured yet"
		}
		if s.RetentionW1 < minRetentionPermille {
			return false, "week-1 retention " + fmtPermille(s.RetentionW1) +
				" is below " + fmtPermille(minRetentionPermille)
		}
	}
	if s.WalletsRoot == "" {
		return false, "no wallets root attached to the snapshot ending at block " + to +
			", so the counted wallets cannot be challenged"
	}
	return true, "organic monthly active " + strconv.FormatInt(s.OrganicMAU, 10) +
		", snapshot ending at block " + to
}

// LatestAttested returns the newest snapshot of a realm published by an
// attestor and not revoked: the one IsEligible judges.
func LatestAttested(network, path string) (Snapshot, bool) {
	v := projects.Get(network + ":" + path)
	if v == nil {
		return Snapshot{}, false
	}
	return latestFrom(v.(*Project), false)
}

// OrganicSummary returns the latest attested snapshot of a realm as one line
// of key=value fields, for realms and scripts that read Footfall:
// to=<block> date=<day> organicMAU=<n> organicUsers=<n> retentionW1=<permille>
// openDisputes=<n> blockingDisputes=<n> confirmations=<n> root=<yes|no>.
// NA is -1. Empty if nothing is attested.
func OrganicSummary(network, path string) string {
	v := projects.Get(network + ":" + path)
	if v == nil {
		return ""
	}
	s, ok := latestFrom(v.(*Project), false)
	if !ok {
		return ""
	}
	return "to=" + strconv.FormatInt(s.ToHeight, 10) +
		" date=" + s.Date +
		" organicMAU=" + strconv.FormatInt(s.OrganicMAU, 10) +
		" organicUsers=" + strconv.FormatInt(s.OrganicUsers, 10) +
		" retentionW1=" + strconv.FormatInt(s.RetentionW1, 10) +
		" openDisputes=" + strconv.Itoa(activeDisputes(s)) +
		" blockingDisputes=" + strconv.Itoa(blockingDisputes(s)) +
		" confirmations=" + strconv.Itoa(len(s.Confirmed)) +
		" root=" + yesNo(s.WalletsRoot != "")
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

// latestFrom returns the newest snapshot that is not revoked; with
// includeSelf false it looks only at attested snapshots.
func latestFrom(p *Project, includeSelf bool) (Snapshot, bool) {
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		s := p.Snapshots[i]
		if !s.Revoked && (includeSelf || !s.SelfReported) {
			return s, true
		}
	}
	return Snapshot{}, false
}

// insertByHeight keeps the history ordered by end height, so an attested
// snapshot can land below a newer self-reported one. It returns the index
// the snapshot landed at.
func insertByHeight(list []Snapshot, s Snapshot) ([]Snapshot, int) {
	i := len(list)
	for i > 0 && list[i-1].ToHeight > s.ToHeight {
		i--
	}
	list = append(list, Snapshot{})
	copy(list[i+1:], list[i:])
	list[i] = s
	return list, i
}

// evictOldest drops the oldest snapshot that has no open dispute, so filling
// the history can never erase an objection. Only when every other snapshot is
// disputed does the oldest one go. The snapshot just inserted, at keep, is
// never the one dropped, so disputing every old snapshot cannot freeze a realm.
func evictOldest(list []Snapshot, keep int) []Snapshot {
	drop := -1
	for i := range list {
		if i != keep && activeDisputes(list[i]) == 0 {
			drop = i
			break
		}
	}
	if drop < 0 {
		drop = 0
		if keep == 0 {
			drop = 1
		}
	}
	return append(list[:drop:drop], list[drop+1:]...)
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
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

func hasAddress(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// attestedOnce reports whether an attestor has published a snapshot of p.
func attestedOnce(p *Project) bool {
	for _, s := range p.Snapshots {
		if !s.SelfReported {
			return true
		}
	}
	return false
}

// ownedBy returns how many realms addr registered as a namespace owner.
func ownedBy(addr address) int {
	v := owned.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int)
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

// controls reports whether a caller speaks for a realm on the home network:
// the address in gno.land/r/<address>/..., or the realm itself, calling from
// its own code. The second works for named namespaces too (gno.land/r/gnoswap/...),
// the same check gno.land/r/nt/grc20reg uses to let a token register itself.
func controls(network, path string, caller address, callerPkg string) bool {
	if network != HomeNetwork {
		return false
	}
	return ownsNamespace(caller, path) || (callerPkg != "" && callerPkg == path)
}

// ownsNamespace reports whether addr owns the address namespace of path,
// as in gno.land/r/<addr>/....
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
