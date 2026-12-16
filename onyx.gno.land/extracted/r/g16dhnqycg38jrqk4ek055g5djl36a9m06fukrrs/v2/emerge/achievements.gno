package emerge

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
)

type AchievementSpec struct {
	Key       string
	Name      string
	Desc      string
	SkinName  string
	SkinColor string
}

var achievementCatalog = []AchievementSpec{
	{
		Key:       "first_blood",
		Name:      "First Blood",
		Desc:      "Score your first confirmed frag in an on-chain recorded match",
		SkinName:  "Neon Crimson",
		SkinColor: "#ff1e56",
	},
	{
		Key:       "rampage",
		Name:      "Rampage",
		Desc:      "Hit a 5+ kill streak without dying",
		SkinName:  "Solar Gold",
		SkinColor: "#ffb703",
	},
	{
		Key:       "victor",
		Name:      "Arena Victor",
		Desc:      "Win a full match in any Emerge arena",
		SkinName:  "Emerald Pulse",
		SkinColor: "#00f59b",
	},
	{
		Key:       "sharpshooter",
		Name:      "Sharpshooter",
		Desc:      "Land 15+ kills in one match or reach 50 career kills",
		SkinName:  "Cyber Violet",
		SkinColor: "#9d4edd",
	},
	{
		Key:       "tactician",
		Name:      "Demolition Tactician",
		Desc:      "Win an objective match in Takeover, Plant & Defuse, or Capture the Flag",
		SkinName:  "Plasma Cyan",
		SkinColor: "#00bbf9",
	},
	{
		Key:       "veteran",
		Name:      "Tavern Veteran",
		Desc:      "Complete 5 recorded matches or reach 1100+ ELO rating",
		SkinName:  "Obsidian Chrome",
		SkinColor: "#f8f9fa",
	},
}

type MintedTrophy struct {
	TokenID string
	Owner   address
	Key     string
	Height  int64
}

var (
	trophyToken    *grc721.Token
	trophyLedger   *grc721.PrivateLedger
	nextTrophySeq  = 1
	tokenSpecs     avl.Tree // tokenID -> AchievementSpec
	badgeMintCount map[string]int
	recentMints    []*MintedTrophy
)

func init(cur realm) {
	trophyToken, trophyLedger = grc721.NewToken("Emerge Trophies", "EMTROPHY", 0, cur)
	badgeMintCount = make(map[string]int)
}

// Teller returns a read-only GRC721 interface for explorers and cross-realm readers.
func Teller() grc721.Teller {
	if trophyToken == nil {
		return nil
	}
	return trophyToken.ReadonlyTeller()
}

// CallerTeller returns a frame-scoped GRC721 teller allowing NFT holders to transfer or approve trophies.
func CallerTeller() grc721.Teller {
	if trophyLedger == nil {
		return nil
	}
	return trophyLedger.CallerTeller()
}

// TrophySupply returns how many GRC721 achievement trophies have been minted.
func TrophySupply() int64 {
	if trophyToken == nil {
		return 0
	}
	return trophyToken.TotalSupply()
}

func hasBadge(p *PlayerProfile, key string) bool {
	for _, b := range p.Badges {
		if b == key {
			return true
		}
	}
	return false
}

func playerHasSkinColor(p *PlayerProfile, hexLower string) bool {
	for _, spec := range achievementCatalog {
		if strings.ToLower(spec.SkinColor) == hexLower && hasBadge(p, spec.Key) {
			return true
		}
	}
	return false
}

func findAchievement(key string) (AchievementSpec, bool) {
	for _, s := range achievementCatalog {
		if s.Key == key {
			return s, true
		}
	}
	return AchievementSpec{}, false
}

func checkAndMintAchievements(p *PlayerProfile, mode string, matchKills, bestStreak int, won bool, height int64) []string {
	var unlocked []string
	tryUnlock := func(key string, cond bool) {
		if !cond || hasBadge(p, key) {
			return
		}
		spec, ok := findAchievement(key)
		if !ok {
			return
		}
		tidStr := strconv.Itoa(nextTrophySeq)
		nextTrophySeq++
		if err := trophyLedger.Mint(p.Addr, grc721.TokenID(tidStr)); err != nil {
			panic(err)
		}
		p.Badges = append(p.Badges, key)
		p.TokenIDs = append(p.TokenIDs, tidStr)
		tokenSpecs.Set(tidStr, spec)
		badgeMintCount[key] = badgeMintCount[key] + 1
		recentMints = append(recentMints, &MintedTrophy{
			TokenID: tidStr,
			Owner:   p.Addr,
			Key:     key,
			Height:  height,
		})
		unlocked = append(unlocked, key)
		chain.Emit(
			"AchievementMinted",
			"player", p.Addr.String(),
			"token_id", tidStr,
			"badge", key,
			"skin_color", spec.SkinColor,
		)
	}

	tryUnlock("first_blood", matchKills >= 1 || p.Kills >= 1)
	tryUnlock("rampage", bestStreak >= 5 || p.BestStreak >= 5)
	tryUnlock("victor", won || p.Wins >= 1)
	tryUnlock("sharpshooter", matchKills >= 15 || p.Kills >= 50)
	tryUnlock("tactician", won && (mode == "plant" || mode == "ctf" || mode == "zones"))
	tryUnlock("veteran", p.Matches >= 5 || p.Rating >= 1100)

	return unlocked
}

// TokenMetadata returns ERC721-compatible JSON metadata for a minted trophy token ID.
func TokenMetadata(tid string) string {
	v := tokenSpecs.Get(tid)
	if v == nil {
		return "{}"
	}
	spec := v.(AchievementSpec)
	var b strings.Builder
	b.WriteString(`{"token_id":`)
	b.WriteString(jsonQuote(tid))
	b.WriteString(`,"key":`)
	b.WriteString(jsonQuote(spec.Key))
	b.WriteString(`,"name":`)
	b.WriteString(jsonQuote("Emerge: " + spec.Name))
	b.WriteString(`,"description":`)
	b.WriteString(jsonQuote(spec.Desc))
	b.WriteString(`,"skin_name":`)
	b.WriteString(jsonQuote(spec.SkinName))
	b.WriteString(`,"skin_color":`)
	b.WriteString(jsonQuote(spec.SkinColor))
	b.WriteString(`}`)
	return b.String()
}
