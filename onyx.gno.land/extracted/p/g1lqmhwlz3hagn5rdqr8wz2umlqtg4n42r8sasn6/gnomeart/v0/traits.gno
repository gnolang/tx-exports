// Package gnomeart draws Wanderhat gnomes: unique, rarity-tiered gnome
// characters rendered as SVG, entirely on chain.
//
// A gnome's look comes from a 32-byte seed. Every trait has weighted options
// (weights are per mille, so they sum to 1000 for each trait). Rare options
// add rarity points, and the total decides the gnome's tier. The same seed
// always gives the same gnome, so anyone can recompute a roll.
package gnomeart

// Trait indexes, in the order seed bytes are consumed.
const (
	TraitHat = iota
	TraitHatColor
	TraitBeard
	TraitBeardColor
	TraitCoat
	TraitSkin
	TraitEyes
	TraitNose
	TraitBackground
	TraitCompanion
	numTraits
)

// Option is one choice for a trait.
type Option struct {
	Name   string
	Weight int // per mille; each trait's weights sum to 1000
}

// Traits is a rolled gnome.
type Traits struct {
	Pick  [numTraits]int // option index per trait
	Score int            // total rarity points
	Tier  int            // TierCommon..TierLegendary
}

// Rarity tiers.
const (
	TierCommon = iota
	TierUncommon
	TierRare
	TierEpic
	TierLegendary
)

var tierNames = []string{"Common", "Uncommon", "Rare", "Epic", "Legendary"}

// TierName returns the display name of a tier.
func TierName(t int) string {
	if t < 0 || t >= len(tierNames) {
		return "Unknown"
	}
	return tierNames[t]
}

// Tier thresholds on the total rarity score. Tuned by exact enumeration of
// the weight tables (see docs/RARITY.md). Exact odds:
// Common 56.5%, Uncommon 29.7%, Rare 8.2%, Epic 4.3%, Legendary 1.25%.
var tierMin = []int{0, 4, 7, 9, 12}

var traitNames = []string{
	"Hat", "Hat colour", "Beard", "Beard colour", "Coat",
	"Skin", "Eyes", "Nose", "Background", "Companion",
}

// TraitName returns the display name of a trait index.
func TraitName(i int) string {
	if i < 0 || i >= numTraits {
		return ""
	}
	return traitNames[i]
}

// NumTraits is the number of traits a gnome has.
func NumTraits() int { return numTraits }

var options = [numTraits][]Option{
	TraitHat: {
		{"Classic cone", 300}, {"Bent tip", 250}, {"Floppy", 150}, {"Stubby", 120},
		{"Tall wizard", 80}, {"Wide brim", 50}, {"Mushroom cap", 30}, {"Acorn", 12},
		{"Crown hat", 6}, {"Crystal hat", 2},
	},
	TraitHatColor: {
		{"Red", 300}, {"Blue", 200}, {"Green", 180}, {"Purple", 120},
		{"Orange", 100}, {"Teal", 60}, {"Midnight", 30}, {"Gold", 10},
	},
	TraitBeard: {
		{"Full", 300}, {"Short", 200}, {"Forked", 150}, {"Braided", 120},
		{"Curly", 100}, {"Moustache only", 80}, {"Wizard length", 40}, {"Clean shaven", 10},
	},
	TraitBeardColor: {
		{"Snow white", 350}, {"Silver", 250}, {"Chestnut", 200}, {"Ginger", 130},
		{"Raven", 60}, {"Golden", 10},
	},
	TraitCoat: {
		{"Blue", 180}, {"Green", 170}, {"Brown", 150}, {"Red", 140}, {"Purple", 110},
		{"Mustard", 100}, {"Teal", 80}, {"Grey", 40}, {"Patchwork", 25}, {"Starry night", 5},
	},
	// Skin tones are equally likely and never count towards rarity.
	TraitSkin: {
		{"Porcelain", 167}, {"Peach", 167}, {"Honey", 167}, {"Tan", 167},
		{"Umber", 166}, {"Ebony", 166},
	},
	TraitEyes: {
		{"Bright", 300}, {"Happy", 200}, {"Wide", 150}, {"Sleepy", 120},
		{"Wink", 100}, {"Spectacles", 80}, {"Monocle", 40}, {"Glowing", 10},
	},
	TraitNose: {
		{"Round", 400}, {"Big", 300}, {"Pointy", 200}, {"Rosy button", 100},
	},
	TraitBackground: {
		{"Night forest", 250}, {"Dusk", 200}, {"Meadow", 180}, {"Tavern", 150},
		{"Rain", 100}, {"Snowfall", 70}, {"Mushroom grove", 40}, {"Aurora", 10},
	},
	TraitCompanion: {
		{"None", 830}, {"Frog", 80}, {"Owl", 50}, {"Mushroom sprite", 30}, {"Fox", 10},
	},
}

// NumOptions returns how many options a trait has.
func NumOptions(trait int) int { return len(options[trait]) }

// OptionName returns the name of option o of trait t.
func OptionName(t, o int) string { return options[t][o].Name }

// OptionWeight returns the per-mille weight of option o of trait t.
func OptionWeight(t, o int) int { return options[t][o].Weight }

// Points converts an option weight (per mille) into rarity points.
func Points(weight int) int {
	switch {
	case weight >= 150:
		return 0
	case weight >= 60:
		return 1
	case weight >= 20:
		return 3
	case weight >= 5:
		return 6
	default:
		return 12
	}
}

// Roll turns a 32-byte seed into traits. Trait i uses seed bytes 2i and 2i+1.
func Roll(seed [32]byte) Traits {
	var t Traits
	for i := 0; i < numTraits; i++ {
		r := (int(seed[2*i])<<8 | int(seed[2*i+1])) % 1000
		opts := options[i]
		acc := 0
		pick := len(opts) - 1
		for j, o := range opts {
			acc += o.Weight
			if r < acc {
				pick = j
				break
			}
		}
		t.Pick[i] = pick
		if i != TraitSkin {
			t.Score += Points(opts[pick].Weight)
		}
	}
	t.Tier = TierCommon
	for k := len(tierMin) - 1; k >= 0; k-- {
		if t.Score >= tierMin[k] {
			t.Tier = k
			break
		}
	}
	return t
}

// Describe lists each trait with its option name.
func Describe(t Traits) []string {
	out := make([]string, 0, numTraits)
	for i := 0; i < numTraits; i++ {
		out = append(out, traitNames[i]+": "+options[i][t.Pick[i]].Name)
	}
	return out
}
