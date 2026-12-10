// Package badges721 turns Hexhold season badges into GRC721 tokens.
//
// The season world gives a soulbound badge to the podium of every finished
// season and keeps it under the player's address. Here a badge holder can
// claim the same badge once as a token of the "Hexhold Badges" collection,
// so wallets and indexers that read GRC721 can show it.
//
// The tokens stay soulbound: this realm keeps the ledger to itself and has
// no function that transfers, approves or burns. The world realm is only
// read; it does not know this realm exists.
package badges721

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v5"
)

const worldPath = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v5"

var (
	token  *grc721.Token
	ledger *grc721.PrivateLedger
	claims []pages.Badge // in the order they were claimed

	// badgesOf stands in for the world in tests.
	badgesOf func(addr string) string
)

func init(cur realm) {
	token, ledger = grc721.NewToken("Hexhold Badges", "HXB", seqid.ID(1), cur)
}

// Claim mints the caller's badge for a season as a token and returns its ID,
// "S<season>-R<place>". Each badge can be claimed once.
func Claim(cur realm, season int) string {
	caller := cur.Previous().Address()
	rank, score, ok := find(worldBadges(caller.String()), season)
	if !ok {
		panic("no badge for season " + strconv.Itoa(season) + " at " + caller.String())
	}
	tid := TokenID(season, rank)
	if _, err := token.OwnerOf(grc721.TokenID(tid)); err == nil {
		panic("badge " + tid + " is already claimed")
	}
	if err := ledger.Mint(caller, grc721.TokenID(tid)); err != nil {
		panic(err.Error())
	}
	claims = append(claims, pages.Badge{Owner: caller, Season: season, Rank: rank, Score: score})
	chain.Emit("BadgeClaimed", "season", strconv.Itoa(season), "rank", strconv.Itoa(rank), "owner", caller.String(), "token", tid)
	return tid
}

// worldBadges reads an address's badges from the world as JSON,
// [[season,rank,score],...].
func worldBadges(addr string) string {
	if badgesOf != nil {
		return badgesOf(addr)
	}
	return world.Badges(addr)
}

// TokenID names the token of a season's place. One person holds a place.
func TokenID(season, rank int) string {
	return "S" + strconv.Itoa(season) + "-R" + strconv.Itoa(rank)
}

// find reads the place and score of one season from the world's badge list.
func find(list string, season int) (rank, score int, ok bool) {
	for _, item := range strings.Split(strings.Trim(list, "[]"), "],[") {
		f := strings.Split(item, ",")
		if len(f) != 3 {
			continue
		}
		s, _ := strconv.Atoi(f[0])
		if s != season {
			continue
		}
		rank, _ = strconv.Atoi(f[1])
		score, _ = strconv.Atoi(f[2])
		return rank, score, rank > 0
	}
	return 0, 0, false
}

// The read side of GRC721. There is no write side: the tokens do not move.

func Name() string          { return token.GetName() }
func Symbol() string        { return token.GetSymbol() }
func TotalSupply() int64    { return token.TotalSupply() }
func Teller() grc721.Teller { return token.ReadonlyTeller() }

func BalanceOf(owner address) int64 {
	n, _ := token.BalanceOf(owner)
	return n
}

func OwnerOf(tid string) (address, error) {
	return token.OwnerOf(grc721.TokenID(tid))
}

// Claimed lists the tokens of an address as JSON, ["S1-R1",...], for the
// web client to know which badges are still to claim.
func Claimed(owner string) string {
	var ids []string
	for _, c := range claims {
		if c.Owner.String() == owner {
			ids = append(ids, strconv.Quote(TokenID(c.Season, c.Rank)))
		}
	}
	return "[" + strings.Join(ids, ",") + "]"
}

func Render(string) string {
	var b strings.Builder
	b.WriteString("# Hexhold Badges ($HXB)\n\n")
	b.WriteString("The podium of every [Hexhold season](" + worldPath + ":badges) earns a soulbound badge in the world realm. " +
		"Its holder can claim it here, once, as a GRC721 token. The tokens are soulbound too: this realm has no transfer, " +
		"approve or burn function.\n\n")
	b.WriteString("**Claimed:** " + strconv.FormatInt(token.TotalSupply(), 10) + "\n\n")
	if len(claims) > 0 {
		b.WriteString("| Token | Badge | Holder |\n|---|---|---|\n")
		for i := len(claims) - 1; i >= 0; i-- {
			c := claims[i]
			b.WriteString("| `" + TokenID(c.Season, c.Rank) + "` | " + c.Line(worldPath) + " | `" + pages.Short(c.Owner) + "` |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Claim yours\n\nSign with the address that holds the badge.\n\n")
	b.WriteString("<gno-form exec=\"Claim\">\n  <gno-input name=\"season\" type=\"number\" description=\"Season number\" />\n</gno-form>\n")
	return b.String()
}
