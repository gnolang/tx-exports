// Package claimreg: list-first, claim-later directory (spike c1-claim).
// Anyone may LIST a service endpoint (unverified). The real owner CLAIMS it:
//   - Claim:        caller key == the g1 address in the endpoint's namespace
//                   (gno.land/r/<g1addr>/...). Only that key can deploy there.
//   - ClaimAsRealm: the endpoint realm itself calls in; its PkgPath must
//                   match the endpoint. Also proves the realm exists.
package claimreg

import (
	"chain/runtime"
	"strconv"
	"strings"
)

const maxOpenPerLister = 20

type Listing struct {
	Name      string
	Caps      []string
	Endpoint  string // "<pkgpath>:<Func>"
	Lister    address
	Owner     address // zero until claimed
	Status    string  // "unverified" | "claimed-by-key" | "claimed-by-realm"
	Since     int64
	ClaimedAt int64
}

var (
	byName     = map[string]*Listing{}
	byEndpoint = map[string]string{}
	openBy     = map[string]int{} // lister -> unclaimed listings
	order      []string
)

// List adds an unverified listing for an endpoint. Anyone can do this.
func List(cur realm, name, caps, endpoint string) string {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	if name == "" || len(name) > 32 {
		return "error: bad name"
	}
	if _, ok := byName[name]; ok {
		return "error: name taken"
	}
	pkg, ok := pkgOf(endpoint)
	if !ok {
		return "error: bad endpoint (want gno.land/r/...:<Func>)"
	}
	_ = pkg
	if prev, ok := byEndpoint[endpoint]; ok {
		return "error: endpoint already listed as " + prev
	}
	cs := parseCaps(caps)
	if len(cs) == 0 {
		return "error: no capabilities"
	}
	if openBy[caller.String()] >= maxOpenPerLister {
		return "error: too many unclaimed listings"
	}
	l := &Listing{Name: name, Caps: cs, Endpoint: endpoint, Lister: caller, Status: "unverified", Since: runtime.ChainHeight()}
	byName[name] = l
	byEndpoint[endpoint] = name
	openBy[caller.String()]++
	order = append(order, name)
	return "listed:" + name + " (unverified)"
}

// Claim: the key that owns the endpoint's address namespace claims it.
func Claim(cur realm, name string) string {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	l, ok := byName[name]
	if !ok {
		return "error: not found"
	}
	if l.Status != "unverified" {
		return "error: already " + l.Status
	}
	ns, ok := namespaceAddr(l.Endpoint)
	if !ok {
		return "error: not an address namespace; the realm must call ClaimAsRealm"
	}
	if ns != caller {
		return "error: caller is not the namespace owner " + ns.String()
	}
	return settle(l, caller, "claimed-by-key")
}

// ClaimAsRealm: the endpoint realm calls this itself (cross call).
func ClaimAsRealm(cur realm, name string) string {
	prev := cur.Previous()
	if prev.IsUser() {
		return "error: must be called by a realm"
	}
	l, ok := byName[name]
	if !ok {
		return "error: not found"
	}
	if l.Status != "unverified" {
		return "error: already " + l.Status
	}
	pkg, _ := pkgOf(l.Endpoint)
	if prev.PkgPath() != pkg {
		return "error: caller realm " + prev.PkgPath() + " is not " + pkg
	}
	return settle(l, prev.Address(), "claimed-by-realm")
}

// Unlist: the lister may withdraw an unclaimed listing; the owner after claim.
func Unlist(cur realm, name string) string {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	l, ok := byName[name]
	if !ok {
		return "error: not found"
	}
	if l.Status == "unverified" {
		if caller != l.Lister {
			return "error: only the lister can unlist an unclaimed listing"
		}
		openBy[l.Lister.String()]--
	} else if caller != l.Owner {
		return "error: only the owner can unlist a claimed listing"
	}
	delete(byName, name)
	delete(byEndpoint, l.Endpoint)
	for i, n := range order {
		if n == name {
			order = append(order[:i], order[i+1:]...)
			break
		}
	}
	return "unlisted:" + name
}

func settle(l *Listing, owner address, status string) string {
	l.Owner = owner
	l.Status = status
	l.ClaimedAt = runtime.ChainHeight()
	openBy[l.Lister.String()]--
	return status + ":" + l.Name
}

// pkgOf returns the pkgpath part of "<pkgpath>:<Func>".
func pkgOf(endpoint string) (string, bool) {
	if len(endpoint) > 160 {
		return "", false
	}
	i := strings.LastIndex(endpoint, ":")
	if i <= 0 || i == len(endpoint)-1 {
		return "", false
	}
	pkg := endpoint[:i]
	if !strings.HasPrefix(pkg, "gno.land/r/") {
		return "", false
	}
	return pkg, true
}

// namespaceAddr returns <g1addr> from gno.land/r/<g1addr>/..., if valid.
func namespaceAddr(endpoint string) (address, bool) {
	pkg, ok := pkgOf(endpoint)
	if !ok {
		return "", false
	}
	rest := strings.TrimPrefix(pkg, "gno.land/r/")
	seg := strings.SplitN(rest, "/", 2)[0]
	a := address(seg)
	if !a.IsValid() {
		return "", false
	}
	return a, true
}

func parseCaps(caps string) []string {
	var cs []string
	for _, c := range strings.Split(caps, ",") {
		c = strings.ToLower(strings.TrimSpace(c))
		if c != "" && len(c) <= 24 {
			cs = append(cs, c)
		}
		if len(cs) >= 8 {
			break
		}
	}
	return cs
}

// Reads (vm/qeval).
func Count() int { return len(order) }

func Get(name string) string {
	l, ok := byName[name]
	if !ok {
		return "not found"
	}
	return card(l)
}

func Status(name string) string {
	l, ok := byName[name]
	if !ok {
		return "not found"
	}
	return l.Status
}

func ByCap(capability string) string {
	c := strings.ToLower(strings.TrimSpace(capability))
	out := ""
	for _, n := range order {
		l := byName[n]
		for _, hc := range l.Caps {
			if hc == c {
				out += card(l) + "\n"
				break
			}
		}
	}
	if out == "" {
		return "none with cap " + c
	}
	return out
}

func card(l *Listing) string {
	out := "## " + l.Name + " [" + l.Status + "]\n\n"
	out += "- **endpoint:** " + l.Endpoint + "\n"
	out += "- **capabilities:** " + strings.Join(l.Caps, ", ") + "\n"
	out += "- **listed by:** `" + l.Lister.String() + "` at height " + strconv.FormatInt(l.Since, 10) + "\n"
	if l.Status != "unverified" {
		out += "- **owner:** `" + l.Owner.String() + "` (" + l.Status + " at height " + strconv.FormatInt(l.ClaimedAt, 10) + ")\n"
	} else {
		out += "- **owner:** unclaimed. The namespace key can call Claim, or the realm can call ClaimAsRealm.\n"
	}
	return out
}

func Render(path string) string {
	out := "# Claim registry (spike)\n\nAnyone lists. Owners claim.\n\n"
	if path != "" {
		if l, ok := byName[path]; ok {
			return out + card(l)
		}
		return out + ByCap(path)
	}
	if len(order) == 0 {
		return out + "_No listings yet._\n"
	}
	for _, n := range order {
		out += "- [`" + n + "`](:" + n + ") " + byName[n].Status + ", " + strings.Join(byName[n].Caps, ", ") + "\n"
	}
	return out
}
