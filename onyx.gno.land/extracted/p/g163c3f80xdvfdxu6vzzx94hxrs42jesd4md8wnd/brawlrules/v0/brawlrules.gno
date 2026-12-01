// Package brawlrules holds the fight rules of Tavern Brawl: the five moves,
// what beats what, the gnome classes, the charms, and how much damage and
// power each exchange gives.
//
// It is a pure package with no state, so any realm can import it and anyone
// can replay a fight from its list of moves and get the same result.
package brawlrules

// Move is one choice a fighter makes in a round.
type Move int

const (
	Fumble  Move = iota // a Special played without full power: does nothing
	Punch               // fast: beats Grab
	Kick                // strong: beats Punch
	Grab                // beats Block and Kick
	Block               // stops Punch and Kick, gains power
	Special             // needs full power: beats everything, chips through Block
)

// Class is the kind of gnome a player fights as.
type Class int

const (
	Plain     Class = iota // bosses and anyone without a class: base stats
	Brawler                // kicks hit harder; Special "Keg Slam" hits hardest
	Tank                   // more HP, Block gives extra power; Special "Iron Belly" hits and heals
	Trickster              // power fills faster; Special "Pickpocket" hits and steals power
)

// Charm is one piece of equipment, earned by beating a boss.
type Charm int

const (
	NoCharm     Charm = iota
	LuckyMug          // +10 max HP (from The Rusty Mug)
	ThickGloves       // Block gives +15 more power (from Mushroom Inn)
	FrostBoots        // never slip on ice (from Frost Lodge)
)

// Fighter is what a gnome brings into a fight.
type Fighter struct {
	Class Class
	Charm Charm
}

const (
	MaxPower int64 = 100
	BaseHP   int64 = 100

	PunchDamage int64 = 12
	KickDamage  int64 = 20
	GrabDamage  int64 = 16

	ClashPunch int64 = 8  // both Punch
	ClashKick  int64 = 14 // both Kick

	BlockPower int64 = 30 // a successful Block
	HitPower   int64 = 15 // landing a hit
	HurtPower  int64 = 10 // taking a hit
	ClashPower int64 = 10 // both doing the same thing
	IceSlip    int64 = 6  // Frost Lodge: a blocked attacker slips

	BrawlerKickBonus  int64 = 4  // Brawler kicks deal 24
	TankHPBonus       int64 = 20 // Tank has 120 HP
	TankDamageCut     int64 = 2  // Tank attacks deal 2 less
	TankBlockBonus    int64 = 10 // Tank blocks give 40 power
	TricksterHPCut    int64 = 8  // Trickster has 92 HP
	TricksterPowerAdd int64 = 6  // Trickster gains 6 more power each time

	LuckyMugHP       int64 = 10
	ThickGlovesPower int64 = 15
)

// Signature is a class's special move.
type Signature struct {
	Name    string
	Damage  int64 // full hit
	Blocked int64 // against a Block
	Clash   int64 // when both play Special: damage this one deals
	Heal    int64 // HP the user gets back
	Steal   int64 // power taken from the target
}

var specials = map[Class]Signature{
	Plain:     {Name: "Special", Damage: 32, Blocked: 14, Clash: 25},
	Brawler:   {Name: "Keg Slam", Damage: 40, Blocked: 18, Clash: 30},
	Tank:      {Name: "Iron Belly", Damage: 20, Blocked: 10, Clash: 15, Heal: 20},
	Trickster: {Name: "Pickpocket", Damage: 26, Blocked: 12, Clash: 20, Steal: 30},
}

// Rules are the house rules of a stage.
type Rules struct {
	PowerMult int64 // power gains are multiplied by this (Mushroom Inn: 2)
	Ice       bool  // Frost Lodge: blocked attacks slip and take IceSlip
}

// Outcome is what one exchange does to both fighters. Winner is 0 or 1 for
// the side that won the exchange, -1 for a trade or nothing.
// Steal[i] is power that side i takes from the other side.
type Outcome struct {
	Damage [2]int64
	Power  [2]int64
	Heal   [2]int64
	Steal  [2]int64
	Winner int
	Text   string
}

var moveNames = []string{"fumble", "punch", "kick", "grab", "block", "special"}
var classNames = []string{"plain", "brawler", "tank", "trickster"}
var charmNames = []string{"none", "lucky-mug", "thick-gloves", "frost-boots"}

func (m Move) String() string {
	if m < Fumble || m > Special {
		return "unknown"
	}
	return moveNames[m]
}

func (c Class) String() string {
	if c < Plain || c > Trickster {
		return "unknown"
	}
	return classNames[c]
}

func (c Charm) String() string {
	if c < NoCharm || c > FrostBoots {
		return "unknown"
	}
	return charmNames[c]
}

// ParseMove reads a move name. Fumble is not a move a player can choose.
func ParseMove(s string) (Move, bool) {
	for i := 1; i < len(moveNames); i++ {
		if moveNames[i] == s {
			return Move(i), true
		}
	}
	return Fumble, false
}

// ParseClass reads a class a player can pick: brawler, tank or trickster.
func ParseClass(s string) (Class, bool) {
	for i := 1; i < len(classNames); i++ {
		if classNames[i] == s {
			return Class(i), true
		}
	}
	return Plain, false
}

// ParseCharm reads a charm name, including "none".
func ParseCharm(s string) (Charm, bool) {
	for i := 0; i < len(charmNames); i++ {
		if charmNames[i] == s {
			return Charm(i), true
		}
	}
	return NoCharm, false
}

// SpecialOf returns a class's signature move.
func SpecialOf(c Class) Signature {
	if s, ok := specials[c]; ok {
		return s
	}
	return specials[Plain]
}

// MaxHP is a fighter's starting health.
func MaxHP(f Fighter) int64 {
	hp := BaseHP
	switch f.Class {
	case Tank:
		hp += TankHPBonus
	case Trickster:
		hp -= TricksterHPCut
	}
	if f.Charm == LuckyMug {
		hp += LuckyMugHP
	}
	return hp
}

// Beats reports whether a beats b, ignoring Special and Fumble.
func Beats(a, b Move) bool {
	switch a {
	case Punch:
		return b == Grab
	case Kick:
		return b == Punch
	case Grab:
		return b == Block || b == Kick
	case Block:
		return b == Punch || b == Kick
	}
	return false
}

func isAttack(m Move) bool {
	return m == Punch || m == Kick || m == Grab || m == Special
}

// hit is the damage fighter f deals with an ordinary attack m.
func hit(f Fighter, m Move) int64 {
	var d int64
	switch m {
	case Punch:
		d = PunchDamage
	case Kick:
		d = KickDamage
		if f.Class == Brawler {
			d += BrawlerKickBonus
		}
	case Grab:
		d = GrabDamage
	}
	if f.Class == Tank {
		d -= TankDamageCut
	}
	if d < 0 {
		d = 0
	}
	return d
}

// clash is the damage f deals when both sides play the same attack m.
func clash(f Fighter, m Move) int64 {
	var d int64
	switch m {
	case Punch:
		d = ClashPunch
	case Kick:
		d = ClashKick
		if f.Class == Brawler {
			d += BrawlerKickBonus
		}
	}
	if f.Class == Tank && d > 0 {
		d -= TankDamageCut
	}
	return d
}

func blockPower(f Fighter) int64 {
	p := BlockPower
	if f.Class == Tank {
		p += TankBlockBonus
	}
	if f.Charm == ThickGloves {
		p += ThickGlovesPower
	}
	return p
}

// Resolve works out one exchange between side 0 (fighter fa playing a) and
// side 1 (fighter fb playing b) under rules r.
func Resolve(a, b Move, fa, fb Fighter, r Rules) Outcome {
	o := Outcome{Winner: -1}
	f := [2]Fighter{fa, fb}
	moves := [2]Move{a, b}

	if a == b {
		switch a {
		case Punch, Kick:
			o.Damage = [2]int64{clash(fb, b), clash(fa, a)}
			o.Power = [2]int64{ClashPower, ClashPower}
			if a == Punch {
				o.Text = "fists collide"
			} else {
				o.Text = "double kick"
			}
		case Special:
			sa, sb := SpecialOf(fa.Class), SpecialOf(fb.Class)
			o.Damage = [2]int64{sb.Clash, sa.Clash}
			o.Heal = [2]int64{sa.Heal, sb.Heal}
			o.Steal = [2]int64{sa.Steal, sb.Steal}
			o.Text = sa.Name + " meets " + sb.Name
		case Block:
			o.Power = [2]int64{ClashPower, ClashPower}
			o.Text = "both block"
		case Grab:
			o.Text = "both grab and tumble"
		default:
			o.Text = "both fumble"
		}
		finishPower(&o, f, r)
		return o
	}

	w := -1
	switch {
	case a == Fumble:
		w = 1
	case b == Fumble:
		w = 0
	case a == Special:
		w = 0
	case b == Special:
		w = 1
	case Beats(a, b):
		w = 0
	case Beats(b, a):
		w = 1
	}
	l := 1 - w
	wm, lm := moves[w], moves[l]
	o.Winner = w

	switch {
	case wm == Special:
		s := SpecialOf(f[w].Class)
		if lm == Block {
			o.Damage[l] = s.Blocked
			o.Text = s.Name + " smashes through the block"
		} else {
			o.Damage[l] = s.Damage
			o.Text = s.Name + " lands"
		}
		o.Heal[w] = s.Heal
		o.Steal[w] = s.Steal
		o.Power[l] = HurtPower
	case lm == Fumble:
		// The fumbler does nothing; the other side's move lands in full.
		if isAttack(wm) {
			o.Damage[l] = hit(f[w], wm)
			o.Power[w] = HitPower
			o.Power[l] = HurtPower
			o.Text = wm.String() + " lands on a fumble"
		} else {
			o.Power[w] = ClashPower
			o.Text = "block against a fumble"
		}
	case wm == Block:
		o.Power[w] = blockPower(f[w])
		if r.Ice && f[l].Charm != FrostBoots {
			o.Damage[l] = IceSlip
			o.Text = "block stops the " + lm.String() + ", attacker slips on the ice"
		} else {
			o.Text = "block stops the " + lm.String()
		}
	default:
		o.Damage[l] = hit(f[w], wm)
		o.Power[w] = HitPower
		o.Power[l] = HurtPower
		o.Text = wm.String() + " beats " + lm.String()
	}
	finishPower(&o, f, r)
	return o
}

// finishPower adds the Trickster bonus and the stage multiplier to power gains.
func finishPower(o *Outcome, f [2]Fighter, r Rules) {
	mult := r.PowerMult
	if mult < 1 {
		mult = 1
	}
	for i := 0; i < 2; i++ {
		if o.Power[i] > 0 && f[i].Class == Trickster {
			o.Power[i] += TricksterPowerAdd
		}
		o.Power[i] *= mult
	}
}
