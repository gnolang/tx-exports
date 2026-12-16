// Package certs holds the Dungnome certificates: soulbound GRC721 tokens a
// hero earns by finishing an act of the tower, and one for finishing all of
// it (Gno Builder).
//
// Only the Dungnome core realm may issue certificates; it checks the hero's
// cleared floors first. Certificates cannot be transferred: the ledger never
// leaves this realm, there is no transfer function, and a soulbound extension
// aborts any transfer that would slip through anyway. Each certificate's image
// is an SVG built on-chain.
package certs

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ownable/v0"
)

const (
	name   = "Dungnome Certificates"
	symbol = "DNCERT"
)

// Cert is one issued certificate.
type Cert struct {
	ID     string // token id, "<kind>:<address>"
	Kind   string // "act1", "act2", "act3" or "builder"
	Title  string // e.g. "Act II · The Inner Halls"
	Holder string
	Height int64 // block height when it was issued
}

var (
	token  *grc721.Token
	ledger *grc721.PrivateLedger
	meta   *metadata.Metadata
	metaLd *metadata.Ledger

	admin  *ownable.Ownable // deployer; may only change the issuer
	issuer string           // realm path allowed to issue
	self   string           // this realm's path

	certs  = avl.NewTree() // token id -> *Cert
	recent []string        // latest token ids first, at most 20
)

func init(cur realm) {
	admin = ownable.NewWithAddress(unsafe.OriginCaller())
	self = cur.PkgPath()
	issuer = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
	token, ledger = grc721.NewToken(name, symbol, 0, cur)
	meta, metaLd = metadata.NewMetadata(ledger)
	ledger.RegisterExtension(soulbound{})
}

// soulbound vetoes every transfer. Mints and burns are allowed.
type soulbound struct{}

func (soulbound) ExtensionKind() string                         { return "soulbound" }
func (soulbound) OnMint(to address, tid grc721.TokenID)         {}
func (soulbound) OnBurn(tid grc721.TokenID)                     {}
func (soulbound) OnTransfer(from, to address, tid grc721.TokenID) { panic("certificates are soulbound") }

// Issue mints the certificate kind to hero. Only the issuer realm (the
// Dungnome core) may call it, after checking that hero earned it.
func Issue(cur realm, hero address, kind, title string) string {
	if cur.Previous().PkgPath() != issuer {
		panic("only " + issuer + " may issue certificates")
	}
	tid := kind + ":" + hero.String()
	if certs.Has(tid) {
		panic("certificate " + tid + " was already issued")
	}
	if err := ledger.Mint(hero, grc721.TokenID(tid)); err != nil {
		panic(err.Error())
	}
	c := &Cert{ID: tid, Kind: kind, Title: title, Holder: hero.String(), Height: runtime.ChainHeight()}
	certs.Set(tid, c)
	uri := imageURI(c)
	if err := metaLd.SetTokenURI(grc721.TokenID(tid), uri); err != nil {
		panic(err.Error())
	}
	if err := metaLd.SetTokenMetadata(grc721.TokenID(tid), metadata.Data{
		Name:        name + " · " + title,
		Description: "Awarded by the Dungnome tower to " + hero.String() + " for clearing " + title + ". Soulbound: it cannot be transferred.",
		Image:       uri,
		Attributes:  []metadata.Trait{{TraitType: "kind", Value: kind}, {TraitType: "block", Value: strconv.FormatInt(c.Height, 10)}},
	}); err != nil {
		panic(err.Error())
	}
	recent = append([]string{tid}, recent...)
	if len(recent) > 20 {
		recent = recent[:20]
	}
	chain.Emit("CertificateIssued", "id", tid, "kind", kind, "holder", hero.String())
	return tid
}

// SetIssuer moves issuing to another core realm, e.g. a later core version.
// Only the admin may call it.
func SetIssuer(cur realm, path string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	issuer = path
}

// ---------------- Read API (GRC721 style) ----------------

func Name() string        { return token.GetName() }
func Symbol() string      { return token.GetSymbol() }
func TotalSupply() int64  { return token.TotalSupply() }
func Issuer() string      { return issuer }
func TokenID() string     { return token.ID() }

func BalanceOf(owner address) int64 {
	n, _ := token.BalanceOf(owner)
	return n
}

// OwnerOf returns the holder of tid, or an empty address when it does not exist.
func OwnerOf(tid string) address {
	a, err := token.OwnerOf(grc721.TokenID(tid))
	if err != nil {
		return ""
	}
	return a
}

// TokenURI returns the data URI of the certificate image, "" when missing.
func TokenURI(tid string) string {
	u, err := meta.TokenURI(grc721.TokenID(tid))
	if err != nil {
		return ""
	}
	return u
}

// Has reports whether hero holds the certificate kind.
func Has(hero address, kind string) bool { return certs.Has(kind + ":" + hero.String()) }

// Get returns a copy of the certificate tid and whether it exists.
func Get(tid string) (Cert, bool) {
	v := certs.Get(tid)
	if v == nil {
		return Cert{}, false
	}
	return *(v.(*Cert)), true
}

// ---------------- Image ----------------

// imageURI draws the certificate as a parchment SVG.
func imageURI(c *Cert) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="360" height="220" viewBox="0 0 360 220" font-family="monospace" text-anchor="middle">`)
	b.WriteString(`<rect width="360" height="220" fill="#1a1c2c"/>`)
	b.WriteString(`<rect x="8" y="8" width="344" height="204" fill="#f4e4c1" stroke="#b06c3a" stroke-width="6"/>`)
	b.WriteString(`<rect x="20" y="20" width="320" height="180" fill="none" stroke="#7a4a2a" stroke-width="2" stroke-dasharray="4 4"/>`)
	b.WriteString(`<text x="180" y="52" font-size="22" font-weight="bold" fill="#1a1c2c">DUNGNOME</text>`)
	b.WriteString(`<text x="180" y="76" font-size="11" fill="#7a4a2a">CERTIFICATE OF THE TOWER</text>`)
	b.WriteString(`<text x="180" y="110" font-size="16" fill="#5d275d">` + escape(c.Title) + `</text>`)
	b.WriteString(`<text x="180" y="138" font-size="10" fill="#333c57">awarded to</text>`)
	b.WriteString(`<text x="180" y="156" font-size="10" fill="#1a1c2c">` + escape(c.Holder) + `</text>`)
	b.WriteString(`<text x="180" y="184" font-size="10" fill="#333c57">block #` + strconv.FormatInt(c.Height, 10) + ` · soulbound</text>`)
	b.WriteString(`<circle cx="312" cy="176" r="14" fill="#ffcd75" stroke="#ef7d57" stroke-width="3"/>`)
	b.WriteString(`</svg>`)
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String()))
}

func escape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")
	return r.Replace(s)
}

// ---------------- gnoweb ----------------

// Render shows the latest certificates, one certificate (cert/<id>) or the
// certificates of one hero (holder/<address>).
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "cert/"):
		return renderCert(strings.TrimPrefix(path, "cert/"))
	case strings.HasPrefix(path, "holder/"):
		return renderHolder(strings.TrimPrefix(path, "holder/"))
	}
	var b strings.Builder
	b.WriteString("# " + name + "\n\n")
	b.WriteString("Soulbound GRC721 certificates for heroes of the Dungnome tower: one for each act, and **Gno Builder** for the whole tower. " +
		"Claim yours with `ClaimCertificate` in the [Dungnome realm](" + strings.TrimPrefix(issuer, "gno.land") + ":help).\n\n")
	b.WriteString("**Issued:** " + strconv.FormatInt(token.TotalSupply(), 10) + "\n\n## Latest\n\n")
	if len(recent) == 0 {
		b.WriteString("*No certificate has been issued yet.*\n")
	}
	for _, tid := range recent {
		c := certs.Get(tid).(*Cert)
		b.WriteString("- [" + c.Title + "](" + link("cert/"+tid) + ") · " + short(c.Holder) + " · block #" + strconv.FormatInt(c.Height, 10) + "\n")
	}
	return b.String()
}

func renderCert(tid string) string {
	v := certs.Get(tid)
	if v == nil {
		return "# Not found\n\nNo certificate with that id.\n\n[← certificates](" + link("") + ")\n"
	}
	c := v.(*Cert)
	return "# " + c.Title + "\n\n![certificate](" + TokenURI(tid) + ")\n\n" +
		"- **Holder:** [" + c.Holder + "](" + link("holder/"+c.Holder) + ")\n" +
		"- **Issued at block:** #" + strconv.FormatInt(c.Height, 10) + "\n" +
		"- **Token:** `" + token.ID() + "` · id `" + tid + "`\n" +
		"- **Soulbound:** it cannot be transferred.\n\n[← certificates](" + link("") + ")\n"
}

func renderHolder(addr string) string {
	if !address(addr).IsValid() {
		return "# Not found\n\nThat is not an address.\n\n[← certificates](" + link("") + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Certificates of " + short(addr) + "\n\n")
	n := 0
	for _, kind := range []string{"act1", "act2", "act3", "builder"} {
		tid := kind + ":" + addr
		if v := certs.Get(tid); v != nil {
			c := v.(*Cert)
			b.WriteString("[![" + c.Title + "](" + TokenURI(tid) + ")](" + link("cert/"+tid) + ")\n\n")
			n++
		}
	}
	if n == 0 {
		b.WriteString("*No certificates yet.*\n\n")
	}
	b.WriteString("[← certificates](" + link("") + ")\n")
	return b.String()
}

func link(path string) string {
	return strings.TrimPrefix(self, "gno.land") + ":" + path
}

func short(addr string) string {
	if len(addr) < 14 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
