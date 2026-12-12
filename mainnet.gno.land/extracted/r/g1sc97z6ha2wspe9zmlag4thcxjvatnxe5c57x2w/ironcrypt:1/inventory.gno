package ironcrypt

import "gno.land/p/nt/avl/v0"

const (
	MaxBackpack = 16
	SalvageGold = 25
)

var inventories = avl.NewTree()

type ItemRecord struct {
	TemplateID   string
	Slot         string
	UpgradeLevel int
	Equipped     bool
}

type Inventory struct {
	Address       address
	Gold          int
	StartingRelic string
	Loadout       [4]string
	Upgrades      [4]int
	Backpack      []ItemRecord
	Version       int
}

func slotIndex(slot string) int {
	switch normalizeCatalogID(slot) {
	case "weapon":
		return 0
	case "shield":
		return 1
	case "armor":
		return 2
	case "relic":
		return 3
	}
	return -1
}

func slotName(index int) string {
	switch index {
	case 0:
		return "weapon"
	case 1:
		return "shield"
	case 2:
		return "armor"
	case 3:
		return "relic"
	}
	return ""
}

func getInventory(addr address) *Inventory {
	value := inventories.Get(addr.String())
	if value == nil {
		return nil
	}
	return value.(*Inventory)
}

func inventoryOrEmpty(addr address) *Inventory {
	if inv := getInventory(addr); inv != nil {
		return inv
	}
	return &Inventory{Address: addr, Gold: 0, StartingRelic: DefaultRelicID, Backpack: []ItemRecord{}}
}

func InitializeInventory(cur realm, className string) {
	addr := cur.Previous().Address()
	if getInventory(addr) != nil {
		return
	}
	class := normalizeCatalogID(className)
	if _, ok := classBase(ClassType(class)); !ok {
		panic("invalid hero class")
	}

	inv := &Inventory{
		Address:       addr,
		Gold:          StartingGold,
		StartingRelic: DefaultRelicID,
		Backpack:      []ItemRecord{},
	}
	for i := 0; i < 4; i++ {
		slot := slotName(i)
		id := StartingTemplate(class, slot)
		inv.Loadout[i] = id
		if id != "" {
			inv.Backpack = append(inv.Backpack, ItemRecord{
				TemplateID: id, Slot: slot, UpgradeLevel: 0, Equipped: true,
			})
		}
	}
	inventories.Set(addr.String(), inv)
}

func SetStartingRelic(cur realm, relicID string) {
	addr := cur.Previous().Address()
	inv := getInventory(addr)
	if inv == nil {
		panic("inventory not found")
	}
	id := normalizeCatalogID(relicID)
	if !IsValidRelic(id) {
		panic("invalid relic")
	}
	inv.StartingRelic = id
	inventories.Set(addr.String(), inv)
}

func EquipItem(cur realm, templateID string) {
	addr := cur.Previous().Address()
	inv := getInventory(addr)
	if inv == nil {
		panic("inventory not found")
	}
	id := normalizeCatalogID(templateID)
	slot := ItemSlot(id)
	if slot == "" {
		panic("invalid item")
	}
	idx := slotIndex(slot)
	if idx < 0 {
		panic("invalid slot")
	}

	target := -1
	for i := 0; i < len(inv.Backpack); i++ {
		if inv.Backpack[i].TemplateID == id && !inv.Backpack[i].Equipped {
			target = i
			break
		}
	}
	if target < 0 {
		panic("item not in backpack")
	}

	oldID := inv.Loadout[idx]
	oldLevel := inv.Upgrades[idx]
	inv.Backpack[target].Equipped = true
	inv.Backpack[target].Slot = slot

	if oldID == id {
		inventories.Set(addr.String(), inv)
		return
	}

	inv.Loadout[idx] = id
	inv.Upgrades[idx] = inv.Backpack[target].UpgradeLevel

	if oldID != "" {
		oldFound := false
		for i := 0; i < len(inv.Backpack); i++ {
			if inv.Backpack[i].TemplateID == oldID && inv.Backpack[i].Equipped {
				inv.Backpack[i].Equipped = false
				oldFound = true
				break
			}
		}
		if !oldFound {
			inv.Backpack = append(inv.Backpack, ItemRecord{
				TemplateID: oldID, Slot: ItemSlot(oldID), UpgradeLevel: oldLevel, Equipped: false,
			})
		}
	}
	inventories.Set(addr.String(), inv)
	clampHeroHP(addr)
}

func UnequipSlot(cur realm, slot string) {
	addr := cur.Previous().Address()
	inv := getInventory(addr)
	if inv == nil {
		panic("inventory not found")
	}
	idx := slotIndex(slot)
	if idx < 0 {
		panic("invalid slot")
	}
	id := inv.Loadout[idx]
	if id == "" {
		panic("slot is empty")
	}

	found := false
	for i := 0; i < len(inv.Backpack); i++ {
		if inv.Backpack[i].TemplateID == id && inv.Backpack[i].Equipped {
			inv.Backpack[i].Equipped = false
			inv.Backpack[i].UpgradeLevel = inv.Upgrades[idx]
			found = true
			break
		}
	}
	if !found {
		inv.Backpack = append(inv.Backpack, ItemRecord{
			TemplateID: id, Slot: slotName(idx), UpgradeLevel: inv.Upgrades[idx], Equipped: false,
		})
	}
	inv.Loadout[idx] = ""
	inv.Upgrades[idx] = 0
	inventories.Set(addr.String(), inv)
	clampHeroHP(addr)
}

func UpgradeEquipped(cur realm, slot string) {
	addr := cur.Previous().Address()
	inv := getInventory(addr)
	if inv == nil {
		panic("inventory not found")
	}
	idx := slotIndex(slot)
	if idx < 0 {
		panic("invalid slot")
	}
	if inv.Loadout[idx] == "" {
		panic("slot is empty")
	}
	level := inv.Upgrades[idx]
	if level >= MaxUpgradeLevel {
		panic("max upgrade level reached")
	}
	cost := UpgradeBaseCost * (level + 1)
	if inv.Gold < cost {
		panic("insufficient gold")
	}

	inv.Gold -= cost
	inv.Upgrades[idx] = level + 1
	for i := 0; i < len(inv.Backpack); i++ {
		if inv.Backpack[i].TemplateID == inv.Loadout[idx] && inv.Backpack[i].Equipped {
			inv.Backpack[i].UpgradeLevel = level + 1
			break
		}
	}
	inventories.Set(addr.String(), inv)
}

func grantGold(addr address, amount int) {
	inv := getInventory(addr)
	if inv == nil || amount <= 0 {
		return
	}
	inv.Gold += amount
	inventories.Set(addr.String(), inv)
}

// grantItem adds an item to the backpack. When the backpack is full the item
// is sold for gold instead. It reports whether the item was stored.
func grantItem(addr address, templateID string) bool {
	inv := getInventory(addr)
	if inv == nil {
		return false
	}
	id := normalizeCatalogID(templateID)
	if !IsValidItem(id) {
		return false
	}
	if len(inv.Backpack) >= MaxBackpack {
		inv.Gold += SalvageGold
		inventories.Set(addr.String(), inv)
		return false
	}
	inv.Backpack = append(inv.Backpack, ItemRecord{
		TemplateID: id, Slot: ItemSlot(id), UpgradeLevel: 0, Equipped: false,
	})
	inventories.Set(addr.String(), inv)
	return true
}

// clampHeroHP keeps the hero's HP within the effective maximum after a
// loadout change removes HP bonuses.
func clampHeroHP(addr address) {
	h := getHero(addr)
	if h == nil {
		return
	}
	if limit := statsFor(h).MaxHP; h.HP > limit {
		h.HP = limit
		heroes.Set(addr.String(), h)
	}
}

func inventoryJSON(inv *Inventory) string {
	if inv == nil {
		inv = &Inventory{StartingRelic: DefaultRelicID, Backpack: []ItemRecord{}}
	}
	out := `{"gold":` + jsonInt(inv.Gold) +
		`,"startingRelic":` + jsonStr(inv.StartingRelic) +
		`,"loadout":[`
	for i := 0; i < 4; i++ {
		if i > 0 {
			out += ","
		}
		out += jsonStr(inv.Loadout[i])
	}
	out += `],"upgrades":[`
	for i := 0; i < 4; i++ {
		if i > 0 {
			out += ","
		}
		out += jsonInt(inv.Upgrades[i])
	}
	out += `],"backpack":[`
	count := 0
	for i := 0; i < len(inv.Backpack); i++ {
		record := inv.Backpack[i]
		if record.Equipped {
			continue
		}
		if count > 0 {
			out += ","
		}
		out += `{"templateId":` + jsonStr(record.TemplateID) +
			`,"slot":` + jsonStr(record.Slot) +
			`,"upgradeLevel":` + jsonInt(record.UpgradeLevel) +
			`,"equipped":` + jsonBool(record.Equipped) + `}`
		count++
	}
	return out + `]}`
}
