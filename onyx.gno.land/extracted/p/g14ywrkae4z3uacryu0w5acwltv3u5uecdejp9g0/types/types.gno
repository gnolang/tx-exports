// Package types holds the shared value types for RealmCraft.
//
// It is a pure package: no realm state, no imports of realms, no crossing
// functions. Realms exchange these types by value only.
package types

// Realm paths. Every realm hardcodes its own module path in gnomod.toml;
// these constants are the single source of truth for interrealm caller
// checks (cur.Previous().PkgPath() == RealmX).
const (
	RealmWorld       = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/world"
	RealmPlayers     = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	RealmCultivation = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	RealmArtifacts   = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	RealmTechniques  = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
	RealmSects       = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/sects"
	RealmCrafting    = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/crafting"
	RealmQuests      = "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/quests"
)

// Stage is a cultivation stage, 0 (Mortal) through 7 (Ascendant).
type Stage int

const (
	StageMortal Stage = iota
	StageBodyTempering
	StageQiGathering
	StageFoundation
	StageGoldenCore
	StageNascentSoul
	StageSoulTransformation
	StageAscendant
)

// Name returns the display name of a cultivation stage.
func (s Stage) Name() string {
	switch s {
	case StageMortal:
		return "Mortal"
	case StageBodyTempering:
		return "Body Tempering"
	case StageQiGathering:
		return "Qi Gathering"
	case StageFoundation:
		return "Foundation Establishment"
	case StageGoldenCore:
		return "Golden Core"
	case StageNascentSoul:
		return "Nascent Soul"
	case StageSoulTransformation:
		return "Soul Transformation"
	case StageAscendant:
		return "Ascendant"
	default:
		return "Unknown"
	}
}

// Player is the core per-address identity. Scalar fields only; materials,
// learned techniques, artifacts, sect membership details and quest progress
// live in their owning realms. Getters return this struct by value.
type Player struct {
	Addr                address
	Name                string
	Stage               Stage
	XP                  int64
	HP                  int64
	MaxHP               int64
	Spirit              int64
	MaxSpirit           int64
	Reputation          int64
	SectID              int64 // 0 = no sect
	CreatedHeight       int64
	Breakthroughs       int64
	FailedBreakthroughs int64
}

// Artifact is a living artifact: its provenance (origin realm, crafter,
// crafting history, material origin) is inspectable on-chain by any realm.
type Artifact struct {
	ID             int64
	Owner          address
	Name           string
	Rarity         int    // 0 Common, 1 Rare, 2 Epic, 3 Legendary, 4 Mythic
	Category       string // Weapon | Armor | Ring | Talisman | Treasure | Relic
	Power          int64
	Defense        int64
	SpiritBonus    int64
	OriginRealm    string
	CraftedBy      address
	CraftHistory   string
	MaterialOrigin string
	CreatedHeight  int64
	Equipped       bool
}

// RarityName returns the display name of a rarity tier.
func RarityName(r int) string {
	switch r {
	case 0:
		return "Common"
	case 1:
		return "Rare"
	case 2:
		return "Epic"
	case 3:
		return "Legendary"
	case 4:
		return "Mythic"
	default:
		return "Unknown"
	}
}

// Technique is one martial/cultivation technique. OriginRealm + SectID make
// it realm-bound: a sect-bound technique can only be granted by the sect
// realm and only learned by members of the bound sect.
type Technique struct {
	ID          string
	Name        string
	Desc        string
	MinStage    Stage
	EnergyCost  int64
	Prereq      string // technique ID, or "" for none
	OriginRealm string // "" = open library; RealmSects = sect-bound
	SectID      int64  // LEGACY, unused for binding since Phase 2: sect
	// binding lives in the techniques realm's per-sect registry
	// (see docs/CONTRACTS.md §7). Always 0 in the static table.
	MaxLevel int
}

// Sect is a player organization. Achievements + Reputation are the Sect
// Legacy: persistent, readable by other realms (e.g. quests).
type Sect struct {
	ID               int64
	Name             string
	Motto            string
	Founder          address
	Leader           address
	CreatedHeight    int64
	Reputation       int64
	MemberCount      int64
	AchievementCount int64
	Achievements     []string
}

// Member ranks.
const (
	RankMember = 0
	RankElder  = 1
	RankLeader = 2
)

// Member is one sect membership record.
type Member struct {
	SectID       int64
	Addr         address
	Rank         int // 0 Member, 1 Elder, 2 Leader
	JoinedHeight int64
	Contribution int64
}

// MaterialReq is one ingredient of a recipe: material ID + amount.
type MaterialReq struct {
	ID  string
	Amt int64
}

// Recipe crafts one artifact from up to three materials.
type Recipe struct {
	ID             string
	Name           string
	ResultName     string
	ResultCategory string
	ResultRarity   int
	ResultPower    int64
	ResultDefense  int64
	ResultSpirit   int64
	Mats           [3]MaterialReq
	MaterialOrigin string
}

// Location is one explorable place in the starting world.
type Location struct {
	ID          string
	Name        string
	Desc        string
	MaterialID  string
	MaterialAmt int64
	MinStage    Stage
	Danger      string
}

// QuestDef is one quest definition. Completion state lives in the quests
// realm, per player.
type QuestDef struct {
	ID                string
	Name              string
	Desc              string
	Requirement       string
	RewardXP          int64
	RewardSpirit      int64
	RewardMaterial    string
	RewardMaterialAmt int64
	RewardReputation  int64
}

// GuardianRecord is one player's Ashen Guardian combat record, owned by
// the quests realm. LastOutcome is "victory", "defeat", or "" (never
// fought). BestPower is the highest combat power the player has brought
// to a fight.
type GuardianRecord struct {
	Attempts          int64
	Victories         int64
	Defeats           int64
	LastAttemptHeight int64
	LastOutcome       string
	BestPower         int64
}
