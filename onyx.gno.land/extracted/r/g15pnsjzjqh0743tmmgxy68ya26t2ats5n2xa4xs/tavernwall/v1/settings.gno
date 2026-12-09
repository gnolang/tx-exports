package tavernwall

// Settings holds every tunable game value. Settings are fixed for the duration
// of a season and can only change between seasons, via the admin (see
// SetNextSeasonSettings in a later phase). Keeping them in one struct makes the
// rules auditable in one place and lets a season archive record exactly which
// rules were in force.
type Settings struct {
	// --- wall geometry ---
	WallSize      int // 128 pixels per side
	ChunkSize     int // 16 pixels per side of a chunk
	ChunksPerSide int // 8 chunks per side (128/16)
	NumChunks     int // 64 (8*8)

	// --- paint charges ---
	StartMaxCharges int   // 10 max at the start
	RefillSeconds   int64 // one charge back every 30 s (block time)

	// --- points ---
	PointsPerPaint int   // 1 point per paint
	DailyPointCap  int   // at most 300 points/day per address

	// --- season ---
	SeasonSeconds int64 // 7 days

	// --- colors ---
	// All 16 wall colors (indices 0..15) are available to every player from the
	// start. The further 8 palette colors (16..23) are cosmetic accents behind
	// the "accent colors" perk. (See docs/ARCHITECTURE.md.)
	WallColorMax int // 16 (colors 0..15 exist on the 4-bit wall)

	// --- tools (costs in points) ---
	RechargeCost            int64 // 20: refill all charges
	RechargeCooldownSeconds int64 // once per 10 min
	BombCost                int64 // 60: paint a 3x3
	BombReach               int   // 1 => 3x3 around (x,y)
	BombCooldownSeconds     int64 // same area can't be re-bombed for 5 min
	ShieldCost              int64 // 80: protect one aligned 4x4 cell
	ShieldCellSize          int   // 4
	ShieldSeconds           int64 // for 30 min
	ShieldRecooldownSeconds int64 // can't re-shield the cell for 30 min after it ends
	SnapCost                int64 // 300: reset oldest half of an aligned 8x8 block
	SnapBlockSize           int   // 8

	// --- upgrades ---
	BagChargesPerLevel  int   // +5 max charges per level
	BagMaxLevel         int   // 3 levels
	RefillSecondsPerLvl int64 // -5 s refill per level
	RefillMaxLevel      int   // 3 levels
	UpgradePrice        [3]int64 // 100 / 200 / 400 by level

	// --- invites ---
	InviteBonus         int64 // 50 points per qualified invite
	InvitePixels        int   // invitee must paint 30 pixels...
	InviteDays          int   // ...on 2 different days
	MaxInvitesPerSeason int   // max 10 invites per inviter per season

	// --- daily quests ---
	QuestReward        int64 // 15 points each
	QuestCount         int   // 3 per day
	QuestPaintTarget   int   // quest 1: paint 20 pixels
	QuestStencilTarget int   // quest 2: paint 5 pixels matching guild stencil
	// quest 3: use any tool once

	// --- perks (profile cosmetics) ---
	PerkAccentPrice    int64 // unlock accent colors
	PerkFramePrice     int64 // unlock profile frames
	PerkTitlePrice     int64 // unlock a custom title
	PerkBadgeSlotPrice int64 // one extra badge slot (repeatable up to MaxBadgeSlots)
	MaxBadgeSlots      int
	NumFrames          int // frame ids 0..NumFrames-1 (0 = none)
	TitleMaxLen        int

	// --- guilds ---
	GuildCreateCost int64 // points to create a guild
	StencilMaxDim   int   // a stencil is at most this on each side (32)

	// --- survival ---
	SurvivalPerPixel int64 // 1 point per standing pixel at season end
}

// defaultSettings returns the opening values from the build brief.
func defaultSettings() Settings {
	return Settings{
		WallSize:      128,
		ChunkSize:     16,
		ChunksPerSide: 8,
		NumChunks:     64,

		StartMaxCharges: 10,
		RefillSeconds:   30,

		PointsPerPaint: 1,
		DailyPointCap:  300,

		SeasonSeconds: 7 * 24 * 60 * 60,

		WallColorMax: 16,

		RechargeCost:            20,
		RechargeCooldownSeconds: 10 * 60,
		BombCost:                60,
		BombReach:               1,
		BombCooldownSeconds:     5 * 60,
		ShieldCost:              80,
		ShieldCellSize:          4,
		ShieldSeconds:           30 * 60,
		ShieldRecooldownSeconds: 30 * 60,
		SnapCost:                300,
		SnapBlockSize:           8,

		BagChargesPerLevel:  5,
		BagMaxLevel:         3,
		RefillSecondsPerLvl: 5,
		RefillMaxLevel:      3,
		UpgradePrice:        [3]int64{100, 200, 400},

		InviteBonus:         50,
		InvitePixels:        30,
		InviteDays:          2,
		MaxInvitesPerSeason: 10,

		QuestReward:        15,
		QuestCount:         3,
		QuestPaintTarget:   20,
		QuestStencilTarget: 5,

		PerkAccentPrice:    150,
		PerkFramePrice:     100,
		PerkTitlePrice:     100,
		PerkBadgeSlotPrice: 120,
		MaxBadgeSlots:      5,
		NumFrames:          6,
		TitleMaxLen:        24,

		GuildCreateCost: 200,
		StencilMaxDim:   32,

		SurvivalPerPixel: 1,
	}
}
