package jointv1

// Personal wellbeing of a business owner: food, rest and care (0..100). They
// are stored lazily on the Tavern (value at NeedsHour) and decay with game
// time on read, like everything else here, so there is no background loop.
//
// They are separate from the business rules: nothing in settle, harvests,
// sales, scores or prizes reads them. Spending on them takes gold out of the
// game (goldDestroyedCg), like the hire cost, but is not counted as business
// profit, so it never changes a season score.

// Wellbeing numbers: each need is 0..100, where 100 is fully looked after.
// They are plain realm code (not in the townmath package) so adding them needs
// no new townmath deploy. Nothing in the game's formulas reads them.
const (
	WellMax int64 = 100

	// Below this a need is "low" and the game prompts the player.
	WellLowBelow int64 = 35

	// Points lost per game hour.
	FoodPerHour int64 = 3
	RestPerHour int64 = 2
	CarePerHour int64 = 1

	// Catch-up is capped, so a long absence never overflows.
	WellMaxHours int64 = 200

	// A meal costs MealCostCg and adds MealGain; the clinic costs ClinicCostCg
	// and adds ClinicGain. Sleeping is free and refills rest.
	MealCostCg   int64 = 300
	MealGain     int64 = 45
	ClinicCostCg int64 = 900
	ClinicGain   int64 = 60
)

func wellClamp(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// WellDecay lowers v by perHour for the given game hours (clamped to
// 0..WellMaxHours). The result stays within 0..WellMax.
func WellDecay(v, perHour, hours int64) int64 {
	return wellClamp(wellClamp(v, 0, WellMax)-perHour*wellClamp(hours, 0, WellMaxHours), 0, WellMax)
}

// WellGain raises v by gain, never above WellMax.
func WellGain(v, gain int64) int64 {
	return wellClamp(wellClamp(v, 0, WellMax)+gain, 0, WellMax)
}

// wellNow returns the three values at game hour now. A record that predates
// wellbeing (WellInit false) counts as fully looked after.
func wellNow(t *Tavern, now int64) (food, rest, care int64) {
	if !t.WellInit {
		return WellMax, WellMax, WellMax
	}
	h := now - t.NeedsHour
	return WellDecay(t.Food, FoodPerHour, h),
		WellDecay(t.Rest, RestPerHour, h),
		WellDecay(t.Care, CarePerHour, h)
}

// wellStore writes the three values as of hour now.
func wellStore(t *Tavern, now, food, rest, care int64) {
	t.Food, t.Rest, t.Care = food, rest, care
	t.NeedsHour = now
	t.WellInit = true
}

// startWell gives a new business a fully looked-after owner.
func startWell(t *Tavern, now int64) {
	wellStore(t, now, WellMax, WellMax, WellMax)
}

// GetWellbeing returns the owner's food, rest and care now (0..100), and false
// when the address has no business. Read-only.
func GetWellbeing(owner string) (food, rest, care int64, ok bool) {
	v := taverns.Get(owner)
	if v == nil {
		return 0, 0, 0, false
	}
	f, r, c := wellNow(v.(*Tavern), CurrentGameHour())
	return f, r, c, true
}

// BuyMeal pays MealCostCg of the caller's gold for a meal: food +45. Refused
// when the caller is not hungry enough for a whole meal to count (food above
// 55), or has too little gold.
func BuyMeal(cur realm) {
	buyMeal(userActor(cur))
}

func buyMeal(actor address) {
	assertNotPaused()
	t := mustTavern(actor.String())
	now := CurrentGameHour()
	food, rest, care := wellNow(t, now)
	if food > WellMax-MealGain {
		panic("town: you are not hungry yet")
	}
	spendOnWell(t, MealCostCg)
	wellStore(t, now, WellGain(food, MealGain), rest, care)
}

// SeeDoctor pays ClinicCostCg of the caller's gold for care: care +60. Refused
// when care is above 40 (nothing to treat) or gold is short.
func SeeDoctor(cur realm) {
	seeDoctor(userActor(cur))
}

func seeDoctor(actor address) {
	assertNotPaused()
	t := mustTavern(actor.String())
	now := CurrentGameHour()
	food, rest, care := wellNow(t, now)
	if care > WellMax-ClinicGain {
		panic("town: you are healthy, no visit needed")
	}
	spendOnWell(t, ClinicCostCg)
	wellStore(t, now, food, rest, WellGain(care, ClinicGain))
}

// Sleep refills the caller's rest. It is free and only allowed when rest is
// below 70, so it cannot be spammed. It does not skip game time.
func Sleep(cur realm) {
	sleep(userActor(cur))
}

// SleepBelow is the rest value under which Sleep is allowed.
const SleepBelow int64 = 70

func sleep(actor address) {
	assertNotPaused()
	t := mustTavern(actor.String())
	now := CurrentGameHour()
	food, rest, care := wellNow(t, now)
	if rest >= SleepBelow {
		panic("town: you are not tired yet")
	}
	wellStore(t, now, food, WellMax, care)
}

// spendOnWell takes cost centigold from the business gold and out of the game.
func spendOnWell(t *Tavern, cost int64) {
	if t.GoldCg < cost {
		panic("town: not enough gold")
	}
	t.GoldCg -= cost
	goldDestroyedCg += cost
}
