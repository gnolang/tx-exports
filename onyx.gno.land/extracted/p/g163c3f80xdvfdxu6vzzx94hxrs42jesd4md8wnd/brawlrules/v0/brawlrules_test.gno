package brawlrules

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	basic = Rules{PowerMult: 1}
	plain = Fighter{}
)

/* ---------------- moves ---------------- */

func TestBeatsCycle(t *testing.T) {
	uassert.True(t, Beats(Punch, Grab))
	uassert.True(t, Beats(Kick, Punch))
	uassert.True(t, Beats(Grab, Block))
	uassert.True(t, Beats(Grab, Kick))
	uassert.True(t, Beats(Block, Punch))
	uassert.True(t, Beats(Block, Kick))
	uassert.False(t, Beats(Punch, Kick))
	uassert.False(t, Beats(Block, Grab))
}

func TestKickBeatsPunch(t *testing.T) {
	o := Resolve(Kick, Punch, plain, plain, basic)
	uassert.Equal(t, 0, o.Winner)
	uassert.Equal(t, int64(0), o.Damage[0])
	uassert.Equal(t, KickDamage, o.Damage[1])
	uassert.Equal(t, HitPower, o.Power[0])
	uassert.Equal(t, HurtPower, o.Power[1])
}

// Swapping sides must swap the results, for every move and class pairing.
func TestSidesAreSymmetric(t *testing.T) {
	moves := []Move{Fumble, Punch, Kick, Grab, Block, Special}
	fighters := []Fighter{
		{}, {Class: Brawler}, {Class: Tank, Charm: ThickGloves}, {Class: Trickster, Charm: FrostBoots},
	}
	for _, r := range []Rules{basic, {PowerMult: 2, Ice: true}} {
		for _, fa := range fighters {
			for _, fb := range fighters {
				for _, a := range moves {
					for _, b := range moves {
						x := Resolve(a, b, fa, fb, r)
						y := Resolve(b, a, fb, fa, r)
						uassert.Equal(t, x.Damage[0], y.Damage[1])
						uassert.Equal(t, x.Damage[1], y.Damage[0])
						uassert.Equal(t, x.Power[0], y.Power[1])
						uassert.Equal(t, x.Power[1], y.Power[0])
						uassert.Equal(t, x.Heal[0], y.Heal[1])
						uassert.Equal(t, x.Steal[0], y.Steal[1])
					}
				}
			}
		}
	}
}

func TestBlockGivesPower(t *testing.T) {
	o := Resolve(Block, Kick, plain, plain, basic)
	uassert.Equal(t, 0, o.Winner)
	uassert.Equal(t, BlockPower, o.Power[0])
	uassert.Equal(t, int64(0), o.Damage[1])
}

func TestIceSlip(t *testing.T) {
	o := Resolve(Punch, Block, plain, plain, Rules{PowerMult: 1, Ice: true})
	uassert.Equal(t, 1, o.Winner)
	uassert.Equal(t, IceSlip, o.Damage[0])
}

func TestSpecialThroughBlock(t *testing.T) {
	o := Resolve(Block, Special, plain, plain, basic)
	uassert.Equal(t, 1, o.Winner)
	uassert.Equal(t, int64(14), o.Damage[0])
}

func TestDoublePower(t *testing.T) {
	o := Resolve(Block, Punch, plain, plain, Rules{PowerMult: 2})
	uassert.Equal(t, BlockPower*2, o.Power[0])
}

func TestFumble(t *testing.T) {
	o := Resolve(Fumble, Grab, plain, plain, basic)
	uassert.Equal(t, 1, o.Winner)
	uassert.Equal(t, GrabDamage, o.Damage[0])
}

func TestParseMove(t *testing.T) {
	m, ok := ParseMove("kick")
	uassert.True(t, ok)
	uassert.Equal(t, "kick", m.String())
	_, ok = ParseMove("fumble")
	uassert.False(t, ok)
	_, ok = ParseMove("headbutt")
	uassert.False(t, ok)
}

/* ---------------- classes ---------------- */

func TestClassHP(t *testing.T) {
	uassert.Equal(t, int64(100), MaxHP(Fighter{Class: Brawler}))
	uassert.Equal(t, int64(120), MaxHP(Fighter{Class: Tank}))
	uassert.Equal(t, int64(92), MaxHP(Fighter{Class: Trickster}))
	uassert.Equal(t, int64(130), MaxHP(Fighter{Class: Tank, Charm: LuckyMug}))
}

func TestBrawlerKicksHarder(t *testing.T) {
	o := Resolve(Kick, Punch, Fighter{Class: Brawler}, plain, basic)
	uassert.Equal(t, int64(24), o.Damage[1])
}

func TestKegSlam(t *testing.T) {
	o := Resolve(Special, Grab, Fighter{Class: Brawler}, plain, basic)
	uassert.Equal(t, int64(40), o.Damage[1])
	uassert.Equal(t, "Keg Slam lands", o.Text)
}

func TestTankHitsSofterBlocksBetter(t *testing.T) {
	tank := Fighter{Class: Tank}
	o := Resolve(Kick, Punch, tank, plain, basic)
	uassert.Equal(t, int64(18), o.Damage[1])
	o = Resolve(Block, Punch, tank, plain, basic)
	uassert.Equal(t, int64(40), o.Power[0])
}

func TestIronBellyHeals(t *testing.T) {
	o := Resolve(Special, Kick, Fighter{Class: Tank}, plain, basic)
	uassert.Equal(t, int64(20), o.Damage[1])
	uassert.Equal(t, int64(20), o.Heal[0])
}

func TestTricksterPowerAndPickpocket(t *testing.T) {
	trick := Fighter{Class: Trickster}
	o := Resolve(Punch, Grab, trick, plain, basic)
	uassert.Equal(t, HitPower+TricksterPowerAdd, o.Power[0])
	o = Resolve(Special, Punch, trick, plain, basic)
	uassert.Equal(t, int64(26), o.Damage[1])
	uassert.Equal(t, int64(30), o.Steal[0])
}

/* ---------------- charms ---------------- */

func TestThickGloves(t *testing.T) {
	o := Resolve(Block, Kick, Fighter{Charm: ThickGloves}, plain, basic)
	uassert.Equal(t, BlockPower+ThickGlovesPower, o.Power[0])
}

func TestFrostBootsNoSlip(t *testing.T) {
	ice := Rules{PowerMult: 1, Ice: true}
	o := Resolve(Kick, Block, Fighter{Charm: FrostBoots}, plain, ice)
	uassert.Equal(t, int64(0), o.Damage[0])
}

func TestParseClassAndCharm(t *testing.T) {
	c, ok := ParseClass("tank")
	uassert.True(t, ok)
	uassert.Equal(t, "tank", c.String())
	_, ok = ParseClass("plain")
	uassert.False(t, ok)
	ch, ok := ParseCharm("frost-boots")
	uassert.True(t, ok)
	uassert.Equal(t, "frost-boots", ch.String())
}
