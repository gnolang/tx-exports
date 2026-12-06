package cellar_cask

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// reset clears all shared global state and pins the height, so every
// test starts from the same deterministic context (height 1000).
func reset() {
	pantryFruit = make(map[address]int)
	pantryGrain = make(map[address]int)
	pantrySpice = make(map[address]int)
	casks = make(map[int]cask)
	caskIDs = nil
	nextCaskID = 0
	drinks = make(map[int]drink)
	drinkIDs = nil
	nextDrinkID = 0
	badges = make(map[address]int)
	legends = make(map[address]bool)
	legendList = nil
	testing.SetHeight(1000)
}

func TestDepositAndPantry(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 5)
	DepositGrain(cross(cur), 3)
	DepositSpice(cross(cur), 2)
	f, g, s := GetPantry(alice)
	uassert.Equal(t, 5, f)
	uassert.Equal(t, 3, g)
	uassert.Equal(t, 2, s)
	// Bob's pantry is untouched.
	f, g, s = GetPantry(bob)
	uassert.Equal(t, 0, f)
	uassert.Equal(t, 0, g)
	uassert.Equal(t, 0, s)
}

func TestDepositZeroPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsWithMessage(t, cur, "amount must be positive", func() {
		DepositFruit(cross(cur), 0)
	})
	urequire.AbortsWithMessage(t, cur, "amount must be positive", func() {
		DepositGrain(cross(cur), -1)
	})
}

func TestBrewCider(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	uassert.Equal(t, 1, id)
	owner, recipe, sealed, sealedAt, rotated, rotateAt := GetCask(id)
	uassert.Equal(t, alice, owner)
	uassert.Equal(t, RecipeCider, recipe)
	uassert.Equal(t, false, sealed)
	uassert.Equal(t, int64(0), sealedAt)
	uassert.Equal(t, false, rotated)
	uassert.Equal(t, int64(0), rotateAt)
	f, _, _ := GetPantry(alice)
	uassert.Equal(t, 0, f)
	uassert.Equal(t, 1, CaskCount())
}

func TestBrewWithoutStockPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsWithMessage(t, cur, "not enough fruit", func() {
		Brew(cross(cur), RecipeCider)
	})
	DepositFruit(cross(cur), 3)
	urequire.AbortsWithMessage(t, cur, "not enough spice", func() {
		Brew(cross(cur), RecipeMead)
	})
}

func TestBrewUnknownRecipePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsWithMessage(t, cur, "unknown recipe", func() {
		Brew(cross(cur), 99)
	})
	urequire.AbortsWithMessage(t, cur, "unknown recipe", func() {
		Brew(cross(cur), 0)
	})
}

func TestSealRotateHarvest(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	SealCask(cross(cur), id)
	testing.SkipHeights(30) // height 1030, age 30
	RotateCask(cross(cur), id)
	testing.SkipHeights(70) // height 1100, age 100
	drinkID := HarvestCask(cross(cur), id)
	uassert.Equal(t, 1, drinkID)
	owner, recipe, quality, rarity := GetDrink(drinkID)
	uassert.Equal(t, alice, owner)
	uassert.Equal(t, RecipeCider, recipe)
	// 40 base + 100/20=5 aging + 15 rotation (age 30 in window) = 60.
	uassert.Equal(t, 60, quality)
	uassert.Equal(t, "Fine", rarity)
	uassert.Equal(t, 0, CaskCount())
	uassert.Equal(t, 1, DrinkCount())
}

func TestHarvestTooYoungPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	urequire.AbortsWithMessage(t, cur, "cask not sealed yet", func() {
		HarvestCask(cross(cur), id)
	})
	SealCask(cross(cur), id)
	testing.SkipHeights(10) // age 10 < 20
	urequire.AbortsWithMessage(t, cur, "cask not ready: age < 20 blocks", func() {
		HarvestCask(cross(cur), id)
	})
}

func TestRotateTwicePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	urequire.AbortsWithMessage(t, cur, "cask not sealed yet", func() {
		RotateCask(cross(cur), id)
	})
	SealCask(cross(cur), id)
	RotateCask(cross(cur), id)
	urequire.AbortsWithMessage(t, cur, "cask already rotated", func() {
		RotateCask(cross(cur), id)
	})
}

func TestSealTwicePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	SealCask(cross(cur), id)
	urequire.AbortsWithMessage(t, cur, "cask already sealed", func() {
		SealCask(cross(cur), id)
	})
}

func TestHarvestLegendary(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	DepositGrain(cross(cur), 3)
	DepositSpice(cross(cur), 3)
	id := Brew(cross(cur), RecipeReserve)
	SealCask(cross(cur), id)
	testing.SkipHeights(40) // age 40, sweet window
	RotateCask(cross(cur), id)
	testing.SkipHeights(160) // age 200, aging capped
	drinkID := HarvestCask(cross(cur), id)
	_, _, quality, rarity := GetDrink(drinkID)
	// 70 base + 10 aging + 15 rotation = 95.
	uassert.Equal(t, 95, quality)
	uassert.Equal(t, "Legendary", rarity)
}

func TestQualityMath(t *testing.T) {
	reset()
	uassert.Equal(t, 40, QualityFor(RecipeCider, 0, false, 0))
	uassert.Equal(t, 50, QualityFor(RecipeCider, 200, false, 0))
	uassert.Equal(t, 95, QualityFor(RecipeReserve, 200, true, 40))
	uassert.Equal(t, 70, QualityFor(RecipeMead, 200, true, 5))
	uassert.Equal(t, 55, QualityFor(RecipeAle, 100, true, 61))
	uassert.Equal(t, 45, QualityFor(RecipeAle, 19, false, 0))
	uassert.Equal(t, 0, AgingBonus(0))
	uassert.Equal(t, 0, AgingBonus(19))
	uassert.Equal(t, 1, AgingBonus(20))
	uassert.Equal(t, 9, AgingBonus(199))
	uassert.Equal(t, 10, AgingBonus(200))
	uassert.Equal(t, 10, AgingBonus(1000))
	uassert.Equal(t, 0, RotationBonus(false, 0))
	uassert.Equal(t, 5, RotationBonus(true, 9))
	uassert.Equal(t, 15, RotationBonus(true, 10))
	uassert.Equal(t, 15, RotationBonus(true, 60))
	uassert.Equal(t, 5, RotationBonus(true, 61))
}

func TestRarityBoundaries(t *testing.T) {
	reset()
	uassert.Equal(t, "Common", RarityFor(0))
	uassert.Equal(t, "Common", RarityFor(49))
	uassert.Equal(t, "Fine", RarityFor(50))
	uassert.Equal(t, "Fine", RarityFor(69))
	uassert.Equal(t, "Rare", RarityFor(70))
	uassert.Equal(t, "Rare", RarityFor(89))
	uassert.Equal(t, "Legendary", RarityFor(90))
	uassert.Equal(t, "Legendary", RarityFor(100))
}

func TestTransferDrink(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	SealCask(cross(cur), id)
	testing.SkipHeights(20)
	drinkID := HarvestCask(cross(cur), id)
	// 40 + 1 + 0 = 41 Common.
	_, _, quality, rarity := GetDrink(drinkID)
	uassert.Equal(t, 41, quality)
	uassert.Equal(t, "Common", rarity)
	TransferDrink(cross(cur), drinkID, bob)
	owner, _, _, _ := GetDrink(drinkID)
	uassert.Equal(t, bob, owner)
	// Bob sends it back.
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferDrink(cross(cur), drinkID, alice)
	owner, _, _, _ = GetDrink(drinkID)
	uassert.Equal(t, alice, owner)
	// Alice cannot transfer to the empty address.
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsWithMessage(t, cur, "cannot transfer to empty address", func() {
		TransferDrink(cross(cur), drinkID, address(""))
	})
	// Bob no longer owns it.
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsWithMessage(t, cur, "not the drink owner", func() {
		TransferDrink(cross(cur), drinkID, bob)
	})
}

func TestServeBadgeAndLegend(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	// Three perfect Ales: 45 + 10 + 15 = 70 Rare each.
	for i := 0; i < 3; i++ {
		DepositGrain(cross(cur), 3)
		id := Brew(cross(cur), RecipeAle)
		SealCask(cross(cur), id)
		testing.SkipHeights(30)
		RotateCask(cross(cur), id)
		testing.SkipHeights(170)
		drinkID := HarvestCask(cross(cur), id)
		_, _, quality, rarity := GetDrink(drinkID)
		uassert.Equal(t, 70, quality)
		uassert.Equal(t, "Rare", rarity)
		msg := ServeDrink(cross(cur), drinkID)
		if i < 2 {
			uassert.Equal(t, "served: badge earned ("+strconv.Itoa(i+1)+"/3)", msg)
		} else {
			uassert.Equal(t, "served: badge earned — Tavern Legend!", msg)
		}
	}
	uassert.Equal(t, 3, GetBadges(alice))
	uassert.Equal(t, true, IsLegend(alice))
	uassert.Equal(t, 0, DrinkCount())
	// A Common drink earns no badge and is still consumed.
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	SealCask(cross(cur), id)
	testing.SkipHeights(20)
	drinkID := HarvestCask(cross(cur), id)
	msg := ServeDrink(cross(cur), drinkID)
	uassert.Equal(t, "served: too common for a badge", msg)
	uassert.Equal(t, 3, GetBadges(alice))
	uassert.Equal(t, 0, DrinkCount())
}

func TestNotOwnerPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	id := Brew(cross(cur), RecipeCider)
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsWithMessage(t, cur, "not the cask owner", func() {
		SealCask(cross(cur), id)
	})
	urequire.AbortsWithMessage(t, cur, "not the cask owner", func() {
		RotateCask(cross(cur), id)
	})
	urequire.AbortsWithMessage(t, cur, "not the cask owner", func() {
		HarvestCask(cross(cur), id)
	})
}

func TestRenderPages(t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "Cellar & Cask"))
	uassert.True(t, strings.Contains(Render(""), "Cider"))
	uassert.True(t, strings.Contains(Render("recipes"), "Reserve"))
	uassert.True(t, strings.Contains(Render("recipes"), "Legendary"))
	uassert.True(t, strings.Contains(Render("cellar"), "No casks yet"))
	uassert.True(t, strings.Contains(Render("tavern"), "Tavern Legends"))
	// Unknown sub-path falls back to the home board.
	uassert.True(t, strings.Contains(Render("bogus"), "Cellar & Cask"))
}

func TestMultiPlayerPantries(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositFruit(cross(cur), 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	DepositFruit(cross(cur), 5)
	f, _, _ := GetPantry(alice)
	uassert.Equal(t, 3, f)
	f, _, _ = GetPantry(bob)
	uassert.Equal(t, 5, f)
	Brew(cross(cur), RecipeCider)
	f, _, _ = GetPantry(bob)
	uassert.Equal(t, 2, f)
	f, _, _ = GetPantry(alice)
	uassert.Equal(t, 3, f)
}
