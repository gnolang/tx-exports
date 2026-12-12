package dungnome

// Certificates: soulbound GRC721 tokens in the certs realm. A hero claims one
// after clearing every floor of an act ("act1", "act2", "act3"), and
// "builder" after clearing all three acts. The core checks the floors; the
// certs realm only mints for the core.

import (
	"strconv"
	"strings"

	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/certs"
)

// CertKinds lists the certificates in the order they are usually earned.
var certKinds = []string{"act1", "act2", "act3", "builder"}

// certActs returns the acts a certificate covers and its title.
func certActs(kind string) ([]int, string) {
	switch kind {
	case "act1":
		return []int{1}, actName(1)
	case "act2":
		return []int{2}, actName(2)
	case "act3":
		return []int{3}, actName(3)
	case "builder":
		return []int{1, 2, 3}, "Gno Builder"
	}
	panic("unknown certificate " + strconv.Quote(kind) + "; use act1, act2, act3 or builder")
}

// missingFor returns the floors h still has to clear for kind, in tower
// order. It panics when an act has no floors yet.
func missingFor(h *Hero, kind string) []string {
	acts, _ := certActs(kind)
	var missing []string
	for _, act := range acts {
		n := 0
		for _, f := range tower {
			if f.info.Act != act {
				continue
			}
			n++
			if h == nil || !h.hasCleared(f.info.ID) {
				missing = append(missing, strings.ToUpper(f.info.ID))
			}
		}
		if n == 0 {
			panic(actName(act) + " has no floors yet")
		}
	}
	return missing
}

// ClaimCertificate mints the soulbound certificate kind ("act1", "act2",
// "act3" or "builder") to you. Call it directly from your wallet, after
// clearing every floor the certificate covers.
func ClaimCertificate(cur realm, kind string) string {
	assertOpen()
	who := walletCaller(cur, "ClaimCertificate")
	h := heroOrNil(who)
	if h == nil {
		panic("enter the tower first: call Enter")
	}
	_, title := certActs(kind)
	if missing := missingFor(h, kind); len(missing) > 0 {
		panic("clear " + strings.Join(missing, ", ") + " first")
	}
	if certs.Has(address(who), kind) {
		panic("you already hold the " + title + " certificate")
	}
	return "certificate " + certs.Issue(cross(cur), address(who), kind, title)
}

// CertView is the state of one certificate for one hero.
type CertView struct {
	Kind    string
	Title   string
	Held    bool
	Missing []string // floors still to clear, empty when claimable or held
}

// Certificates returns every certificate kind for addr: held, claimable
// (not held, nothing missing) or still locked.
func Certificates(addr address) []CertView {
	h := heroOrNil(addr.String())
	out := make([]CertView, 0, len(certKinds))
	for _, kind := range certKinds {
		_, title := certActs(kind)
		v := CertView{Kind: kind, Title: title, Held: certs.Has(addr, kind), Missing: []string{}}
		if !v.Held {
			v.Missing = safeMissing(h, kind)
		}
		out = append(out, v)
	}
	return out
}

// safeMissing is missingFor for read paths: an act without floors counts as
// one missing entry instead of a panic.
func safeMissing(h *Hero, kind string) (out []string) {
	defer func() {
		if r := recover(); r != nil {
			out = []string{"(floors not open yet)"}
		}
	}()
	return missingFor(h, kind)
}

// writeCertificates adds the certificates section to a hero page.
func writeCertificates(b *strings.Builder, addr string) {
	b.WriteString("\n## Certificates\n\n")
	for _, c := range Certificates(address(addr)) {
		switch {
		case c.Held:
			b.WriteString("- 📜 **" + c.Title + "** · [view](" + strings.TrimPrefix(certsPath, "gno.land") + ":holder/" + addr + ")\n")
		case len(c.Missing) == 0:
			b.WriteString("- ✨ **" + c.Title + "** · ready to claim: `ClaimCertificate(\"" + c.Kind + "\")`\n")
		default:
			b.WriteString("- 🔒 " + c.Title + " · still to clear: " + strings.Join(c.Missing, ", ") + "\n")
		}
	}
}

const certsPath = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/certs"
