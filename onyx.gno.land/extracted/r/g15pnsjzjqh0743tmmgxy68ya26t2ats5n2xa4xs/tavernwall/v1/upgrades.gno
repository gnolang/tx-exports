package tavernwall

import (
	"chain"

	"gno.land/p/g15pnsjzjqh0743tmmgxy68ya26t2ats5n2xa4xs/pixelsvg/v1"
)

// --- upgrades ---------------------------------------------------------------

// BuyUpgrade raises a permanent upgrade one level. kind is "bag" (+5 max
// charges/level) or "refill" (-5 s refill time/level). 3 levels each, priced
// 100/200/400.
func BuyUpgrade(cur realm, kind string) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())

	switch kind {
	case "bag":
		if p.BagLevel >= settings.BagMaxLevel {
			panic("tavernwall: bag is already at max level")
		}
		spendPoints(p, settings.UpgradePrice[p.BagLevel])
		refreshCharges(p, now) // apply pending refills under the old max first
		p.MaxCharges += settings.BagChargesPerLevel
		p.BagLevel++
	case "refill":
		if p.RefillLevel >= settings.RefillMaxLevel {
			panic("tavernwall: refill is already at max level")
		}
		spendPoints(p, settings.UpgradePrice[p.RefillLevel])
		refreshCharges(p, now) // settle refills at the old rate first
		p.RefillSeconds -= settings.RefillSecondsPerLvl
		if p.RefillSeconds < 1 {
			p.RefillSeconds = 1
		}
		p.RefillLevel++
	default:
		panic("tavernwall: unknown upgrade (want 'bag' or 'refill')")
	}

	chain.Emit("Upgrade",
		"player", p.Addr.String(),
		"kind", kind,
		"bagLevel", itoa(p.BagLevel),
		"refillLevel", itoa(p.RefillLevel),
	)
}

// --- perks (profile cosmetics) ----------------------------------------------

// BuyPerk unlocks a profile cosmetic. perkID is one of:
//
//	"accent"    unlock accent colors (then SetAccent)
//	"frame"     unlock profile frames (then SetFrame)
//	"title"     unlock a custom title (then SetTitle)
//	"badgeslot" add one badge slot (repeatable up to MaxBadgeSlots)
//
// Guild creation is a separate call (CreateGuild) added in Phase 5.
func BuyPerk(cur realm, perkID string) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())

	switch perkID {
	case "accent":
		if p.AccentUnlocked {
			panic("tavernwall: accent colors already unlocked")
		}
		spendPoints(p, settings.PerkAccentPrice)
		p.AccentUnlocked = true
	case "frame":
		if p.FrameUnlocked {
			panic("tavernwall: frames already unlocked")
		}
		spendPoints(p, settings.PerkFramePrice)
		p.FrameUnlocked = true
	case "title":
		if p.TitleUnlocked {
			panic("tavernwall: custom title already unlocked")
		}
		spendPoints(p, settings.PerkTitlePrice)
		p.TitleUnlocked = true
	case "badgeslot":
		if p.BadgeSlots >= settings.MaxBadgeSlots {
			panic("tavernwall: no more badge slots available")
		}
		spendPoints(p, settings.PerkBadgeSlotPrice)
		p.BadgeSlots++
	default:
		panic("tavernwall: unknown perk")
	}

	chain.Emit("Perk", "player", p.Addr.String(), "perk", perkID)
}

// --- profile setters --------------------------------------------------------

// SetAccent sets the player's accent color (index into the 24-color pixelsvg
// palette). Requires the "accent" perk.
func SetAccent(cur realm, color int) {
	p := mustPlayer(cur.Previous().Address())
	if !p.AccentUnlocked {
		panic("tavernwall: buy the 'accent' perk first")
	}
	if color < 0 || color >= pixelsvg.TotalColors {
		panic("tavernwall: accent color out of range")
	}
	p.Accent = uint32(color)
}

// SetFrame sets the player's profile frame id (0..NumFrames-1; 0 = none).
// Requires the "frame" perk.
func SetFrame(cur realm, frame int) {
	p := mustPlayer(cur.Previous().Address())
	if !p.FrameUnlocked {
		panic("tavernwall: buy the 'frame' perk first")
	}
	if frame < 0 || frame >= settings.NumFrames {
		panic("tavernwall: frame id out of range")
	}
	p.Frame = uint32(frame)
}

// SetTitle sets the player's custom title. Requires the "title" perk. The title
// is length-limited and must contain no control characters; it is escaped
// wherever it is rendered.
func SetTitle(cur realm, title string) {
	p := mustPlayer(cur.Previous().Address())
	if !p.TitleUnlocked {
		panic("tavernwall: buy the 'title' perk first")
	}
	if len(title) == 0 || len(title) > settings.TitleMaxLen {
		panic("tavernwall: title must be 1..TitleMaxLen characters")
	}
	for i := 0; i < len(title); i++ {
		if title[i] < 0x20 {
			panic("tavernwall: title may not contain control characters")
		}
	}
	p.Title = title
}
