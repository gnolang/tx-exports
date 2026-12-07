// Package tavern_nft_reg is the NFT registry for Tavern Market
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// It mirrors gno.land/r/nt/grc20reg/v0, but for GRC721 collections:
// a collection realm registers its token (plus its metadata and
// royalty extension views) under the canonical key
// "<realm path>.<symbol>", and other realms — the marketplace —
// resolve the collection through the registry instead of importing
// the collection realm directly.
//
// The write wrapper TransferFrom is deliberately NON-crossing
// (`func TransferFrom(_ int, rlm realm, ...)`): it declaring-borrows
// into the registry without a realm-context change, so `rlm` stays
// the caller's own live cur and the RealmTeller binds the actor to
// the calling realm's address. The caller must have been approved by
// the token owner (via the collection's Approve / SetApprovalForAll);
// the registry never moves a token its caller is not entitled to.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Register is crossing and verifies the token originates from
//     the registering realm (Token.ID() must start with the key).
//   - Getters return values, never pointers to internal state.
//   - Render shows only registry keys and counts, no user text.
package tavern_nft_reg

import (
	"strings"

	"chain"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/fqname/v0"
	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/royalty/v0"
	"gno.land/p/nt/grc721/v0"
)

// entry is one registered collection: its core token plus the
// metadata and royalty extension views attached to it.
type entry struct {
	token *grc721.Token
	meta  *metadata.Metadata
	roy   *royalty.Royalty
}

var registry = avl.NewTree() // key (rlmPath.symbol) -> *entry

const registerEvent = "RegisterCollection"

// Register records a collection under its rlmPath.symbol key and
// returns that key. The token must originate from the registering
// realm, and a key can only be registered once. Call it from the
// collection realm's init with cross(cur).
func Register(cur realm, token *grc721.Token, meta *metadata.Metadata, roy *royalty.Royalty, slug string) string {
	if token == nil {
		panic("tavern_nft_reg: nil token")
	}
	if meta == nil {
		panic("tavern_nft_reg: nil metadata view")
	}
	if roy == nil {
		panic("tavern_nft_reg: nil royalty view")
	}
	if slug != "" {
		validateSlug(slug)
	}
	rlmPath := cur.Previous().PkgPath()
	key := fqname.Construct(rlmPath, token.GetSymbol())
	if !strings.HasPrefix(token.ID(), key+".") {
		panic("tavern_nft_reg: token must be registered from its own realm")
	}
	if registry.Has(key) {
		panic("tavern_nft_reg: collection already registered")
	}
	registry.Set(key, &entry{token: token, meta: meta, roy: roy})
	chain.Emit(
		registerEvent,
		"collection_key", key,
		"pkgpath", rlmPath,
		"slug", slug,
		"symbol", token.GetSymbol(),
	)
	return key
}

// Get returns the registered token for key, or nil if unknown.
func Get(key string) *grc721.Token {
	e := getEntry(key)
	if e == nil {
		return nil
	}
	return e.token
}

// MustGet returns the registered token for key, panicking if unknown.
func MustGet(key string) *grc721.Token {
	token := Get(key)
	if token == nil {
		panic("unknown collection: " + key)
	}
	return token
}

// GetMetadata returns the registered metadata view for key, or nil.
func GetMetadata(key string) *metadata.Metadata {
	e := getEntry(key)
	if e == nil {
		return nil
	}
	return e.meta
}

// MustGetMetadata returns the registered metadata view for key,
// panicking if unknown.
func MustGetMetadata(key string) *metadata.Metadata {
	meta := GetMetadata(key)
	if meta == nil {
		panic("unknown collection: " + key)
	}
	return meta
}

// GetRoyalty returns the registered royalty view for key, or nil.
func GetRoyalty(key string) *royalty.Royalty {
	e := getEntry(key)
	if e == nil {
		return nil
	}
	return e.roy
}

// MustGetRoyalty returns the registered royalty view for key,
// panicking if unknown.
func MustGetRoyalty(key string) *royalty.Royalty {
	roy := GetRoyalty(key)
	if roy == nil {
		panic("unknown collection: " + key)
	}
	return roy
}

// Has reports whether key is a registered collection.
func Has(key string) bool {
	return registry.Has(key)
}

func getEntry(key string) *entry {
	v := registry.Get(key)
	if v == nil {
		return nil
	}
	return v.(*entry)
}

// TransferFrom moves tid from `from` to `to`, spending the CALLING
// REALM's approval. Call it non-crossing, forwarding your own `cur`:
//
//	tavern_nft_reg.TransferFrom(0, cur, collectionKey, seller, buyer, tid)
//
// The actor is the calling realm (verified current by RealmTeller),
// so a stale or foreign cur is refused with ErrSpoofedRealm. Users
// move their own tokens through the collection realm's own entry
// points; the marketplace reaches this only after the seller
// approved it.
func TransferFrom(_ int, rlm realm, key string, from, to address, tid grc721.TokenID) error {
	return MustGet(key).RealmTeller(0, rlm).TransferFrom(0, rlm, from, to, tid)
}

func validateSlug(slug string) {
	if slug == "" {
		return
	}
	for _, c := range slug {
		if !isAlnum(c) && c != '_' && c != '-' {
			panic("tavern_nft_reg: invalid slug")
		}
	}
}

func isAlnum(c rune) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

// Render renders the registry for gnoweb: registered keys only.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Market — NFT Registry\n\n")
	b.WriteString("Registered collections:\n\n")
	registry.Iterate("", "", func(key string, value any) bool {
		b.WriteString("- " + key + "\n")
		return false
	})
	return b.String()
}
