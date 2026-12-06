package cellar_cask

import (
	"strconv"

	"chain"
	"chain/runtime"
)

// Cellar & Cask — on-chain fermentation cellar for the Gnome Tavern
// hackathon (DoraHacks, Gno.land testnet, chain onyx-1).
//
// Players deposit ingredients, brew a recipe into a cask, seal it, rotate
// it once at the right moment, and harvest a drink whose quality depends
// on the recipe, the maturation age (block height), and the rotation
// timing. Drinks can be transferred between players, or served to
// Barkeep Bruni for a quest badge (Rare or better); three badges make a
// Tavern Legend.
//
// Realm path: gno.land/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask
// Ingredients are credited by deposit (no token payment); this is a game
// mechanic, documented honestly in the README.

// Recipes (IDs 1-4).
const (
	RecipeCider   = 1
	RecipeAle     = 2
	RecipeMead    = 3
	RecipeReserve = 4
)

// Quality rules.
const (
	HarvestMinAge   = 20  // blocks a sealed cask must age before harvest
	AgingCap        = 200 // blocks after which aging adds no more quality
	AgingStep       = 20  // blocks per +1 aging bonus (max +10)
	RotationSweetLo = 10  // rotate at age in [10,60] for the full bonus
	RotationSweetHi = 60
	RotationFull    = 15
	RotationConsol  = 5 // rotating outside the sweet window
	FineThreshold   = 50
	RareThreshold   = 70
	LegendThreshold = 90
	BadgesForLegend = 3
)

// --- Recipe data (pure functions; no initialized globals, no init()) ---

func recipeValid(r int) bool {
	return r >= RecipeCider && r <= RecipeReserve
}

func recipeName(r int) string {
	switch r {
	case RecipeCider:
		return "Cider"
	case RecipeAle:
		return "Ale"
	case RecipeMead:
		return "Mead"
	case RecipeReserve:
		return "Reserve"
	}
	return ""
}

func recipeFruit(r int) int {
	switch r {
	case RecipeCider:
		return 3
	case RecipeAle:
		return 0
	case RecipeMead:
		return 2
	case RecipeReserve:
		return 3
	}
	return 0
}

func recipeGrain(r int) int {
	switch r {
	case RecipeCider:
		return 0
	case RecipeAle:
		return 3
	case RecipeMead:
		return 0
	case RecipeReserve:
		return 3
	}
	return 0
}

func recipeSpice(r int) int {
	switch r {
	case RecipeCider:
		return 0
	case RecipeAle:
		return 0
	case RecipeMead:
		return 2
	case RecipeReserve:
		return 3
	}
	return 0
}

func recipeBase(r int) int {
	switch r {
	case RecipeCider:
		return 40
	case RecipeAle:
		return 45
	case RecipeMead:
		return 55
	case RecipeReserve:
		return 70
	}
	return 0
}

// --- Pure quality math (deterministic, fully unit-testable) ---

// AgingBonus is min(age, 200)/20, so 0..10.
func AgingBonus(age int64) int {
	if age < 0 {
		age = 0
	}
	if age > AgingCap {
		age = AgingCap
	}
	return int(age / AgingStep)
}

// RotationBonus is +15 when the single rotation lands at age [10,60],
// +5 when it lands outside that window, 0 when never rotated.
func RotationBonus(rotated bool, rotateAge int64) int {
	if !rotated {
		return 0
	}
	if rotateAge >= RotationSweetLo && rotateAge <= RotationSweetHi {
		return RotationFull
	}
	return RotationConsol
}

func QualityFor(recipe int, age int64, rotated bool, rotateAge int64) int {
	return recipeBase(recipe) + AgingBonus(age) + RotationBonus(rotated, rotateAge)
}

func RarityFor(quality int) string {
	if quality >= LegendThreshold {
		return "Legendary"
	}
	if quality >= RareThreshold {
		return "Rare"
	}
	if quality >= FineThreshold {
		return "Fine"
	}
	return "Common"
}

// --- State (global realm variables persist automatically) ---

type cask struct {
	owner    address
	recipe   int
	sealed   bool
	sealedAt int64
	rotated  bool
	rotateAt int64 // age (blocks) at rotation time
}

type drink struct {
	owner   address
	recipe  int
	quality int
	rarity  string
}

var (
	pantryFruit map[address]int
	pantryGrain map[address]int
	pantrySpice map[address]int
	casks       map[int]cask
	caskIDs     []int
	nextCaskID  int
	drinks      map[int]drink
	drinkIDs    []int
	nextDrinkID int
	badges      map[address]int
	legends     map[address]bool
	legendList  []address
)

// ensureMaps lazily initializes the maps (never in init()).
func ensureMaps() {
	if pantryFruit == nil {
		pantryFruit = make(map[address]int)
	}
	if pantryGrain == nil {
		pantryGrain = make(map[address]int)
	}
	if pantrySpice == nil {
		pantrySpice = make(map[address]int)
	}
	if casks == nil {
		casks = make(map[int]cask)
	}
	if drinks == nil {
		drinks = make(map[int]drink)
	}
	if badges == nil {
		badges = make(map[address]int)
	}
	if legends == nil {
		legends = make(map[address]bool)
	}
}

func removeCaskID(id int) {
	var kept []int
	for _, cid := range caskIDs {
		if cid != id {
			kept = append(kept, cid)
		}
	}
	caskIDs = kept
}

func removeDrinkID(id int) {
	var kept []int
	for _, did := range drinkIDs {
		if did != id {
			kept = append(kept, did)
		}
	}
	drinkIDs = kept
}

// --- Crossing functions (state-changing; caller via cur.Previous()) ---

func DepositFruit(cur realm, amount int) {
	caller := cur.Previous().Address()
	if amount <= 0 {
		panic("amount must be positive")
	}
	ensureMaps()
	pantryFruit[caller] += amount
}

func DepositGrain(cur realm, amount int) {
	caller := cur.Previous().Address()
	if amount <= 0 {
		panic("amount must be positive")
	}
	ensureMaps()
	pantryGrain[caller] += amount
}

func DepositSpice(cur realm, amount int) {
	caller := cur.Previous().Address()
	if amount <= 0 {
		panic("amount must be positive")
	}
	ensureMaps()
	pantrySpice[caller] += amount
}

// Brew consumes the recipe's ingredients and creates an unsealed cask.
// Returns the cask ID.
func Brew(cur realm, recipe int) int {
	caller := cur.Previous().Address()
	if !recipeValid(recipe) {
		panic("unknown recipe")
	}
	ensureMaps()
	needFruit := recipeFruit(recipe)
	needGrain := recipeGrain(recipe)
	needSpice := recipeSpice(recipe)
	if pantryFruit[caller] < needFruit {
		panic("not enough fruit")
	}
	if pantryGrain[caller] < needGrain {
		panic("not enough grain")
	}
	if pantrySpice[caller] < needSpice {
		panic("not enough spice")
	}
	pantryFruit[caller] -= needFruit
	pantryGrain[caller] -= needGrain
	pantrySpice[caller] -= needSpice
	nextCaskID++
	id := nextCaskID
	casks[id] = cask{owner: caller, recipe: recipe}
	caskIDs = append(caskIDs, id)
	chain.Emit("brew", "cask", strconv.Itoa(id), "owner", caller.String(), "recipe", recipeName(recipe))
	return id
}

// SealCask seals a cask; the maturation clock starts at this block.
func SealCask(cur realm, caskID int) {
	caller := cur.Previous().Address()
	c, ok := casks[caskID]
	if !ok {
		panic("cask not found")
	}
	if c.owner != caller {
		panic("not the cask owner")
	}
	if c.sealed {
		panic("cask already sealed")
	}
	c.sealed = true
	c.sealedAt = runtime.ChainHeight()
	casks[caskID] = c
	chain.Emit("seal", "cask", strconv.Itoa(caskID), "owner", caller.String())
}

// RotateCask rotates a sealed cask exactly once. The rotation bonus
// depends on the cask's age at rotation time: [10,60] blocks is sweet.
func RotateCask(cur realm, caskID int) {
	caller := cur.Previous().Address()
	c, ok := casks[caskID]
	if !ok {
		panic("cask not found")
	}
	if c.owner != caller {
		panic("not the cask owner")
	}
	if !c.sealed {
		panic("cask not sealed yet")
	}
	if c.rotated {
		panic("cask already rotated")
	}
	c.rotated = true
	c.rotateAt = runtime.ChainHeight() - c.sealedAt
	casks[caskID] = c
	chain.Emit("rotate", "cask", strconv.Itoa(caskID), "owner", caller.String(), "age", strconv.FormatInt(c.rotateAt, 10))
}

// HarvestCask harvests a sealed cask aged at least 20 blocks and mints a
// drink with the computed quality and rarity. Returns the drink ID.
func HarvestCask(cur realm, caskID int) int {
	caller := cur.Previous().Address()
	c, ok := casks[caskID]
	if !ok {
		panic("cask not found")
	}
	if c.owner != caller {
		panic("not the cask owner")
	}
	if !c.sealed {
		panic("cask not sealed yet")
	}
	age := runtime.ChainHeight() - c.sealedAt
	if age < HarvestMinAge {
		panic("cask not ready: age < 20 blocks")
	}
	quality := QualityFor(c.recipe, age, c.rotated, c.rotateAt)
	rarity := RarityFor(quality)
	ensureMaps()
	nextDrinkID++
	id := nextDrinkID
	drinks[id] = drink{owner: caller, recipe: c.recipe, quality: quality, rarity: rarity}
	drinkIDs = append(drinkIDs, id)
	delete(casks, caskID)
	removeCaskID(caskID)
	chain.Emit("harvest", "drink", strconv.Itoa(id), "owner", caller.String(), "quality", strconv.Itoa(quality), "rarity", rarity)
	return id
}

// TransferDrink moves a drink to another player.
func TransferDrink(cur realm, drinkID int, to address) {
	caller := cur.Previous().Address()
	d, ok := drinks[drinkID]
	if !ok {
		panic("drink not found")
	}
	if d.owner != caller {
		panic("not the drink owner")
	}
	if to == address("") {
		panic("cannot transfer to empty address")
	}
	d.owner = to
	drinks[drinkID] = d
	chain.Emit("transfer", "drink", strconv.Itoa(drinkID), "from", caller.String(), "to", to.String())
}

// ServeDrink serves a drink to Barkeep Bruni. The drink is consumed.
// Rare or better earns a quest badge; three badges make a Tavern Legend.
func ServeDrink(cur realm, drinkID int) string {
	caller := cur.Previous().Address()
	d, ok := drinks[drinkID]
	if !ok {
		panic("drink not found")
	}
	if d.owner != caller {
		panic("not the drink owner")
	}
	ensureMaps()
	delete(drinks, drinkID)
	removeDrinkID(drinkID)
	if d.quality < RareThreshold {
		chain.Emit("serve", "drink", strconv.Itoa(drinkID), "owner", caller.String(), "result", "no badge")
		return "served: too common for a badge"
	}
	badges[caller]++
	chain.Emit("serve", "drink", strconv.Itoa(drinkID), "owner", caller.String(), "result", "badge", "badges", strconv.Itoa(badges[caller]))
	if badges[caller] >= BadgesForLegend && !legends[caller] {
		legends[caller] = true
		legendList = append(legendList, caller)
		return "served: badge earned — Tavern Legend!"
	}
	return "served: badge earned (" + strconv.Itoa(badges[caller]) + "/3)"
}

// --- Read-only getters (non-crossing; callable via vm/qeval) ---

func GetPantry(player address) (int, int, int) {
	return pantryFruit[player], pantryGrain[player], pantrySpice[player]
}

func GetCask(caskID int) (address, int, bool, int64, bool, int64) {
	c, ok := casks[caskID]
	if !ok {
		panic("cask not found")
	}
	return c.owner, c.recipe, c.sealed, c.sealedAt, c.rotated, c.rotateAt
}

func GetDrink(drinkID int) (address, int, int, string) {
	d, ok := drinks[drinkID]
	if !ok {
		panic("drink not found")
	}
	return d.owner, d.recipe, d.quality, d.rarity
}

func GetBadges(player address) int {
	return badges[player]
}

func IsLegend(player address) bool {
	return legends[player]
}

func CaskCount() int {
	return len(caskIDs)
}

func DrinkCount() int {
	return len(drinkIDs)
}
