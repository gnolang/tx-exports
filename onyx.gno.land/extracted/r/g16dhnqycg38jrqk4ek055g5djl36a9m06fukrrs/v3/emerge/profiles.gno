package emerge

import (
	"chain"
	"errors"
	"strings"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v3/emerge_elo"
	"gno.land/p/nt/avl/v0"
)

var (
	ErrUserCallOnly  = errors.New("emerge: only direct user calls are accepted")
	ErrCallsignTaken = errors.New("emerge: callsign is already claimed by another player")
	ErrSkinLocked    = errors.New("emerge: skin color requires unlocking its GRC721 achievement trophy")
)

// Default base swatches available to every player from day one.
var baseColors = []string{
	"#ff5a5f", "#3ec1ff", "#ffd23f", "#7bdb6a", "#c77dff",
	"#ff9f43", "#4ef0d0", "#ff6fb5", "#a0a8ff", "#e8e8e8",
}

type PlayerProfile struct {
	Addr       address
	Callsign   string
	Color      string
	Primary    string
	Secondary  string
	Verified   bool
	Rating     int
	PeakRating int
	Matches    int
	Wins       int
	Kills      int
	Deaths     int
	BestStreak int
	TotalScore int
	MapWins    map[string]int
	MapKills   map[string]int
	ModeWins   map[string]int
	ModeKills  map[string]int
	Badges        []string // unlocked achievement keys
	TokenIDs      []string // minted GRC721 token IDs
	ClanTag       string   // 2-5 char uppercase clan tag (optional)
	BountiesDone  int
	BountyStreak  int
	LastBountyDay int
}

var (
	players        avl.Tree // address.String() -> *PlayerProfile
	callsignOwners avl.Tree // strings.ToLower(callsign) -> address
	allPlayers     []*PlayerProfile
)

func isBaseColor(hex string) bool {
	low := strings.ToLower(hex)
	for _, c := range baseColors {
		if c == low {
			return true
		}
	}
	return false
}

func getOrCreatePlayer(addr address) *PlayerProfile {
	if v := players.Get(addr.String()); v != nil {
		return v.(*PlayerProfile)
	}
	s := addr.String()
	short := "Hopper"
	if len(s) >= 10 {
		short = "Hop_" + s[len(s)-4:]
	}
	p := &PlayerProfile{
		Addr:       addr,
		Callsign:   short,
		Color:      "#3ec1ff",
		Primary:    "rifle",
		Secondary:  "pistol",
		Verified:   false,
		Rating:     emerge_elo.InitialRating,
		PeakRating: emerge_elo.InitialRating,
		MapWins:    make(map[string]int),
		MapKills:   make(map[string]int),
		ModeWins:   make(map[string]int),
		ModeKills:  make(map[string]int),
	}
	players.Set(s, p)
	allPlayers = append(allPlayers, p)
	return p
}

// SetProfile claims or updates a player's unique on-chain callsign, accent/skin color, and default weapon loadout.
func SetProfile(cur realm, callsign, colorHex, primary, secondary string) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	caller := cur.Previous().Address()
	if err := emerge_elo.ValidateCallsign(callsign); err != nil {
		panic(err)
	}
	if !emerge_elo.IsValidHexColor(colorHex) {
		panic(emerge_elo.ErrBadColor)
	}
	if err := emerge_elo.ValidateLoadout(primary, secondary); err != nil {
		panic(err)
	}

	normColor := strings.ToLower(colorHex)
	p := getOrCreatePlayer(caller)
	if !isBaseColor(normColor) && !playerHasSkinColor(p, normColor) {
		panic(ErrSkinLocked)
	}

	key := strings.ToLower(callsign)
	if existing := callsignOwners.Get(key); existing != nil {
		if existing.(address) != caller {
			panic(ErrCallsignTaken)
		}
	}

	// Release previous claimed callsign if changing names
	if p.Verified {
		oldKey := strings.ToLower(p.Callsign)
		if oldKey != key {
			callsignOwners.Remove(oldKey)
		}
	}

	callsignOwners.Set(key, caller)
	p.Callsign = callsign
	p.Color = normColor
	p.Primary = primary
	p.Secondary = secondary
	p.Verified = true

	chain.Emit(
		"ProfileUpdated",
		"player", caller.String(),
		"callsign", callsign,
		"color", normColor,
		"primary", primary,
		"secondary", secondary,
	)
}

// ResolveCallsign returns the owner address string for a claimed callsign, or "" if unclaimed.
// Exported for cross-realm composability.
func ResolveCallsign(callsign string) string {
	if v := callsignOwners.Get(strings.ToLower(strings.TrimSpace(callsign))); v != nil {
		return v.(address).String()
	}
	return ""
}

// GetPlayerRating returns a player's current ELO rating (or 1000 if unranked).
// Exported for cross-realm composability.
func GetPlayerRating(addr address) int {
	if v := players.Get(addr.String()); v != nil {
		return v.(*PlayerProfile).Rating
	}
	return emerge_elo.InitialRating
}

// IsVerifiedPlayer reports whether addr has claimed a verified callsign profile.
func IsVerifiedPlayer(addr address) bool {
	if v := players.Get(addr.String()); v != nil {
		return v.(*PlayerProfile).Verified
	}
	return false
}

// PlayerCount returns the total number of addresses tracked by the realm.
func PlayerCount() int {
	return len(allPlayers)
}
