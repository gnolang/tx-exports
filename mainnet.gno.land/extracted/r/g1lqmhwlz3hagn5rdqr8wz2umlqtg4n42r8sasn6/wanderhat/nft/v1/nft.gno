// Package nft makes every hatched Wanderhat gnome a soulbound GRC721 NFT.
//
// It uses the standard gno.land/p/nt/grc721 token, so wallets, indexers and
// other realms can read gnomes like any Gno NFT (BalanceOf, OwnerOf, the
// read-only Teller, the standard Transfer events). A gnome is proof of where
// its owner has been, so it can never be sold or moved: a ledger extension
// vetoes every transfer. The picture is live: TokenURI draws the gnome as it
// is now, with every item and level it has earned since minting.
package nft

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/gnomeart/v0"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const (
	name   = "Wanderhat Gnomes"
	symbol = "GNOME"
	webApp = "https://wanderhat.vercel.app"
)

var (
	token   *grc721.Token
	ledger  *grc721.PrivateLedger
	byOwner = avl.NewTree() // owner address -> token id
	owners  = avl.NewTree() // token id -> owner address
	minted  int

	// Test stand-ins for the Hearth; nil on chain.
	isHatched func(string) bool
	gnomeJSON func(string) string
)

func hatched(a string) bool {
	if isHatched != nil {
		return isHatched(a)
	}
	return hearth.IsHatched(a)
}

func gnomeOf(a string) string {
	if gnomeJSON != nil {
		return gnomeJSON(a)
	}
	return hearth.GnomeJSON(a)
}

// soulbound vetoes every transfer: gnomes stay with whoever earned them.
type soulbound struct{}

func (soulbound) ExtensionKind() string                    { return "soulbound" }
func (soulbound) OnMint(to address, tid grc721.TokenID)     {}
func (soulbound) OnTransfer(from, to address, tid grc721.TokenID) {
	panic("gnomes are soulbound: they stay with the wallet that earned them")
}
func (soulbound) OnBurn(tid grc721.TokenID) {}

// Mint turns your hatched gnome into its NFT (once per wallet, free apart from the fee).
func Mint(cur realm) string {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("mint from your own wallet")
	}
	who := prev.Address()
	if byOwner.Has(who.String()) {
		panic("your gnome is already an NFT")
	}
	if !hatched(who.String()) {
		panic("hatch your gnome first: get your first stamp at the Hearth")
	}
	if token == nil {
		token, ledger = grc721.NewToken(name, symbol, 0, cur)
		ledger.RegisterExtension(soulbound{})
	}
	minted++
	tid := strconv.Itoa(minted)
	if err := ledger.Mint(who, grc721.TokenID(tid)); err != nil {
		panic(err.Error())
	}
	byOwner.Set(who.String(), tid)
	owners.Set(tid, who.String())
	return tid
}

// ---- standard reads ----------------------------------------------------

func Name() string   { return name }
func Symbol() string { return symbol }

func TotalSupply() int64 { return int64(minted) }

func BalanceOf(owner address) int64 {
	if byOwner.Has(owner.String()) {
		return 1
	}
	return 0
}

// OwnerOf returns the wallet holding token tid ("" if none).
func OwnerOf(tid string) address {
	if v := owners.Get(tid); v != nil {
		return address(v.(string))
	}
	return ""
}

// TokenOf returns the token id of a wallet's gnome ("" if not minted).
func TokenOf(owner address) string {
	if v := byOwner.Get(owner.String()); v != nil {
		return v.(string)
	}
	return ""
}

// Teller is the standard read-only GRC721 view, for other realms.
// Its write methods refuse, and transfers are vetoed anyway.
func Teller() grc721.Teller {
	if token == nil {
		return nil
	}
	return token.ReadonlyTeller()
}

// TokenURI is the gnome's picture as it is right now (an SVG data URI).
func TokenURI(tid string) string {
	owner := OwnerOf(tid)
	if owner == "" {
		return ""
	}
	return gnomeart.DataURI(art(owner.String()))
}

// Transfer is the standard entry point wallets call to send an NFT. For
// gnomes it always fails: the soulbound extension vetoes the move.
func Transfer(cur realm, to address, tid string) {
	who := cur.Previous().Address()
	if OwnerOf(tid) != who {
		panic("not your gnome")
	}
	if err := ledger.TransferFrom(who, who, to, grc721.TokenID(tid)); err != nil {
		panic(err.Error())
	}
}

// IsSoulbound is always true; here so wallets and markets can tell.
func IsSoulbound() bool { return true }

// ---- drawing -------------------------------------------------------------

// art draws the owner's gnome from what the Hearth reports.
func art(owner string) string {
	j := gnomeOf(owner)
	var seed [32]byte
	if raw, err := hex.DecodeString(field(j, "seed")); err == nil && len(raw) == 32 {
		copy(seed[:], raw)
	}
	lvl, _ := strconv.Atoi(field(j, "level"))
	return gnomeart.Gnome(gnomeart.Roll(seed), list(j, "items"), lvl, field(j, "founder") == "true")
}

// field reads a top-level scalar from the Hearth's flat GnomeJSON.
func field(j, key string) string {
	i := strings.Index(j, `"`+key+`":`)
	if i < 0 {
		return ""
	}
	s := j[i+len(key)+3:]
	if strings.HasPrefix(s, `"`) {
		if e := strings.IndexByte(s[1:], '"'); e >= 0 {
			return s[1 : 1+e]
		}
		return ""
	}
	e := strings.IndexAny(s, ",}")
	if e < 0 {
		return s
	}
	return s[:e]
}

// list reads a top-level array of plain strings from GnomeJSON.
func list(j, key string) []string {
	i := strings.Index(j, `"`+key+`":[`)
	if i < 0 {
		return nil
	}
	s := j[i+len(key)+4:]
	e := strings.IndexByte(s, ']')
	if e <= 0 {
		return nil
	}
	var out []string
	for _, p := range strings.Split(s[:e], ",") {
		out = append(out, strings.Trim(p, `"`))
	}
	return out
}

// ---- page -----------------------------------------------------------------

func Render(path string) string {
	var b strings.Builder
	if strings.HasPrefix(path, "token/") {
		tid := strings.TrimPrefix(path, "token/")
		owner := OwnerOf(tid)
		if owner == "" {
			return "# No such gnome NFT\n\n[All gnome NFTs](:)\n"
		}
		b.WriteString("# " + name + " #" + tid + "\n\n")
		b.WriteString(gnomeart.Image("gnome #"+tid, art(owner.String())) + "\n\n")
		b.WriteString("Held by `" + owner.String() + "` · **soulbound** (cannot be sold or moved) · the picture updates as the gnome earns stamps.\n\n")
		b.WriteString("[See it on the website](" + webApp + "/g/" + owner.String() + ") · [All gnome NFTs](:)\n")
		return b.String()
	}
	b.WriteString("# " + name + " (" + symbol + ")\n\n")
	b.WriteString("Every hatched [Wanderhat](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1) gnome can become a standard **GRC721** NFT. ")
	b.WriteString("Gnomes are **soulbound**: a ledger extension refuses every transfer, so a gnome always proves where *its own* owner has been.\n\n")
	b.WriteString("**" + strconv.Itoa(minted) + "** minted · [Mint yours]($help&func=Mint)\n\n")
	if minted > 0 {
		b.WriteString("| # | Holder |\n|---|---|\n")
		for i := minted; i >= 1 && i > minted-30; i-- {
			tid := strconv.Itoa(i)
			o := OwnerOf(tid).String()
			b.WriteString("| [" + tid + "](:token/" + tid + ") | `" + o[:7] + "…" + o[len(o)-4:] + "` |\n")
		}
	}
	return b.String()
}
