// Realm permission_registry (v2) is a multi-tenant named-permission registry:
// resource -> permission -> holder, one admin per resource.
//
// V2 IS THE SUCCESSOR OF
// gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/permission_registry,
// which stays live and immutable. It changes four things, found by the
// portfolio audit of 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md),
// and nothing else:
//
//   - W6C-1: a deleted name's reservation counted against no cap, and the
//     former admin could re-create the name inside the window and delete it
//     again for a fresh 90 days, so one address could hold any number of names
//     forever. In v2 an unexpired reservation counts against its former
//     admin's MaxResourcesPerAdmin exactly like a live resource, and a name
//     re-created inside its own reservation window keeps that reservation's
//     expiry: deleting it again before then cannot extend the hold.
//   - W2D-7: Grant and TransferAdmin checked addresses with IsValid alone,
//     which accepts the all-uppercase spelling of a real address. That
//     spelling is a different address value from the one its owner signs
//     with, so the grant was dead (Has with the real address says false) and
//     took a second holder slot for one account, and the nominee could never
//     accept. v2 accepts only lowercase addresses for both, and never this
//     realm's own address.
//   - W6C-3: '_' is allowed in names and is markdown emphasis, so a name such
//     as "__vault__" rendered as a bold "vault" heading. v2 escapes '_' in
//     every rendered name. The name charset and Has are unchanged.
//   - W6C-4: the original creator's right to re-create a deleted name inside
//     its reservation survives every admin transfer, but nothing showed it.
//     v2 adds GetCreator and prints the creator in each resource's section.
//
// The rest of this file is v1's, except where a comment says otherwise.
package permission_registry

import (
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	// MaxResources bounds total registry state. Raised from the upstream
	// 200 as part of the R1 remediation: with a per-admin quota now
	// carrying the anti-monopoly duty, the global cap is a pure state
	// bound rather than the sole defense against namespace exhaustion.
	MaxResources = 1000

	// MaxResourcesPerAdmin bounds how many resources one address may hold
	// at once. R1 (audit 2026-09-21): the upstream design had only a
	// global cap on a permissionless shared registry, so one unprivileged
	// key could occupy every slot for ~200 cheap transactions and
	// permanently deny the registry to every other tenant. DeleteResource
	// is admin-only, so the squat was irreversible.
	//
	// v2 (W6C-1): "hold" now means live resources it administers PLUS
	// unexpired reservations of names it deleted. A reservation keeps a name
	// from everyone else exactly as a live resource does, so it costs the
	// same slot until it expires. Reservations do not count against
	// MaxResources (see DeleteResource for why).
	MaxResourcesPerAdmin = 20

	MaxPermissionsPerResource = 50
	MaxHoldersPerPermission   = 200
	MaxNameLen                = 64

	// ReservationPeriod is how long a deleted resource name stays
	// reserved. Finite (re-audit 2026-09-02): eternal tombstones let an
	// attacker cycle create/delete to lock the namespace forever.
	ReservationPeriod = int64(90 * 24 * 3600) // 90 days

	// Render bounds (Y3, audit 2026-09-21). Render walks the whole
	// registry and is reachable by any viewer through gnoweb and
	// vm/qrender, so its cost is borne by third parties rather than by
	// whoever grew the state. Uncapped, the declared limits allowed
	// 1000*50*200 rendered holder entries. The full data stays available
	// through ListResources / GetPermissions / Has, which are bounded per
	// call by construction.
	MaxRenderResources   = 20
	MaxRenderPermissions = 8
	MaxRenderHolders     = 10
)

// Reservation holds a deleted resource name for its former admin AND
// its original creator, and expires.
type Reservation struct {
	Admin   address
	Creator address
	Expires time.Time
}

// resources maps a resource name to the admin address that controls it.
var resources map[string]address

// resourceNames tracks the insertion-ordered list of resource names so
// ListResources can iterate without scanning the map.
var resourceNames []string

// permissions maps resource -> permission -> address -> granted.
// Three-level nesting gives O(1) lookup for Has().
var permissions map[string]map[string]map[address]bool

// permList tracks the ordered list of distinct permission names per
// resource, so GetPermissions can iterate without scanning the full map.
var permList map[string][]string

// retired maps a deleted resource name to its time-bounded
// reservation. Consumers authorize against resource names, so a
// freed name must not be claimable by an attacker while integrators
// may still reference it — but the hold expires so tombstones cannot
// lock the namespace forever.
var retired map[string]*Reservation

// resourceCreators records each resource's ORIGINAL creator,
// immutable through admin transfers, so a hostile admin-transferee
// cannot permanently strand a name against the project that made it.
var resourceCreators map[string]address

// adminResources counts the live resources each address administers, so
// MaxResourcesPerAdmin can be enforced in O(1). Entries are removed when
// the count reaches zero so the map tracks live admins only (R1).
var adminResources map[address]int

// pendingAdmins holds nominated-but-not-yet-accepted admins, keyed by
// resource name. Admin handoff is two-step (Y4): nominating is
// reversible, only the nominee's own acceptance is final.
var pendingAdmins map[string]address

// reservedBy lists, per address, the names whose reservation is charged to
// that address's MaxResourcesPerAdmin quota: the names it deleted as admin
// (v2, W6C-1). An entry stands only while retired[name] exists, names this
// address as its Admin, and has not expired; reservationsOf prunes the rest.
// The quota bounds the standing entries per address, so the list is bounded
// and pruning it is a bounded loop.
var reservedBy map[address][]string

// heldUntil records, for a live resource that was re-created inside its own
// reservation window, when that reservation would have expired (v2, W6C-1).
// DeleteResource uses it so that cycling a name cannot extend its hold.
var heldUntil map[string]time.Time

// self is this realm's own address. Nobody can act as it, so it is refused
// as a permission holder and as an admin nominee (v2, W2D-7).
var self address

func init() {
	resources = make(map[string]address)
	resourceNames = []string{}
	permissions = make(map[string]map[string]map[address]bool)
	permList = make(map[string][]string)
	retired = make(map[string]*Reservation)
	resourceCreators = make(map[string]address)
	adminResources = make(map[address]int)
	pendingAdmins = make(map[string]address)
	reservedBy = make(map[address][]string)
	heldUntil = make(map[string]time.Time)
	self = unsafe.CurrentRealm().Address()
}

// mustBeAdmin panics if who is not the admin of the resource.
//
// Y1 (audit 2026-09-21): identity is now passed in from the crossing
// entrypoint's own `cur.Previous().Address()` rather than recomputed by
// a non-crossing helper via unsafe.PreviousRealm(). The stack-walking
// form returned the correct address on every path this realm actually
// exposes, but nothing in the type system tied it to the immediate
// caller — a future non-crossing exported helper calling it would have
// silently resolved its importer's caller instead of its importer
// (security.md Class 2). Threading `cur` makes the binding structural.
func mustBeAdmin(who address, resource string) {
	admin, exists := resources[resource]
	if !exists {
		panic("resource not found: " + resource)
	}
	if who != admin {
		panic("permission denied: caller is not admin of " + resource)
	}
}

// rejectStraySend aborts a transaction that attaches coins. This realm
// has no banker, no payable path and no withdrawal function, so coins
// attached to any entrypoint would be permanently stranded at the realm
// address (Y5, security.md § operational).
func rejectStraySend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this realm does not accept coins")
	}
}

// releaseAdminSlot decrements an admin's live-resource count, deleting
// the entry when it reaches zero so adminResources never accumulates
// zero-valued keys.
func releaseAdminSlot(a address) {
	adminResources[a]--
	if adminResources[a] <= 0 {
		delete(adminResources, a)
	}
}

// reservationsOf returns how many unexpired reservations are charged to a,
// and drops from reservedBy[a] every entry that no longer stands (expired,
// consumed by a re-create, or overwritten by a later reservation naming
// another admin). The loop is bounded: standing entries never exceed
// MaxResourcesPerAdmin, and every call that can add an entry prunes first
// (v2, W6C-1).
func reservationsOf(a address) int {
	names := reservedBy[a]
	if len(names) == 0 {
		return 0
	}
	now := time.Now()
	kept := []string{}
	for _, n := range names {
		res, ok := retired[n]
		if ok && res.Admin == a && !now.After(res.Expires) {
			kept = append(kept, n)
		}
	}
	if len(kept) == 0 {
		delete(reservedBy, a)
	} else {
		reservedBy[a] = kept
	}
	return len(kept)
}

// dropReservation removes a name's reservation and the quota charge that
// goes with it (v2, W6C-1).
func dropReservation(name string) {
	res, ok := retired[name]
	if !ok {
		return
	}
	delete(retired, name)
	names := reservedBy[res.Admin]
	for i, n := range names {
		if n == name {
			reservedBy[res.Admin] = append(names[:i:i], names[i+1:]...)
			break
		}
	}
	if len(reservedBy[res.Admin]) == 0 {
		delete(reservedBy, res.Admin)
	}
}

// requireQuota panics unless a may take one more slot: live resources it
// administers plus unexpired reservations charged to it must stay below
// MaxResourcesPerAdmin. liveMsg is v1's message, kept verbatim for the case
// v1 also refused; the v2-only case (reservations make up the difference)
// says so (W6C-1).
func requireQuota(a address, liveMsg string) {
	live := adminResources[a]
	if live >= MaxResourcesPerAdmin {
		panic(liveMsg)
	}
	if reserved := reservationsOf(a); live+reserved >= MaxResourcesPerAdmin {
		panic(liveMsg + ": " + strconv.Itoa(live) + " live resource(s) and " +
			strconv.Itoa(reserved) + " deleted name(s) still reserved count against " +
			strconv.Itoa(MaxResourcesPerAdmin))
	}
}

// isCanonical reports whether a is a valid address written in lowercase —
// the one spelling a signer's cur.Previous().Address() can ever equal.
// IsValid alone accepts the all-uppercase spelling (audit 2026-12, W2D-7);
// the idiom is the one budgets, payroll, invoices and the v2 successors use.
func isCanonical(a address) bool {
	return a.IsValid() && string(a) == strings.ToLower(string(a))
}

// mdName returns a resource or permission name escaped for markdown. The
// charset is [a-z0-9_] and '_' is the only character in it that markdown
// reads as syntax (emphasis), so escaping it stops syntax injection (v2,
// W6C-3). A 40-character name shaped like a g1 address may still be shown
// by gnoweb as a mention link; that injects no markup. The stored name,
// every query and Has are unchanged.
func mdName(name string) string {
	return strings.ReplaceAll(name, "_", "\\_")
}

// isValidName restricts resource and permission names to lowercase
// alphanumeric with underscores. Beyond hygiene this is a security
// property: names appear in composite trust decisions and rendered
// output, so no delimiter or markdown character may enter one.
//
// v2 (W6C-3): that last clause was false for '_', which is markdown
// emphasis. The charset is kept, so every v1 name is still valid here, and
// Render escapes '_' instead (mdName).
func isValidName(name string) bool {
	if name == "" || len(name) > MaxNameLen {
		return false
	}
	for _, c := range name {
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
			return false
		}
	}
	return true
}

func nameRuleText(kind string) string {
	return kind + " name must be 1-" + strconv.Itoa(MaxNameLen) +
		" chars, lowercase alphanumeric with underscores only"
}

// ---------- write operations ----------

// CreateResource registers a new named resource. The caller becomes its
// admin and is the only address that can grant or revoke permissions on
// it. A deleted resource name stays reserved for its former admin and
// its original creator until the reservation expires.
//
// Each address may administer at most MaxResourcesPerAdmin resources at
// once, and the registry holds at most MaxResources in total.
//
// v2 (W6C-1): the per-admin count includes the caller's unexpired
// reservations, and re-creating a reserved name converts that reservation
// back into a live resource (the count does not move). A name re-created
// inside its reservation window remembers when that reservation would have
// expired; see DeleteResource.
func CreateResource(cur realm, resourceName string) {
	rejectStraySend(cur)
	who := cur.Previous().Address()

	if !isValidName(resourceName) {
		panic(nameRuleText("resource"))
	}
	if _, exists := resources[resourceName]; exists {
		panic("resource already exists: " + resourceName)
	}

	creator := who
	inWindow := false
	var inherited time.Time
	if res, wasRetired := retired[resourceName]; wasRetired {
		if time.Now().After(res.Expires) {
			// The hold lapsed: drop the tombstone now rather than leaving
			// it for the success path below. (v1's comment said this keeps
			// the reclaim even if the call goes on to abort; it does not —
			// an abort reverts every write, this one included.)
			// (v2: both branches now consume the reservation where they
			// find it, with its quota charge; the success path no longer
			// deletes from retired.)
			dropReservation(resourceName)
		} else {
			if who != res.Admin && who != res.Creator {
				panic("resource name is reserved for its former admin: " + resourceName)
			}
			// round-3 audit: an in-window re-create must PRESERVE the
			// original creator — otherwise a hostile admin-transferee could
			// delete and instantly re-create, erasing the original project's
			// reclaim right for every future cycle
			if res.Creator != "" {
				creator = res.Creator
			}
			// v2 (W6C-1): the re-created resource carries this
			// reservation's expiry, so deleting it again before then
			// cannot extend the hold. The reservation is consumed here
			// rather than at the end so that its quota charge is not
			// counted twice below when its own admin re-creates (an abort
			// reverts this like every other write).
			inWindow = true
			inherited = res.Expires
			dropReservation(resourceName)
		}
	}
	if len(resources) >= MaxResources {
		panic("global resource limit reached")
	}
	requireQuota(who, "per-admin resource limit reached")

	resources[resourceName] = who
	adminResources[who]++
	resourceCreators[resourceName] = creator
	resourceNames = append(resourceNames, resourceName)
	permissions[resourceName] = make(map[string]map[address]bool)
	permList[resourceName] = []string{}
	if inWindow {
		heldUntil[resourceName] = inherited
	}
}

// DeleteResource removes a resource and every permission under it. Only
// the resource admin can call this. The name stays reserved for the
// caller and for the original creator: nobody else can re-create it and
// inherit its consumers until the reservation expires.
//
// v2 (W6C-1), two changes:
//
//   - The reservation is charged to the caller's MaxResourcesPerAdmin quota
//     until it expires or the name is re-created: the slot the live resource
//     used is not released, it becomes the reservation's. Deleting therefore
//     never frees quota for ReservationPeriod.
//   - If this resource was re-created inside its own reservation window and
//     that reservation has not yet expired, the new reservation keeps its
//     expiry instead of starting a fresh ReservationPeriod. Cycling a name
//     (re-create, delete) cannot extend its hold. A re-created resource that
//     stays live past that expiry has outlived the old reservation, and its
//     deletion gets a fresh period like any other.
//
// Reservations are deliberately NOT counted against MaxResources. Expired
// tombstones are reclaimed lazily (by name), so a global count could only
// drop expired ones by walking every tombstone — an unbounded loop — or
// would keep counting them and leak global capacity permanently. The
// per-admin count needs no such walk: its list is bounded by the quota.
func DeleteResource(cur realm, resourceName string) {
	rejectStraySend(cur)
	who := cur.Previous().Address()
	mustBeAdmin(who, resourceName)

	expires := time.Now().Add(time.Duration(ReservationPeriod) * time.Second)
	if until, ok := heldUntil[resourceName]; ok && !time.Now().After(until) {
		expires = until
	}
	// prune before adding, so the list stays bounded and can never hold
	// this name twice
	reservationsOf(who)
	retired[resourceName] = &Reservation{
		Admin:   who,
		Creator: resourceCreators[resourceName],
		Expires: expires,
	}
	reservedBy[who] = append(reservedBy[who], resourceName)
	delete(heldUntil, resourceName)
	releaseAdminSlot(who)
	delete(resources, resourceName)
	delete(resourceCreators, resourceName)
	delete(permissions, resourceName)
	delete(permList, resourceName)
	// a nomination cannot outlive the resource it was made against
	delete(pendingAdmins, resourceName)
	for i, n := range resourceNames {
		if n == resourceName {
			resourceNames = append(resourceNames[:i], resourceNames[i+1:]...)
			break
		}
	}
}

// Grant gives an address a named permission on a resource. Only the
// resource admin can call this. Panics if the permission is already
// granted to avoid silent no-ops.
//
// v2 (W2D-7): addr must also be written in lowercase, the only spelling a
// signer's address ever has, and may not be this realm's own address. v1
// accepted the all-uppercase spelling: the grant was invisible to Has with
// the real address and took a second holder slot for the same account.
func Grant(cur realm, resourceName, permission string, addr address) {
	rejectStraySend(cur)
	mustBeAdmin(cur.Previous().Address(), resourceName)
	if !isValidName(permission) {
		panic(nameRuleText("permission"))
	}
	if addr == "" || !addr.IsValid() {
		panic("invalid address: " + string(addr))
	}
	if !isCanonical(addr) {
		panic("holder address must be written in lowercase: " + string(addr))
	}
	if addr == self {
		panic("this realm cannot hold a permission")
	}

	perms := permissions[resourceName]
	if perms[permission] == nil {
		if len(permList[resourceName]) >= MaxPermissionsPerResource {
			panic("permission limit reached for resource " + resourceName)
		}
		perms[permission] = make(map[address]bool)
		permList[resourceName] = append(permList[resourceName], permission)
	}

	if perms[permission][addr] {
		panic("permission already granted: " + permission + " to " + string(addr))
	}
	if len(perms[permission]) >= MaxHoldersPerPermission {
		panic("holder limit reached for permission " + permission)
	}
	perms[permission][addr] = true
}

// Revoke removes a permission from an address. Only the resource admin
// can call this. Panics if the permission was not granted. A permission
// left with no holders is pruned from the resource's permission list.
func Revoke(cur realm, resourceName, permission string, addr address) {
	rejectStraySend(cur)
	mustBeAdmin(cur.Previous().Address(), resourceName)

	perms := permissions[resourceName]
	if perms[permission] == nil || !perms[permission][addr] {
		panic("permission not granted: " + permission + " to " + string(addr))
	}
	delete(perms[permission], addr)

	if len(perms[permission]) == 0 {
		delete(perms, permission)
		for i, p := range permList[resourceName] {
			if p == permission {
				permList[resourceName] = append(permList[resourceName][:i], permList[resourceName][i+1:]...)
				break
			}
		}
	}
}

// TransferAdmin nominates a new admin for a resource. Only the current
// admin can call this, and the handoff does NOT take effect until the
// nominee calls AcceptAdmin.
//
// Y4 (audit 2026-09-21): the upstream one-step transfer made a
// well-formed-but-unowned destination permanently fatal. address.IsValid
// only checks bech32 form, so a mistyped address passed the check and
// left the resource with an admin nobody controls — it could never again
// be granted on, revoked from, transferred or deleted, and its slot was
// lost from both the global cap and the former admin's quota forever.
// Nomination is reversible; only the nominee's consent is final.
//
// v2 (W2D-7): newAdmin must also be written in lowercase and may not be this
// realm's own address. Either way v1 recorded a nominee who could never call
// AcceptAdmin (recoverable by CancelAdminTransfer, but a dead nomination
// shown to every consumer).
func TransferAdmin(cur realm, resourceName string, newAdmin address) {
	rejectStraySend(cur)
	who := cur.Previous().Address()
	mustBeAdmin(who, resourceName)
	if newAdmin == "" || !newAdmin.IsValid() {
		panic("invalid new admin address: " + string(newAdmin))
	}
	if !isCanonical(newAdmin) {
		panic("new admin address must be written in lowercase: " + string(newAdmin))
	}
	if newAdmin == self {
		panic("this realm cannot be the admin of a resource")
	}
	if newAdmin == who {
		panic("new admin is already the admin of " + resourceName)
	}
	pendingAdmins[resourceName] = newAdmin
}

// CancelAdminTransfer withdraws a pending nomination. Only the current
// admin can call this.
func CancelAdminTransfer(cur realm, resourceName string) {
	rejectStraySend(cur)
	mustBeAdmin(cur.Previous().Address(), resourceName)
	if _, ok := pendingAdmins[resourceName]; !ok {
		panic("no pending admin transfer for " + resourceName)
	}
	delete(pendingAdmins, resourceName)
}

// AcceptAdmin completes a pending handoff; only the nominee may call it.
// The nominee's quota is checked HERE — at consent time — so a
// nomination can never push an account past MaxResourcesPerAdmin without
// that account agreeing to carry the resource.
//
// v2 (W6C-1): the nominee's count includes its unexpired reservations.
func AcceptAdmin(cur realm, resourceName string) {
	rejectStraySend(cur)
	who := cur.Previous().Address()

	nominee, pending := pendingAdmins[resourceName]
	if !pending {
		panic("no pending admin transfer for " + resourceName)
	}
	if who != nominee {
		panic("caller is not the pending admin of " + resourceName)
	}
	former, exists := resources[resourceName]
	if !exists {
		panic("resource not found: " + resourceName)
	}
	requireQuota(who, "accepting would exceed the per-admin resource limit")

	releaseAdminSlot(former)
	adminResources[who]++
	resources[resourceName] = who
	delete(pendingAdmins, resourceName)
}

// ---------- read-only queries ----------

// Has returns true if addr holds the named permission on the resource.
// Returns false (never panics) for unknown resources or permissions.
//
// INTEGRATOR CONTRACT (Y7): Has takes the subject address explicitly and
// performs NO caller authentication — it answers "does this address hold
// this permission", not "may my caller do this". A consuming realm must
// derive addr from its own crossing entrypoint's cur.Previous().Address()
// and pass it in. Deriving it inside a non-crossing helper via
// unsafe.PreviousRealm() resolves the consumer's own caller's caller and
// is a Class-2 designation-forgery bug in the consumer.
func Has(resourceName, permission string, addr address) bool {
	perms, exists := permissions[resourceName]
	if !exists {
		return false
	}
	holders := perms[permission]
	if holders == nil {
		return false
	}
	return holders[addr]
}

// GetPermissions returns all permission names granted to addr on a
// resource, as a comma-separated string. Returns "none" if the address
// has no permissions.
func GetPermissions(resourceName string, addr address) string {
	perms, exists := permissions[resourceName]
	if !exists {
		return "none"
	}

	var result []string
	for _, perm := range permList[resourceName] {
		holders := perms[perm]
		if holders != nil && holders[addr] {
			result = append(result, perm)
		}
	}
	if len(result) == 0 {
		return "none"
	}
	return strings.Join(result, ", ")
}

// ListResources returns all registered resource names as a comma-separated
// string in registration order. Returns "none" if no resources exist.
func ListResources() string {
	if len(resourceNames) == 0 {
		return "none"
	}
	return strings.Join(resourceNames, ", ")
}

// GetAdmin returns the admin address of a resource.
func GetAdmin(resourceName string) string {
	admin, exists := resources[resourceName]
	if !exists {
		return "not found"
	}
	return string(admin)
}

// GetPendingAdmin returns the nominated admin awaiting acceptance for a
// resource, or "none".
func GetPendingAdmin(resourceName string) string {
	a, ok := pendingAdmins[resourceName]
	if !ok {
		return "none"
	}
	return string(a)
}

// GetCreator returns the ORIGINAL creator of a live resource, or "not found".
// The creator survives every admin transfer and keeps the right to re-create
// the name during its reservation if the resource is ever deleted, alongside
// whoever deleted it. A nominee should read this before AcceptAdmin
// (v2, W6C-4).
func GetCreator(resourceName string) string {
	if _, exists := resources[resourceName]; !exists {
		return "not found"
	}
	return string(resourceCreators[resourceName])
}

// ---------- render ----------

// Render returns a markdown overview. Never panics. Output is bounded
// by MaxRenderResources / MaxRenderPermissions / MaxRenderHolders (Y3);
// truncated sections name the query to use for complete data.
func Render(path string) string {
	if resources == nil || len(resourceNames) == 0 {
		return "# Permission Registry\n\nNo resources registered.\n"
	}

	var b strings.Builder
	b.WriteString("# Permission Registry\n\n")
	b.WriteString("Registered resources: " + strconv.Itoa(len(resourceNames)) + "\n\n")

	shown := len(resourceNames)
	if shown > MaxRenderResources {
		shown = MaxRenderResources
	}

	for _, name := range resourceNames[:shown] {
		admin := resources[name]
		// v2 (W6C-3): names are escaped; v2 (W6C-4): the creator is shown
		b.WriteString("## " + mdName(name) + "\n\n")
		b.WriteString("**Admin:** `" + string(admin) + "`\n\n")
		creator := resourceCreators[name]
		b.WriteString("**Creator:** `" + string(creator) + "`")
		if creator != admin {
			b.WriteString(" (not the admin; may still re-create this name during its reservation if it is deleted)")
		}
		b.WriteString("\n\n")
		if p, ok := pendingAdmins[name]; ok {
			b.WriteString("**Pending admin:** `" + string(p) + "` (awaiting acceptance)\n\n")
		}

		perms, exists := permissions[name]
		if !exists || len(perms) == 0 {
			b.WriteString("_No permissions defined._\n\n")
			continue
		}

		names := permList[name]
		pShown := len(names)
		if pShown > MaxRenderPermissions {
			pShown = MaxRenderPermissions
		}

		b.WriteString("| Permission | Addresses |\n")
		b.WriteString("|------------|-----------|\n")

		for _, perm := range names[:pShown] {
			holders := perms[perm]
			if holders == nil || len(holders) == 0 {
				continue
			}
			var addrs []string
			for addr := range holders {
				if holders[addr] {
					addrs = append(addrs, string(addr))
				}
			}
			// sort the FULL holder set before truncating, so the subset
			// shown is a deterministic function of state rather than of
			// map layout
			sort.Strings(addrs)
			extra := 0
			if len(addrs) > MaxRenderHolders {
				extra = len(addrs) - MaxRenderHolders
				addrs = addrs[:MaxRenderHolders]
			}
			for i, a := range addrs {
				addrs[i] = "`" + a + "`"
			}
			cell := strings.Join(addrs, ", ")
			if extra > 0 {
				cell += ", … +" + strconv.Itoa(extra) + " more"
			}
			b.WriteString("| " + mdName(perm) + " | " + cell + " |\n")
		}
		if len(names) > pShown {
			b.WriteString("\n_… " + strconv.Itoa(len(names)-pShown) +
				" more permission(s) on this resource. Use GetPermissions or Has for complete data._\n")
		}
		b.WriteString("\n")
	}

	if len(resourceNames) > shown {
		b.WriteString("_… " + strconv.Itoa(len(resourceNames)-shown) +
			" more resource(s) not shown. Use ListResources, GetPermissions or Has for complete data._\n")
	}

	return b.String()
}
