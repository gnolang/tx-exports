// Package rules holds RealmCraft's pure game rules: stage tables, recipes,
// locations, techniques, quests, name validation and the deterministic
// breakthrough roll. No realm state, no realm imports.
package rules

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

// Name limits.
const (
	MinNameLen  = 2
	MaxNameLen  = 24
	MaxMottoLen = 80
)

// ValidateName reports whether a character/sect name is acceptable:
// 2..24 chars, letters/digits/space/underscore/hyphen, no leading or
// trailing space, no consecutive spaces.
func ValidateName(name string) bool {
	n := len(name)
	if n < MinNameLen || n > MaxNameLen {
		return false
	}
	if name[0] == ' ' || name[n-1] == ' ' {
		return false
	}
	prevSpace := false
	for i := 0; i < n; i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '-' || c == ' '
		if !ok {
			return false
		}
		if c == ' ' {
			if prevSpace {
				return false
			}
			prevSpace = true
		} else {
			prevSpace = false
		}
	}
	return true
}

// SanitizeRender strips markdown-breaking characters from a string
// before it is interpolated into Render output: backticks (which would
// break out of a `code span`), emphasis markers `*` and `_` (which
// would render bold/italic when the string is echoed outside a code
// span, e.g. in a heading — a display name `__Alice__` must render
// literally, not as bold "Alice"), link brackets `[` and `]` (which
// would let a crafted string form `[text](url)` outside a code span),
// and newlines and carriage returns (which would break out of a line).
// It truncates to 80 runes. Render echoes caller-controlled path
// segments (unknown paths, addresses, IDs) and user-controlled names,
// mottos, and addresses; without this, a crafted value could inject
// markdown (bold, links, headings) into a gnoweb page.
// (Audit F-09, Phase 2; SOL-03/SOL-04.)
func SanitizeRender(s string) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n >= 80 {
			break
		}
		switch r {
		case '`', '*', '_', '[', ']':
			b.WriteRune('\'')
		case '\n', '\r':
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
		n++
	}
	return b.String()
}

// ValidateMotto reports whether a sect motto is acceptable: at most 80
// chars, same charset as names plus basic punctuation.
func ValidateMotto(m string) bool {
	if len(m) > MaxMottoLen {
		return false
	}
	for i := 0; i < len(m); i++ {
		c := m[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '-' || c == ' ' ||
			c == '.' || c == ',' || c == '!' || c == '?' || c == '\'' || c == '"'
		if !ok {
			return false
		}
	}
	return true
}

// StageReq returns the cost of breaking through FROM the given stage to the
// next one: XP cost, spirit cost, required material ("" = none) + amount,
// and success chance in percent.
func StageReq(stage types.Stage) (xpCost, spiritCost int64, matID string, matAmt int64, chance int) {
	switch stage {
	case types.StageMortal:
		return 50, 20, "", 0, 100
	case types.StageBodyTempering:
		return 150, 40, "", 0, 100
	case types.StageQiGathering:
		return 400, 80, "spirit_stone", 1, 90
	case types.StageFoundation:
		return 1000, 150, "spirit_stone", 2, 80
	case types.StageGoldenCore:
		return 2500, 250, "beast_core", 1, 70
	case types.StageNascentSoul:
		return 6000, 400, "ancient_shard", 1, 60
	case types.StageSoulTransformation:
		return 15000, 600, "ancient_shard", 2, 50
	default:
		return 0, 0, "", 0, 0
	}
}

// MaxSpiritForStage returns the spirit-energy cap for a stage. The caps
// grow with stage so that every breakthrough's spirit cost stays reachable:
// MaxSpirit(stage) is always >= the spirit cost of breaking through FROM
// that stage (see StageReq). A fixed cap (the original 50) made stage-3+
// breakthroughs impossible — see docs/CONTRACTS.md §3.
func MaxSpiritForStage(stage types.Stage) int64 {
	switch stage {
	case types.StageMortal:
		return 50
	case types.StageBodyTempering:
		return 60
	case types.StageQiGathering:
		return 90
	case types.StageFoundation:
		return 160
	case types.StageGoldenCore:
		return 260
	case types.StageNascentSoul:
		return 410
	case types.StageSoulTransformation:
		return 610
	default: // Ascendant
		return 850
	}
}

// MaxHPForStage returns the health cap for a stage.
func MaxHPForStage(stage types.Stage) int64 {
	switch stage {
	case types.StageMortal:
		return 100
	case types.StageBodyTempering:
		return 120
	case types.StageQiGathering:
		return 150
	case types.StageFoundation:
		return 200
	case types.StageGoldenCore:
		return 260
	case types.StageNascentSoul:
		return 330
	case types.StageSoulTransformation:
		return 410
	default: // Ascendant
		return 500
	}
}

// BreakthroughRoll derives a deterministic 0..99 roll from the block height,
// the player's address and their total attempt count. It is NOT secure
// randomness: a player can see the height and time their attempt, which is
// an intentional, documented mechanic ("choose an auspicious hour").
// Success iff roll < chance.
func BreakthroughRoll(height int64, addr address, attempts int64) int {
	h := height
	s := addr.String()
	for i := 0; i < len(s); i++ {
		h = h*31 + int64(s[i])
	}
	h += attempts * 101
	if h < 0 {
		h = -h
	}
	return int(h % 100)
}

// Harvest / cultivate tuning.
const (
	HarvestCooldownBlocks   int64 = 10
	CultivateCooldownBlocks int64 = 5
	CultivateXP             int64 = 8
	CultivateSpirit         int64 = 5
	// BreakthroughInsightXP is the XP granted for a failed breakthrough.
	BreakthroughInsightXP int64 = 5
)

// MaxPageSize caps any paged list at 50 entries (shared pagination rule,
// UP-22: the three realms' validatePage copies delegated here).
const MaxPageSize int64 = 50

// ValidatePage panics on invalid pagination args (offset < 0 or
// limit <= 0) and clamps limit to MaxPageSize. It returns the effective
// limit to use. `who` is the calling realm's name, so the panic message
// keeps the realm-specific wording the realms used before
// ("players: offset must be >= 0"). (UP-22.)
func ValidatePage(offset, limit int64, who string) int64 {
	if offset < 0 {
		panic(who + ": offset must be >= 0")
	}
	if limit <= 0 {
		panic(who + ": limit must be > 0")
	}
	if limit > MaxPageSize {
		limit = MaxPageSize
	}
	return limit
}

// PageWindow returns the [start, end) window of a collection of total
// entries for a page starting at offset with limit entries. An offset
// past the end returns an empty window at the end (start == end ==
// total), never an out-of-range slice — callers slice [start:end] or
// loop id in (start, end]. (UP-22.)
func PageWindow(total, offset, limit int64) (start, end int64) {
	if offset >= total {
		return total, total
	}
	end = offset + limit
	if end > total {
		end = total
	}
	return offset, end
}

// Ashen Guardian combat tuning. The guardian's power is fixed; a
// player's combat power is stage*20 + equipped artifact power +
// equipped defense/2 + total technique levels*10 + equipped spirit
// bonus/5. Win chance = clamp(30 + (power - GuardianPower), 10, 90).
// The roll is BreakthroughRoll(height, addr, attempts), so retries never
// replay the same roll. Each attempt costs GuardianSpiritCost spirit and
// GuardianHerbCost spirit_herb, and attempts are spaced at least
// GuardianCooldownBlocks apart. A defeat costs GuardianDefeatHP HP
// (never below 1); a victory restores HP to full.
const (
	GuardianPower          int64 = 120
	GuardianCooldownBlocks int64 = 15
	GuardianSpiritCost     int64 = 30
	GuardianHerbID         string = "spirit_herb"
	GuardianHerbCost       int64 = 1
	GuardianDefeatHP       int64 = 20
)

// GuardianChance returns the win chance in percent for a combat power
// against the Ashen Guardian (power GuardianPower): 30% at even power,
// +1% per power above, -1% per power below, clamped to [10, 90].
func GuardianChance(power int64) int {
	chance := 30 + int(power-GuardianPower)
	if chance < 10 {
		return 10
	}
	if chance > 90 {
		return 90
	}
	return chance
}

// StarterMaterials are granted on character creation.
func StarterMaterials() [2]types.MaterialReq {
	return [2]types.MaterialReq{
		{ID: "spirit_herb", Amt: 2},
		{ID: "iron_ore", Amt: 1},
	}
}

// MaterialLookup returns the display name of a material and whether the
// ID is known — the single material registry (UP-16). Adding a material
// means adding one row here; IsMaterial and MaterialName both delegate
// to it, so the two old six-entry switches can never drift apart again.
func MaterialLookup(id string) (name string, ok bool) {
	switch id {
	case "spirit_herb":
		return "Spirit Herb", true
	case "iron_ore":
		return "Iron Ore", true
	case "spirit_stone":
		return "Spirit Stone", true
	case "beast_core":
		return "Beast Core", true
	case "moon_petal":
		return "Moon Petal", true
	case "ancient_shard":
		return "Ancient Shard", true
	default:
		return "", false
	}
}

// IsMaterial reports whether id is a known material.
func IsMaterial(id string) bool {
	_, ok := MaterialLookup(id)
	return ok
}

// MaterialName returns the display name of a material. Unknown IDs pass
// through unchanged (the fallback callers rely on).
func MaterialName(id string) string {
	if name, ok := MaterialLookup(id); ok {
		return name
	}
	return id
}

// locationIDs lists location IDs in display order. Each row is defined
// once, in GetLocation (UP-14); the list API assembles them in this order.
var locationIDs = []string{
	"forgotten-mountain", "azure-river", "ashen-ruins",
	"spirit-forest", "sect-library", "celestial-trial",
}

// Locations returns the six starting-world locations.
func Locations() []types.Location {
	out := make([]types.Location, 0, len(locationIDs))
	for _, id := range locationIDs {
		l, _ := GetLocation(id)
		out = append(out, l)
	}
	return out
}

// GetLocation returns one location by ID, dispatching on the ID directly
// instead of building the whole catalog slice first (UP-14).
func GetLocation(id string) (types.Location, bool) {
	switch id {
	case "forgotten-mountain":
		return types.Location{
			ID: "forgotten-mountain", Name: "Forgotten Mountain",
			Desc:        "A cold, silent peak where spirit stones surface after storms.",
			MaterialID:  "spirit_stone",
			MaterialAmt: 1, MinStage: types.StageBodyTempering,
			Danger: "Thin air; falling rocks.",
		}, true
	case "azure-river":
		return types.Location{
			ID: "azure-river", Name: "Azure River Valley",
			Desc:        "Mist curls over blue water. Spirit herbs grow thick on the banks.",
			MaterialID:  "spirit_herb",
			MaterialAmt: 2, MinStage: types.StageMortal,
			Danger: "Slippery stones; harmless.",
		}, true
	case "ashen-ruins":
		return types.Location{
			ID: "ashen-ruins", Name: "Ashen Ruins",
			Desc:        "The burnt husk of an old sect. Iron ore glints in the rubble.",
			MaterialID:  "iron_ore",
			MaterialAmt: 2, MinStage: types.StageBodyTempering,
			Danger: "A regional guardian stalks the halls.",
		}, true
	case "spirit-forest":
		return types.Location{
			ID: "spirit-forest", Name: "Spirit Beast Forest",
			Desc:        "Ancient trees hum with qi. Beast cores can be taken from fallen beasts.",
			MaterialID:  "beast_core",
			MaterialAmt: 1, MinStage: types.StageQiGathering,
			Danger: "Spirit beasts defend their territory.",
		}, true
	case "sect-library":
		return types.Location{
			ID: "sect-library", Name: "Ancient Sect Library",
			Desc:        "Dusty shelves of forgotten manuals. Moon petals bloom between the pages.",
			MaterialID:  "moon_petal",
			MaterialAmt: 1, MinStage: types.StageQiGathering,
			Danger: "Cursed tomes whisper at night.",
		}, true
	case "celestial-trial":
		return types.Location{
			ID: "celestial-trial", Name: "Celestial Trial Grounds",
			Desc:        "Floating stones above a sea of clouds. Ancient shards rain from the sky.",
			MaterialID:  "ancient_shard",
			MaterialAmt: 1, MinStage: types.StageGoldenCore,
			Danger: "Lightning trials. Only the strong ascend.",
		}, true
	default:
		return types.Location{}, false
	}
}

// recipeIDs lists recipe IDs in display order. Each row is defined once,
// in GetRecipe (UP-14); the list API assembles them in this order.
var recipeIDs = []string{"ember-blade", "spirit-ring", "mountain-plate"}

// Recipes returns the three crafting recipes.
func Recipes() []types.Recipe {
	out := make([]types.Recipe, 0, len(recipeIDs))
	for _, id := range recipeIDs {
		r, _ := GetRecipe(id)
		out = append(out, r)
	}
	return out
}

// GetRecipe returns one recipe by ID, dispatching on the ID directly
// instead of building the whole catalog slice first (UP-14).
func GetRecipe(id string) (types.Recipe, bool) {
	switch id {
	case "ember-blade":
		return types.Recipe{
			ID: "ember-blade", Name: "Ember Blade",
			ResultName: "Ember Blade", ResultCategory: "Weapon", ResultRarity: 1,
			ResultPower: 25, ResultDefense: 0, ResultSpirit: 0,
			Mats: [3]types.MaterialReq{
				{ID: "iron_ore", Amt: 3},
			},
			MaterialOrigin: "Ashen Ruins",
		}, true
	case "spirit-ring":
		return types.Recipe{
			ID: "spirit-ring", Name: "Ring of Flowing Qi",
			ResultName: "Ring of Flowing Qi", ResultCategory: "Ring", ResultRarity: 2,
			ResultPower: 0, ResultDefense: 0, ResultSpirit: 30,
			Mats: [3]types.MaterialReq{
				{ID: "spirit_herb", Amt: 2},
				{ID: "spirit_stone", Amt: 1},
			},
			MaterialOrigin: "Azure River Valley",
		}, true
	case "mountain-plate":
		return types.Recipe{
			ID: "mountain-plate", Name: "Mountain Heart Plate",
			ResultName: "Mountain Heart Plate", ResultCategory: "Armor", ResultRarity: 2,
			ResultPower: 0, ResultDefense: 30, ResultSpirit: 0,
			Mats: [3]types.MaterialReq{
				{ID: "iron_ore", Amt: 2},
				{ID: "beast_core", Amt: 1},
			},
			MaterialOrigin: "Spirit Beast Forest",
		}, true
	default:
		return types.Recipe{}, false
	}
}

// techniqueIDs lists technique IDs in display order. Each row is defined
// once, in GetTechnique (UP-14); the list API assembles them in this order.
var techniqueIDs = []string{
	"ninefold-temper", "silent-mountain", "void-step",
	"celestial-flame", "azure-dragon", "crimson-oath",
}

// Techniques returns the technique library. Sect-bound techniques carry
// OriginRealm == types.RealmSects; binding to a sect does NOT live here —
// SectID is 0 for every technique (legacy field, unused for binding) and
// the per-sect binding lives in the techniques realm's registry
// (techniques.RegisterSectTechnique, via sects.RegisterSectTechnique).
// Only a sect where the technique is registered may grant it, and only
// its members may learn it.
func Techniques() []types.Technique {
	out := make([]types.Technique, 0, len(techniqueIDs))
	for _, id := range techniqueIDs {
		t, _ := GetTechnique(id)
		out = append(out, t)
	}
	return out
}

// GetTechnique returns one technique by ID, dispatching on the ID directly
// instead of building the whole catalog slice first (UP-14).
func GetTechnique(id string) (types.Technique, bool) {
	switch id {
	case "ninefold-temper":
		return types.Technique{
			ID: "ninefold-temper", Name: "Ninefold Body Tempering",
			Desc: "Temper the flesh nine times; the body becomes iron.", MinStage: types.StageMortal,
			EnergyCost: 10, Prereq: "", OriginRealm: "", SectID: 0, MaxLevel: 3,
		}, true
	case "silent-mountain":
		return types.Technique{
			ID: "silent-mountain", Name: "Silent Mountain Meditation",
			Desc: "Sit still as a mountain; qi gathers on its own.", MinStage: types.StageMortal,
			EnergyCost: 5, Prereq: "", OriginRealm: "", SectID: 0, MaxLevel: 5,
		}, true
	case "void-step":
		return types.Technique{
			ID: "void-step", Name: "Void Step",
			Desc: "Step between breaths; cross a courtyard in an instant.", MinStage: types.StageQiGathering,
			EnergyCost: 25, Prereq: "ninefold-temper", OriginRealm: "", SectID: 0, MaxLevel: 3,
		}, true
	case "celestial-flame":
		return types.Technique{
			ID: "celestial-flame", Name: "Celestial Flame",
			Desc: "Call down a flame that burns only what you name.", MinStage: types.StageFoundation,
			EnergyCost: 40, Prereq: "void-step", OriginRealm: "", SectID: 0, MaxLevel: 3,
		}, true
	case "azure-dragon":
		return types.Technique{
			ID: "azure-dragon", Name: "Azure Dragon Sword Art",
			Desc: "Sect-bound sword art; the dragon answers only its own sect.", MinStage: types.StageQiGathering,
			EnergyCost: 35, Prereq: "", OriginRealm: types.RealmSects, SectID: 0, MaxLevel: 3,
		}, true
	case "crimson-oath":
		return types.Technique{
			ID: "crimson-oath", Name: "Crimson Oath Guard",
			Desc: "Sect-bound guard stance; sworn blood shields sworn kin.", MinStage: types.StageFoundation,
			EnergyCost: 45, Prereq: "", OriginRealm: types.RealmSects, SectID: 0, MaxLevel: 3,
		}, true
	default:
		return types.Technique{}, false
	}
}

// questIDs lists quest IDs in display order. Each row is defined once,
// in GetQuest (UP-14); the list API assembles them in this order.
var questIDs = []string{"first-steps", "ashen-guardian", "craftsmans-proof", "sect-oath"}

// guardianRequirement builds the ashen-guardian quest's Requirement text
// from the tuning constants, so it cannot drift from them (UP-22). The
// final string is byte-identical to the old literal (pinned by
// TestGuardianRequirementText in rules_test.gno).
func guardianRequirement() string {
	return "Defeat the Ashen Guardian with FightGuardian (Qi Gathering+, " +
		strconv.FormatInt(GuardianSpiritCost, 10) + " spirit + " +
		strconv.FormatInt(GuardianHerbCost, 10) + " Spirit Herb per attempt, " +
		strconv.FormatInt(GuardianCooldownBlocks, 10) + "-block cooldown; power = stage*20 + equipped power + equipped defense/2 + technique levels*10 + equipped spirit bonus/5; win chance 10-90% vs guardian power " +
		strconv.FormatInt(GuardianPower, 10) + ")."
}

// Quests returns the four quests.
func Quests() []types.QuestDef {
	out := make([]types.QuestDef, 0, len(questIDs))
	for _, id := range questIDs {
		q, _ := GetQuest(id)
		out = append(out, q)
	}
	return out
}

// GetQuest returns one quest by ID, dispatching on the ID directly
// instead of building the whole catalog slice first (UP-14).
func GetQuest(id string) (types.QuestDef, bool) {
	switch id {
	case "first-steps":
		return types.QuestDef{
			ID: "first-steps", Name: "First Steps",
			Desc:        "Gather spirit herbs until you hold at least 3. The valley provides.",
			Requirement: "Hold at least 3 Spirit Herbs.",
			RewardXP:    50, RewardSpirit: 20, RewardMaterial: "", RewardMaterialAmt: 0,
			RewardReputation: 2,
		}, true
	case "ashen-guardian":
		return types.QuestDef{
			ID: "ashen-guardian", Name: "The Ashen Guardian",
			Desc:        "Face the guardian of the Ashen Ruins in combat. Only Qi Gathering cultivators may try; victory completes the quest and grants its rewards.",
			Requirement: guardianRequirement(),
			RewardXP:    150, RewardSpirit: 0, RewardMaterial: "spirit_stone", RewardMaterialAmt: 1,
			RewardReputation: 10,
		}, true
	case "craftsmans-proof":
		return types.QuestDef{
			ID: "craftsmans-proof", Name: "Craftsman's Proof",
			Desc:        "Forge any artifact with your own hands and show it to the world.",
			Requirement: "Forge any artifact with your own hands.",
			RewardXP:    200, RewardSpirit: 50, RewardMaterial: "", RewardMaterialAmt: 0,
			RewardReputation: 15,
		}, true
	case "sect-oath":
		return types.QuestDef{
			ID: "sect-oath", Name: "Sect Oath",
			Desc:        "Swear yourself to a sect. The sect remembers its oathsworn.",
			Requirement: "Be a member of any sect.",
			RewardXP:    80, RewardSpirit: 10, RewardMaterial: "", RewardMaterialAmt: 0,
			RewardReputation: 5,
		}, true
	default:
		return types.QuestDef{}, false
	}
}
