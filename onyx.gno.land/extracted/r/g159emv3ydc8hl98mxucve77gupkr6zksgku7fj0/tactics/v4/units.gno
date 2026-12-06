package tactics

import "strings"

// Class is one kind of tavern gnome. Squads are five gnomes picked from these.
type Class struct {
	Key   string // lowercase name used in squad strings
	Name  string
	Role  string
	HP    int
	ATK   int
	SPD   int
	Hat   string // hat color in the art
	Coat  string // coat color in the art
	Blurb string
}

var classes = []Class{
	{"bouncer", "Bouncer", "Tank", 130, 11, 3, "#7a4b2a", "#56708a",
		"Huge and stubborn. While he stands, enemy melee gnomes must hit him first."},
	{"brawler", "Brawler", "Fighter", 85, 20, 5, "#c0392b", "#9a5b34",
		"Charges the front line and gets angrier with every swing (+1 ATK per hit)."},
	{"dartsman", "Dartsman", "Ranged", 62, 17, 6, "#2e9e5b", "#3f6f4a",
		"Throws darts at whichever enemy has the least HP left."},
	{"brewer", "Brewer", "Healer", 78, 10, 4, "#e0a526", "#8a6b3d",
		"Pours a healing ale (+30 HP) for the most wounded ally below 75% HP."},
	{"bard", "Bard", "Support", 66, 9, 7, "#8e44ad", "#5f3d73",
		"Plays a rousing tune for the first 3 rounds: every ally gains +3 ATK."},
	{"pickpocket", "Pickpocket", "Assassin", 54, 24, 9, "#34495e", "#2f3640",
		"Slips past the front line to stab the back-most enemy."},
}

const (
	clsBouncer = iota
	clsBrawler
	clsDartsman
	clsBrewer
	clsBard
	clsPickpocket
)

const squadSize = 5

// maxSameClass keeps squads varied.
const maxSameClass = 2

// parseSquad turns "bouncer, brawler, dartsman, brewer, bard" into class indices.
// The first gnome listed stands at the front.
func parseSquad(s string) ([]int, string) {
	parts := strings.Split(s, ",")
	if len(parts) != squadSize {
		return nil, "a squad needs exactly 5 gnomes, separated by commas"
	}
	out := make([]int, 0, squadSize)
	count := make([]int, len(classes))
	for _, p := range parts {
		name := strings.ToLower(strings.TrimSpace(p))
		found := -1
		for i, c := range classes {
			if c.Key == name {
				found = i
				break
			}
		}
		if found < 0 {
			return nil, "unknown gnome \"" + strings.TrimSpace(p) + "\" (pick from: " + classList() + ")"
		}
		count[found]++
		if count[found] > maxSameClass {
			return nil, "at most 2 gnomes of the same class"
		}
		out = append(out, found)
	}
	return out, ""
}

func classList() string {
	keys := make([]string, len(classes))
	for i, c := range classes {
		keys[i] = c.Key
	}
	return strings.Join(keys, ", ")
}

func squadString(sq []int) string {
	keys := make([]string, len(sq))
	for i, c := range sq {
		keys[i] = classes[c].Key
	}
	return strings.Join(keys, ",")
}
