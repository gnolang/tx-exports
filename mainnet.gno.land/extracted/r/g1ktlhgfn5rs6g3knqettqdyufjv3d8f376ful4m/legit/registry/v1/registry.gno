// Package registry holds Legit's roles: issuers, outlets/collectors,
// integrator allowlist and token allowlist. Writes are crossing functions
// authorised from cur.Previous(); reads are plain exported functions.
package registry

import (
	"chain"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	KindMaker     = "maker"
	KindProvider  = "provider"
	KindRegulator = "regulator"
	KindOffice    = "office"
	KindSupplier  = "supplier"

	OutletKindOutlet    = "outlet"
	OutletKindCollector = "collector"

	maxName = 64
	maxZone = 32
)

type Issuer struct {
	Name   string
	Kind   string
	Zone   string
	Active bool
}

type Outlet struct {
	Name   string
	Issuer address
	Zone   string
	Kind   string
	Active bool
}

// deployerAdmin is the deployer key that owns this namespace (the namespace IS this
// address), so admin is deterministic and needs no OriginCaller lookup.
const deployerAdmin = address("g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m")

var (
	admin = deployerAdmin

	issuers     avl.Tree // address -> Issuer
	outlets     avl.Tree // address -> Outlet
	integrators avl.Tree // pkgPath -> string (csv of allowed funcs)
	tokens      avl.Tree // tokenPath -> Token
)

type Token struct {
	Symbol string
	Active bool
}

func fail(code string) { panic("legit: " + code) }

func validKind(k string) bool {
	return k == KindMaker || k == KindProvider || k == KindRegulator || k == KindOffice || k == KindSupplier
}

func validName(s string) bool {
	if len(s) == 0 || len(s) > maxName {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func validZone(z string) bool {
	if len(z) == 0 || len(z) > maxZone {
		return false
	}
	for i := 0; i < len(z); i++ {
		c := z[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			return false
		}
	}
	return true
}

func validPath(p string) bool {
	if !strings.HasPrefix(p, "gno.land/r/") || len(p) > 200 {
		return false
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '/' || c == '_' || c == '.' || c == '-') {
			return false
		}
	}
	return true
}

func validFuncList(csv string) bool {
	if len(csv) == 0 || len(csv) > 200 {
		return false
	}
	for _, f := range strings.Split(csv, ",") {
		if len(f) == 0 {
			return false
		}
		for i := 0; i < len(f); i++ {
			c := f[i]
			if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {
				return false
			}
		}
	}
	return true
}

func caller(cur realm) address { return cur.Previous().Address() }

func requireAdmin(cur realm) {
	if caller(cur) != admin {
		fail("NOT_ALLOWED")
	}
}

func getIssuer(a address) (Issuer, bool) {
	v := issuers.Get(string(a))
	if v == nil {
		return Issuer{}, false
	}
	return v.(Issuer), true
}

func getOutlet(a address) (Outlet, bool) {
	v := outlets.Get(string(a))
	if v == nil {
		return Outlet{}, false
	}
	return v.(Outlet), true
}

// ---------- writes ----------

// AddIssuer registers an issuer. Admin only.
// @auth admin
func AddIssuer(cur realm, addr address, name, kind, zone string) {
	requireAdmin(cur)
	if !addr.IsValid() {
		fail("BAD_ADDRESS")
	}
	if !validName(name) {
		fail("BAD_NAME")
	}
	if !validKind(kind) {
		fail("BAD_KIND")
	}
	if kind == KindOffice {
		if !validZone(zone) {
			fail("BAD_ZONE")
		}
	} else if zone != "" && !validZone(zone) {
		fail("BAD_ZONE")
	}
	if issuers.Has(string(addr)) {
		fail("EXISTS")
	}
	issuers.Set(string(addr), Issuer{Name: name, Kind: kind, Zone: zone, Active: true})
	chain.Emit("IssuerAdded", "addr", string(addr), "kind", kind, "zone", zone)
}

// SetIssuerActive revokes (false) or restores (true) an issuer. Admin only.
// @auth admin
func SetIssuerActive(cur realm, addr address, active bool) {
	requireAdmin(cur)
	is, ok := getIssuer(addr)
	if !ok {
		fail("UNKNOWN")
	}
	is.Active = active
	issuers.Set(string(addr), is)
	chain.Emit("IssuerActive", "addr", string(addr), "active", ufmt.Sprintf("%t", active))
}

// AddOutlet registers an outlet or collector under the calling issuer.
// Collectors may only be added by an active office issuer and inherit its zone.
// Outlets may be added by any other active issuer except providers.
// @auth active issuer, except providers; only offices add collectors
func AddOutlet(cur realm, addr address, name, zone, kind string) {
	by := caller(cur)
	is, ok := getIssuer(by)
	if !ok || !is.Active {
		fail("NOT_ALLOWED")
	}
	if !addr.IsValid() {
		fail("BAD_ADDRESS")
	}
	if !validName(name) {
		fail("BAD_NAME")
	}
	switch kind {
	case OutletKindCollector:
		if is.Kind != KindOffice {
			fail("NOT_ALLOWED")
		}
		zone = is.Zone
	case OutletKindOutlet:
		if is.Kind == KindProvider {
			fail("NOT_ALLOWED")
		}
		if !validZone(zone) {
			fail("BAD_ZONE")
		}
	default:
		fail("BAD_KIND")
	}
	if outlets.Has(string(addr)) || issuers.Has(string(addr)) {
		fail("EXISTS")
	}
	outlets.Set(string(addr), Outlet{Name: name, Issuer: by, Zone: zone, Kind: kind, Active: true})
	chain.Emit("OutletAdded", "addr", string(addr), "issuer", string(by), "kind", kind, "zone", zone)
}

// SetOutletActive can be called by the outlet's own issuer or the admin.
// @auth the outlet's issuer, or admin
func SetOutletActive(cur realm, addr address, active bool) {
	o, ok := getOutlet(addr)
	if !ok {
		fail("UNKNOWN")
	}
	by := caller(cur)
	if by != o.Issuer && by != admin {
		fail("NOT_ALLOWED")
	}
	o.Active = active
	outlets.Set(string(addr), o)
	chain.Emit("OutletActive", "addr", string(addr), "active", ufmt.Sprintf("%t", active))
}

// TransferAdmin hands admin to newAdmin. Admin only.
// @auth admin
func TransferAdmin(cur realm, newAdmin address) {
	requireAdmin(cur)
	if !newAdmin.IsValid() {
		fail("BAD_ADDRESS")
	}
	old := admin
	admin = newAdmin
	chain.Emit("AdminTransferred", "from", string(old), "to", string(newAdmin))
}

// AllowIntegrator lets a deployed realm call the listed write functions of
// other Legit realms. Admin only.
// @auth admin
func AllowIntegrator(cur realm, pkgPath, funcsCSV string) {
	requireAdmin(cur)
	if !validPath(pkgPath) || !validFuncList(funcsCSV) {
		fail("BAD_INPUT")
	}
	integrators.Set(pkgPath, funcsCSV)
	chain.Emit("IntegratorAllowed", "pkg", pkgPath, "funcs", funcsCSV)
}

// RevokeIntegrator removes a realm from the write allowlist.
// @auth admin
func RevokeIntegrator(cur realm, pkgPath string) {
	requireAdmin(cur)
	if _, removed := integrators.Remove(pkgPath); !removed {
		fail("UNKNOWN")
	}
	chain.Emit("IntegratorRevoked", "pkg", pkgPath)
}

// AllowToken allowlists a grc20reg token key for swaps.
// @auth admin
func AllowToken(cur realm, tokenPath, symbol string) {
	requireAdmin(cur)
	if !validPath(tokenPath) || !validName(symbol) {
		fail("BAD_INPUT")
	}
	tokens.Set(tokenPath, Token{Symbol: symbol, Active: true})
	chain.Emit("TokenAllowed", "path", tokenPath, "symbol", symbol)
}

// RevokeToken stops a token from being used in swaps.
// @auth admin
func RevokeToken(cur realm, tokenPath string) {
	requireAdmin(cur)
	v := tokens.Get(tokenPath)
	if v == nil {
		fail("UNKNOWN")
	}
	t := v.(Token)
	t.Active = false
	tokens.Set(tokenPath, t)
	chain.Emit("TokenRevoked", "path", tokenPath)
}

// ---------- reads ----------

// Admin returns the registry admin.
// @public
func Admin() address { return admin }

// IsIssuer reports whether addr is an active issuer of the given kind.
// @public
func IsIssuer(addr address, kind string) bool {
	is, ok := getIssuer(addr)
	return ok && is.Active && is.Kind == kind
}

// IsActiveIssuer reports whether addr is any active issuer.
// @public
func IsActiveIssuer(addr address) bool {
	is, ok := getIssuer(addr)
	return ok && is.Active
}

// IssuerKind returns the kind of an issuer ("" if unknown).
// @public
func IssuerKind(addr address) string {
	is, _ := getIssuer(addr)
	return is.Kind
}

// IssuerZone returns the zone of an issuer.
// @public
func IssuerZone(addr address) string {
	is, _ := getIssuer(addr)
	return is.Zone
}

// IsOutlet reports whether addr is an active outlet (kind outlet) whose issuer is active.
// @public
func IsOutlet(addr address) bool {
	o, ok := getOutlet(addr)
	return ok && o.Active && o.Kind == OutletKindOutlet && IsActiveIssuer(o.Issuer)
}

// IsCollector reports whether addr is an active collector in the zone whose issuer is active.
// @public
func IsCollector(addr address, zone string) bool {
	o, ok := getOutlet(addr)
	return ok && o.Active && o.Kind == OutletKindCollector && o.Zone == zone && IsActiveIssuer(o.Issuer)
}

// IssuerOf returns the issuer of an outlet/collector, or addr itself when addr is an issuer.
// @public
func IssuerOf(addr address) address {
	if o, ok := getOutlet(addr); ok {
		return o.Issuer
	}
	if _, ok := getIssuer(addr); ok {
		return addr
	}
	return ""
}

// ZoneOf returns the zone of an outlet or issuer.
// @public
func ZoneOf(addr address) string {
	if o, ok := getOutlet(addr); ok {
		return o.Zone
	}
	return IssuerZone(addr)
}

// IsActiveActor: any active issuer, or active outlet/collector under an active issuer.
// @public
func IsActiveActor(addr address) bool {
	if IsActiveIssuer(addr) {
		return true
	}
	o, ok := getOutlet(addr)
	return ok && o.Active && IsActiveIssuer(o.Issuer)
}

// NameOf returns the display name of an issuer or outlet.
// @public
func NameOf(addr address) string {
	if o, ok := getOutlet(addr); ok {
		return o.Name
	}
	is, _ := getIssuer(addr)
	return is.Name
}

// IntegratorAllowed reports whether a realm may call the given write function.
// @public
func IntegratorAllowed(pkgPath, fn string) bool {
	v := integrators.Get(pkgPath)
	if v == nil || fn == "" {
		return false
	}
	for _, f := range strings.Split(v.(string), ",") {
		if f == fn {
			return true
		}
	}
	return false
}

// TokenAllowed reports whether a token is allowlisted for swaps.
// @public
func TokenAllowed(tokenPath string) bool {
	v := tokens.Get(tokenPath)
	return v != nil && v.(Token).Active
}

// ---------- render ----------

func Render(path string) string {
	switch {
	case path == "":
		out := "# Legit registry\n\nSample/demo issuers are samples, not real companies.\n\n"
		out += ufmt.Sprintf("- issuers: %d\n- outlets & collectors: %d\n- integrators: %d\n\n", issuers.Size(), outlets.Size(), integrators.Size())
		out += "Routes: /issuers, /zone/<zone>, /integrators\n"
		return out
	case path == "issuers":
		return renderIssuers("")
	case path == "integrators":
		out := "# Allowed integrators\n\n"
		integrators.Iterate("", "", func(k string, v any) bool {
			out += ufmt.Sprintf("- `%s`: %s\n", sanitize.InlineText(k), sanitize.InlineText(v.(string)))
			return false
		})
		return out
	case strings.HasPrefix(path, "zone/"):
		z := strings.TrimPrefix(path, "zone/")
		if !validZone(z) {
			return "404"
		}
		return renderIssuers(z) + renderOutlets(z)
	}
	return "404"
}

func renderIssuers(zone string) string {
	out := "# Issuers\n\n"
	n := 0
	issuers.Iterate("", "", func(k string, v any) bool {
		is := v.(Issuer)
		if zone != "" && is.Zone != zone {
			return false
		}
		n++
		if n > 20 {
			return true
		}
		status := "active"
		if !is.Active {
			status = "revoked"
		}
		out += ufmt.Sprintf("- **%s** (%s, zone %s, %s) `%s`\n", sanitize.InlineText(is.Name), is.Kind, sanitize.InlineText(is.Zone), status, k)
		return false
	})
	return out
}

func renderOutlets(zone string) string {
	out := "\n## Outlets and collectors\n\n"
	n := 0
	outlets.Iterate("", "", func(k string, v any) bool {
		o := v.(Outlet)
		if o.Zone != zone {
			return false
		}
		n++
		if n > 20 {
			return true
		}
		out += ufmt.Sprintf("- **%s** (%s, active=%t) `%s`\n", sanitize.InlineText(o.Name), o.Kind, o.Active, k)
		return false
	})
	return out
}
