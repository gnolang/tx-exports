package ironcrypt

import "strings"

const (
	StartingGold    = 120
	MaxUpgradeLevel = 3
	UpgradeBaseCost = 150
	UpgradePercent  = 25
	DefaultRelicID  = "ash-amulet"
)

type itemSpec struct {
	ID          string
	Name        string
	Slot        string
	Rarity      string
	BonusStatA  string
	BonusValueA int
	BonusStatB  string
	BonusValueB int
	TokenID     string
	Description string
}

type relicSpec struct {
	ID         string
	Name       string
	BonusStat  string
	BonusValue int
}

var catalogItemIDs = [8]string{
	"ash-sword",
	"runic-buckler",
	"crypt-chainmail",
	"golem-eye",
	"runic-staff",
	"aether-robe",
	"twin-daggers",
	"shadow-jerkin",
}

var catalogRelicIDs = [2]string{
	"ash-amulet",
	"copper-ring",
}

func normalizeCatalogID(id string) string {
	return strings.ToLower(strings.TrimSpace(id))
}

func itemSpecByID(rawID string) (itemSpec, bool) {
	switch normalizeCatalogID(rawID) {
	case "ash-sword":
		return itemSpec{
			ID: "ash-sword", Name: "Ash Sword", Slot: "weapon", Rarity: "rare",
			BonusStatA: "str", BonusValueA: 4, TokenID: "AVL #882",
			Description: "Blade forged in the embers of Floor B2. It still holds the heat of the anvil.",
		}, true
	case "runic-buckler":
		return itemSpec{
			ID: "runic-buckler", Name: "Runic Buckler", Slot: "shield", Rarity: "rare",
			BonusStatA: "def", BonusValueA: 3, TokenID: "AVL #419",
			Description: "Short shield with ward runes that absorb the impact of stone.",
		}, true
	case "crypt-chainmail":
		return itemSpec{
			ID: "crypt-chainmail", Name: "Crypt Chainmail", Slot: "armor", Rarity: "common",
			BonusStatA: "def", BonusValueA: 6, TokenID: "AVL #1204",
			Description: "Heavy mail marked with the seal of the fallen guardians.",
		}, true
	case "golem-eye":
		return itemSpec{
			ID: "golem-eye", Name: "Golem Eye", Slot: "relic", Rarity: "legendary",
			BonusStatA: "hp", BonusValueA: 50, TokenID: "BOSS B5",
			Description: "Arcane core of the Obsidian Guardian. It pulses with a rosy light.",
		}, true
	case "runic-staff":
		return itemSpec{
			ID: "runic-staff", Name: "Runic Staff", Slot: "weapon", Rarity: "rare",
			BonusStatA: "mag", BonusValueA: 4, TokenID: "AVL #771",
			Description: "Aether crystal set in petrified wood from Floor B4.",
		}, true
	case "aether-robe":
		return itemSpec{
			ID: "aether-robe", Name: "Aether Robe", Slot: "armor", Rarity: "rare",
			BonusStatA: "def", BonusValueA: 2, BonusStatB: "mp", BonusValueB: 10, TokenID: "AVL #905",
			Description: "Weave that channels mana and softens the magic of the crypt.",
		}, true
	case "twin-daggers":
		return itemSpec{
			ID: "twin-daggers", Name: "Twin Daggers", Slot: "weapon", Rarity: "rare",
			BonusStatA: "str", BonusValueA: 2, BonusStatB: "agi", BonusValueB: 1, TokenID: "AVL #663",
			Description: "A pair of shadowy blades that find the crack in any armor.",
		}, true
	case "shadow-jerkin":
		return itemSpec{
			ID: "shadow-jerkin", Name: "Shadow Jerkin", Slot: "armor", Rarity: "common",
			BonusStatA: "def", BonusValueA: 2, BonusStatB: "agi", BonusValueB: 1, TokenID: "AVL #1102",
			Description: "Leather treated with ash. It silences footsteps and deflects glances.",
		}, true
	}
	return itemSpec{}, false
}

func relicSpecByID(rawID string) (relicSpec, bool) {
	switch normalizeCatalogID(rawID) {
	case "ash-amulet":
		return relicSpec{ID: "ash-amulet", Name: "Ash Amulet", BonusStat: "hp", BonusValue: 5}, true
	case "copper-ring":
		return relicSpec{ID: "copper-ring", Name: "Copper Ring", BonusStat: "str", BonusValue: 1}, true
	}
	return relicSpec{}, false
}

func IsValidItem(id string) bool {
	_, ok := itemSpecByID(id)
	return ok
}

func IsValidRelic(id string) bool {
	_, ok := relicSpecByID(id)
	return ok
}

func ItemName(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.Name
}

func ItemSlot(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.Slot
}

func ItemRarity(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.Rarity
}

func ItemBonusStatA(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.BonusStatA
}

func ItemBonusValueA(id string) int {
	spec, ok := itemSpecByID(id)
	if !ok {
		return 0
	}
	return spec.BonusValueA
}

func ItemBonusStatB(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.BonusStatB
}

func ItemBonusValueB(id string) int {
	spec, ok := itemSpecByID(id)
	if !ok {
		return 0
	}
	return spec.BonusValueB
}

func ItemTokenID(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.TokenID
}

func ItemDescription(id string) string {
	spec, ok := itemSpecByID(id)
	if !ok {
		return ""
	}
	return spec.Description
}

func RelicName(id string) string {
	spec, ok := relicSpecByID(id)
	if !ok {
		return ""
	}
	return spec.Name
}

func RelicBonusStat(id string) string {
	spec, ok := relicSpecByID(id)
	if !ok {
		return ""
	}
	return spec.BonusStat
}

func RelicBonusValue(id string) int {
	spec, ok := relicSpecByID(id)
	if !ok {
		return 0
	}
	return spec.BonusValue
}

func StartingTemplate(class, slot string) string {
	c := normalizeCatalogID(class)
	s := normalizeCatalogID(slot)
	switch c {
	case "warrior":
		switch s {
		case "weapon":
			return "ash-sword"
		case "shield":
			return "runic-buckler"
		case "armor":
			return "crypt-chainmail"
		}
	case "mage":
		switch s {
		case "weapon":
			return "runic-staff"
		case "armor":
			return "aether-robe"
		}
	case "rogue":
		switch s {
		case "weapon":
			return "twin-daggers"
		case "armor":
			return "shadow-jerkin"
		}
	}
	return ""
}

func upgradedBonus(baseValue, level int) int {
	if level <= 0 || baseValue <= 0 {
		return baseValue
	}
	return baseValue + baseValue*UpgradePercent*level/100
}
