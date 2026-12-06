package cellar_cask

import (
	"strconv"
	"strings"

	"chain/runtime"
)

// Render renders the tavern board for gnoweb. The path argument is
// attacker-controlled input: it is only ever compared against fixed
// constants and never written into the output.
const BaseURL = "/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask"

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	switch path {
	case "recipes":
		return renderRecipes()
	case "cellar":
		return renderCellar()
	case "tavern":
		return renderTavern()
	default:
		return renderHome()
	}
}

func shortAddr(addr address) string {
	s := string(addr)
	if len(s) < 10 {
		return s
	}
	return s[:10] + "..."
}

func recipeTable() string {
	out := "| Recipe | Fruit | Grain | Spice | Base |\n| --- | --- | --- | --- | --- |\n"
	for r := RecipeCider; r <= RecipeReserve; r++ {
		out += "| " + recipeName(r) + " | " +
			strconv.Itoa(recipeFruit(r)) + " | " +
			strconv.Itoa(recipeGrain(r)) + " | " +
			strconv.Itoa(recipeSpice(r)) + " | " +
			strconv.Itoa(recipeBase(r)) + " |\n"
	}
	return out
}

func renderHome() string {
	out := "# Cellar & Cask — Gnome Tavern Cellar\n\n"
	out += "Brew, seal, rotate once at the right moment, harvest.\n"
	out += "Quality = recipe base + aging (up to +10) + rotation (+15 in the sweet window, +5 outside).\n\n"
	out += "Height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n"
	out += "## Recipes\n\n"
	out += recipeTable()
	out += "\n## Board\n\n"
	out += "Casks aging: " + strconv.Itoa(len(caskIDs)) + " · Drinks poured: " + strconv.Itoa(len(drinkIDs)) + " · Tavern Legends: " + strconv.Itoa(len(legendList)) + "\n\n"
	out += "Pages: [Recipes](" + BaseURL + ":recipes) · [Cellar](" + BaseURL + ":cellar) · [Tavern](" + BaseURL + ":tavern)\n\n"
	out += "## How to play\n\n"
	out += "* [DepositFruit](cellar_cask$help&func=DepositFruit) amount — stock your pantry (same for DepositGrain, DepositSpice).\n"
	out += "* [Brew](cellar_cask$help&func=Brew) recipe — 1 Cider, 2 Ale, 3 Mead, 4 Reserve. Makes an unsealed cask.\n"
	out += "* [SealCask](cellar_cask$help&func=SealCask) caskID — start the maturation clock.\n"
	out += "* [RotateCask](cellar_cask$help&func=RotateCask) caskID — once only; age 10–60 blocks earns +15.\n"
	out += "* [HarvestCask](cellar_cask$help&func=HarvestCask) caskID — needs age 20+ blocks.\n"
	out += "* [TransferDrink](cellar_cask$help&func=TransferDrink) drinkID to — pass a drink to another player.\n"
	out += "* [ServeDrink](cellar_cask$help&func=ServeDrink) drinkID — serve it to Barkeep Bruni. Rare or better earns a quest badge; 3 badges make you a Tavern Legend.\n"
	return out
}

func renderRecipes() string {
	out := "# Recipes\n\n"
	out += recipeTable()
	out += "\n## Quality math\n\n"
	out += "* Aging: +1 per 20 blocks, capped at +10 (200 blocks).\n"
	out += "* Rotation: one rotation per cask. At age 10–60 blocks: +15. Outside: +5.\n"
	out += "* Harvest needs age 20+ blocks.\n"
	out += "* Rarity: under 50 Common, 50–69 Fine, 70–89 Rare, 90+ Legendary.\n"
	out += "* Only Reserve can reach Legendary (70 + 10 + 15 = 95).\n\n"
	out += "[Back to the cellar](" + BaseURL + ")\n"
	return out
}

func renderCellar() string {
	out := "# Cellar — casks aging\n\n"
	out += "Height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n"
	if len(caskIDs) == 0 {
		out += "No casks yet. Brew one from the [home page](" + BaseURL + ").\n"
		return out
	}
	out += "| Cask | Owner | Recipe | Sealed | Age | Rotated | Quality now |\n| --- | --- | --- | --- | --- | --- | --- |\n"
	shown := 0
	for i := len(caskIDs) - 1; i >= 0 && shown < 50; i-- {
		id := caskIDs[i]
		c := casks[id]
		age := int64(0)
		quality := 0
		sealed := "no"
		rotated := "no"
		if c.sealed {
			sealed = "yes"
			age = runtime.ChainHeight() - c.sealedAt
			quality = QualityFor(c.recipe, age, c.rotated, c.rotateAt)
		}
		if c.rotated {
			rotated = "yes"
		}
		out += "| " + strconv.Itoa(id) + " | " + shortAddr(c.owner) + " | " +
			recipeName(c.recipe) + " | " + sealed + " | " +
			strconv.FormatInt(age, 10) + " | " + rotated + " | " +
			strconv.Itoa(quality) + " |\n"
		shown++
	}
	out += "\n[Back to the cellar](" + BaseURL + ")\n"
	return out
}

func renderTavern() string {
	out := "# Tavern — drinks & legends\n\n"
	if len(drinkIDs) == 0 {
		out += "No drinks poured yet.\n\n"
	} else {
		out += "| Drink | Owner | Recipe | Quality | Rarity |\n| --- | --- | --- | --- | --- |\n"
		shown := 0
		for i := len(drinkIDs) - 1; i >= 0 && shown < 50; i-- {
			id := drinkIDs[i]
			d := drinks[id]
			out += "| " + strconv.Itoa(id) + " | " + shortAddr(d.owner) + " | " +
				recipeName(d.recipe) + " | " + strconv.Itoa(d.quality) + " | " + d.rarity + " |\n"
			shown++
		}
		out += "\n"
	}
	out += "## Tavern Legends\n\n"
	if len(legendList) == 0 {
		out += "None yet — serve 3 Rare-or-better drinks to Barkeep Bruni to earn the title.\n"
	} else {
		for _, addr := range legendList {
			out += "* " + shortAddr(addr) + "\n"
		}
	}
	out += "\n[Back to the cellar](" + BaseURL + ")\n"
	return out
}
