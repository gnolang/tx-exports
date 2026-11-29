package neondistrict

import (
	"chain"
	"strconv"

	"gno.land/p/nt/grc721/v0"

	nl "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neonlib"
)

// assertDirectCall rejects calls coming from code (other realms or MsgRun
// scripts). Randomised actions must be direct MsgCalls so a script cannot
// inspect the outcome and revert the transaction when it loses.
func assertDirectCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("this action must be a direct call (MsgCall) from a user account")
	}
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }
func itoa(v int) string  { return strconv.Itoa(v) }

// ---------------------------------------------------------------------------
// Players
// ---------------------------------------------------------------------------

// Register joins the game (500 NEON starter cash) or renames your character.
// Names are 3-16 chars: letters, digits, space, '-' or '_'.
func Register(cur realm, name string) {
	register(cur.Previous().Address(), name)
}

func register(caller address, name string) {
	assertNotPaused()
	if !nl.ValidName(name) {
		panic("invalid name: use 3-16 letters, digits, spaces, - or _")
	}
	p := ensurePlayer(caller)
	p.Name = name
	chain.Emit("Register", "player", p.Addr.String(), "name", name)
}

// Transfer sends NEON to another player.
func Transfer(cur realm, to address, amount int64) {
	transfer(cur.Previous().Address(), to, amount)
}

func transfer(caller address, to address, amount int64) {
	assertNotPaused()
	if !to.IsValid() {
		panic("invalid recipient")
	}
	from := caller
	ensurePlayer(from)
	mustOK(neonLedger.Transfer(from, to, amount))
}

// Bribe pays the cops BribeRate NEON per wanted point to lower your wanted level.
func Bribe(cur realm, points int) {
	bribe(cur.Previous().Address(), points)
}

func bribe(caller address, points int) {
	assertNotPaused()
	if points <= 0 {
		panic("points must be positive")
	}
	t := now()
	p := ensurePlayer(caller)
	h := p.heatAt(t)
	if points > h {
		points = h
	}
	if points == 0 {
		panic("you are not wanted")
	}
	spend(p.Addr, int64(points)*BribeRate, "bribe")
	p.Heat = h - points
	p.HeatAt = t
	chain.Emit("Bribe", "player", p.Addr.String(), "points", itoa(points))
}

// ---------------------------------------------------------------------------
// Heists
// ---------------------------------------------------------------------------

// RunHeist attempts job 0..3 (Pickpocket Run, Corner Store, Armored Truck,
// Casino Vault). Success pays NEON; failure doubles the heat and fines you,
// and at 4+ stars a failure gets you BUSTED (jailed).
func RunHeist(cur realm, job int) string {
	assertDirectCall(cur)
	return runHeist(cur.Previous().Address(), job)
}

func runHeist(caller address, job int) string {
	assertNotPaused()
	j, ok := nl.GetJob(job)
	if !ok {
		panic("unknown job")
	}
	t := now()
	p := ensurePlayer(caller)
	assertFree(p, t)
	if p.CooldownUntil > t {
		panic("lie low: cooldown " + i64(p.CooldownUntil-t) + "s left")
	}
	speed, armor := p.carStats()
	if j.NeedsCar && p.equipped() == nil {
		panic(j.Name + " needs a getaway car: steal or craft one and equip it")
	}
	stars := p.stars(t)
	odds := nl.HeistOdds(j, speed, armor, crewTurf(p), stars)
	r := rng(p.Addr)
	p.CooldownUntil = t + nl.Cooldown(j.Cooldown, stars)

	if r.Roll(odds) {
		payout := r.Range(j.MinPay, j.MaxPay)
		pay(p.Addr, payout)
		p.addHeat(t, j.Heat)
		p.Wins++
		addRep(p, payout/10+int64(job+1)*5)
		msg := p.Name + " pulled off " + j.Name + " for " + i64(payout) + " NEON"
		pushEvent(msg)
		chain.Emit("Heist", "player", p.Addr.String(), "job", itoa(job), "result", "success", "payout", i64(payout))
		return "SUCCESS: " + msg
	}

	p.addHeat(t, j.Heat*2)
	p.Fails++
	fine := j.MinPay / 4
	if bal := NEON.BalanceOf(p.Addr); fine > bal {
		fine = bal
	}
	if fine > 0 {
		mustOK(neonLedger.Burn(p.Addr, fine))
	}
	if p.stars(t) >= nl.BustStars {
		p.JailUntil = t + nl.JailSeconds
		pushEvent(p.Name + " got BUSTED on " + j.Name)
		chain.Emit("Heist", "player", p.Addr.String(), "job", itoa(job), "result", "busted")
		return "BUSTED: the cops got you. Jailed for " + itoa(nl.JailSeconds) + "s"
	}
	pushEvent(p.Name + " botched " + j.Name)
	chain.Emit("Heist", "player", p.Addr.String(), "job", itoa(job), "result", "fail")
	return "FAILED: " + j.Name + " went wrong. Fined " + i64(fine) + " NEON, heat rising"
}

// ---------------------------------------------------------------------------
// Cars (GRC721)
// ---------------------------------------------------------------------------

func mintCar(p *Player, stats nl.CarStats) *CarInfo {
	if len(p.Cars) >= MaxGarage {
		panic("garage full (" + itoa(MaxGarage) + " cars): scrap or transfer one first")
	}
	carSeq++
	id := itoa(carSeq)
	c := &CarInfo{ID: id, Model: stats.Model, Speed: stats.Speed, Armor: stats.Armor, Rarity: stats.Rarity}
	carInfos.Set(pad(carSeq), c)
	mustOK(carLedger.Mint(p.Addr, grc721.TokenID(id)))
	p.Cars = append(p.Cars, id)
	if p.Car == "" {
		p.Car = id
	}
	return c
}

func carLabel(c *CarInfo) string {
	return c.Model + " (SPD " + itoa(c.Speed) + " / ARM " + itoa(c.Armor) + ", " + c.Rarity + ")"
}

// StealCar tries to hot-wire a random car off the street.
func StealCar(cur realm) string {
	assertDirectCall(cur)
	return stealCar(cur.Previous().Address())
}

func stealCar(caller address) string {
	assertNotPaused()
	t := now()
	p := ensurePlayer(caller)
	assertFree(p, t)
	if p.StealUntil > t {
		panic("too hot to steal again: " + i64(p.StealUntil-t) + "s left")
	}
	if len(p.Cars) >= MaxGarage {
		panic("garage full (" + itoa(MaxGarage) + " cars): scrap or transfer one first")
	}
	stars := p.stars(t)
	r := rng(p.Addr)
	p.StealUntil = t + nl.Cooldown(nl.StealCooldown, stars)
	if r.Roll(nl.StealOdds(stars)) {
		c := mintCar(p, nl.GenCar(r, false))
		p.addHeat(t, 35)
		addRep(p, 10)
		pushEvent(p.Name + " stole a " + carLabel(c))
		chain.Emit("StealCar", "player", p.Addr.String(), "car", c.ID, "result", "success")
		return "SUCCESS: you stole a " + carLabel(c) + " (car #" + c.ID + ")"
	}
	p.addHeat(t, 50)
	chain.Emit("StealCar", "player", p.Addr.String(), "result", "fail")
	return "FAILED: the alarm went off. Heat rising"
}

// CraftCar builds a car in the chop shop for CraftCost NEON. No heat, better stats.
func CraftCar(cur realm) string {
	assertDirectCall(cur)
	return craftCar(cur.Previous().Address())
}

func craftCar(caller address) string {
	assertNotPaused()
	p := ensurePlayer(caller)
	if len(p.Cars) >= MaxGarage {
		panic("garage full")
	}
	spend(p.Addr, nl.CraftCost, "chop shop")
	c := mintCar(p, nl.GenCar(rng(p.Addr), true))
	addRep(p, 15)
	pushEvent(p.Name + " built a " + carLabel(c))
	chain.Emit("CraftCar", "player", p.Addr.String(), "car", c.ID)
	return "BUILT: " + carLabel(c) + " (car #" + c.ID + ")"
}

func assertOwnsCar(p *Player, id string) *CarInfo {
	c := getCar(id)
	if c == nil {
		panic("no such car")
	}
	owner, err := carLedger.ReadToken().OwnerOf(grc721.TokenID(id))
	if err != nil || owner != p.Addr {
		panic("not your car")
	}
	return c
}

// EquipCar selects the getaway car used for heists.
func EquipCar(cur realm, carID string) {
	equipCar(cur.Previous().Address(), carID)
}

func equipCar(caller address, carID string) {
	assertNotPaused()
	p := ensurePlayer(caller)
	assertOwnsCar(p, carID)
	p.Car = carID
}

// ScrapCar burns a car for NEON at the scrapyard.
func ScrapCar(cur realm, carID string) int64 {
	return scrapCar(cur.Previous().Address(), carID)
}

func scrapCar(caller address, carID string) int64 {
	assertNotPaused()
	p := ensurePlayer(caller)
	c := assertOwnsCar(p, carID)
	mustOK(carLedger.Burn(grc721.TokenID(carID)))
	p.Cars = removeStr(p.Cars, carID)
	if p.Car == carID {
		p.Car = ""
		if len(p.Cars) > 0 {
			p.Car = p.Cars[0]
		}
	}
	v := nl.ScrapValue(c.Speed, c.Armor)
	pay(p.Addr, v)
	chain.Emit("ScrapCar", "player", p.Addr.String(), "car", carID)
	return v
}

// TransferCar gives one of your cars to another player.
func TransferCar(cur realm, to address, carID string) {
	transferCar(cur.Previous().Address(), to, carID)
}

func transferCar(caller address, to address, carID string) {
	assertNotPaused()
	if !to.IsValid() {
		panic("invalid recipient")
	}
	p := ensurePlayer(caller)
	if to == p.Addr {
		panic("cannot transfer to yourself")
	}
	assertOwnsCar(p, carID)
	q := ensurePlayer(to)
	if len(q.Cars) >= MaxGarage {
		panic("recipient's garage is full")
	}
	mustOK(carLedger.TransferFrom(p.Addr, p.Addr, to, grc721.TokenID(carID)))
	p.Cars = removeStr(p.Cars, carID)
	if p.Car == carID {
		p.Car = ""
	}
	q.Cars = append(q.Cars, carID)
	if q.Car == "" {
		q.Car = carID
	}
	chain.Emit("TransferCar", "from", p.Addr.String(), "to", to.String(), "car", carID)
}

// ---------------------------------------------------------------------------
// Turf
// ---------------------------------------------------------------------------

func getDistrict(id int) *District {
	if !nl.ValidDistrict(id) {
		panic("unknown district")
	}
	return districts[id]
}

// assertReachable enforces that, once you (or your crew) hold turf, new turf
// must border it. Your first district can be anywhere.
func assertReachable(p *Player, id int) {
	if crewTurf(p) == 0 {
		return
	}
	for _, n := range nl.Neighbors(id) {
		if o := districts[n].Owner; o != "" && friendly(o, p.Addr) {
			return
		}
	}
	panic("too far from your turf: expand into a neighbouring district")
}

func setOwner(d *District, to address, t int64) {
	if d.Owner != "" {
		// pay out the previous owner's accrued yield before the takeover
		pay(d.Owner, pending(d, t))
		if prev := getPlayer(d.Owner); prev != nil && prev.Turf > 0 {
			prev.Turf--
		}
	}
	d.Owner = to
	d.ClaimedAt = t
	d.LastCollect = t
	if to != "" {
		if np := getPlayer(to); np != nil {
			np.Turf++
		}
	}
}

// ClaimTurf takes an unowned district for ClaimCost(tier) NEON.
func ClaimTurf(cur realm, district int) {
	claimTurf(cur.Previous().Address(), district)
}

func claimTurf(caller address, district int) {
	assertNotPaused()
	t := now()
	p := ensurePlayer(caller)
	assertFree(p, t)
	d := getDistrict(district)
	if d.Owner != "" {
		panic("district is owned: contest it instead")
	}
	assertReachable(p, district)
	spend(p.Addr, nl.ClaimCost(nl.Tier(district)), "claim")
	setOwner(d, p.Addr, t)
	d.Defense = nl.Tier(district) * 10
	addRep(p, 50)
	pushEvent(p.Name + " claimed " + nl.DistrictName(district))
	chain.Emit("ClaimTurf", "player", p.Addr.String(), "district", itoa(district))
}

// AttackPower is a player's strength when contesting turf.
func AttackPower(p *Player) int {
	speed, armor := p.carStats()
	rep := int(p.Rep / 50)
	if rep > 200 {
		rep = 200
	}
	return rep + (speed+armor)*5 + crewTurf(p)*5
}

// DefensePower is a district's strength against attacks.
func DefensePower(d *District) int {
	return d.Defense + nl.Tier(d.ID)*20
}

// ContestTurf attacks a rival district. Costs AttackCost(tier) NEON and heat;
// on success the district (and half its defense) changes hands.
func ContestTurf(cur realm, district int) string {
	assertDirectCall(cur)
	return contestTurf(cur.Previous().Address(), district)
}

func contestTurf(caller address, district int) string {
	assertNotPaused()
	t := now()
	p := ensurePlayer(caller)
	assertFree(p, t)
	if p.CooldownUntil > t {
		panic("lie low: cooldown " + i64(p.CooldownUntil-t) + "s left")
	}
	d := getDistrict(district)
	if d.Owner == "" {
		panic("district is unowned: claim it instead")
	}
	if friendly(d.Owner, p.Addr) {
		panic("that's friendly turf")
	}
	assertReachable(p, district)
	tier := nl.Tier(district)
	spend(p.Addr, nl.AttackCost(tier), "attack")
	stars := p.stars(t)
	odds := nl.AttackOdds(AttackPower(p), DefensePower(d), stars)
	p.addHeat(t, 60)
	p.CooldownUntil = t + nl.Cooldown(120, stars)
	victim := d.Owner
	if rng(p.Addr).Roll(odds) {
		setOwner(d, p.Addr, t)
		d.Defense = d.Defense / 2
		addRep(p, int64(100*tier))
		msg := p.Name + " seized " + nl.DistrictName(district)
		if v := getPlayer(victim); v != nil {
			msg += " from " + v.Name
		}
		pushEvent(msg)
		chain.Emit("ContestTurf", "player", p.Addr.String(), "district", itoa(district), "result", "success", "victim", victim.String())
		return "SUCCESS: " + msg
	}
	d.Defense = nl.Clamp(d.Defense+5, 0, nl.MaxDefense)
	pushEvent(p.Name + " failed to take " + nl.DistrictName(district))
	chain.Emit("ContestTurf", "player", p.Addr.String(), "district", itoa(district), "result", "fail")
	return "FAILED: the defenders held " + nl.DistrictName(district)
}

// FortifyTurf burns NEON to raise a district's defense (1 point per 10 NEON).
// Crewmates can fortify each other's turf.
func FortifyTurf(cur realm, district int, amount int64) {
	fortifyTurf(cur.Previous().Address(), district, amount)
}

func fortifyTurf(caller address, district int, amount int64) {
	assertNotPaused()
	p := ensurePlayer(caller)
	d := getDistrict(district)
	if d.Owner == "" || !friendly(d.Owner, p.Addr) {
		panic("you can only fortify your own or your crew's turf")
	}
	if amount < 10 {
		panic("minimum 10 NEON")
	}
	room := int64(nl.MaxDefense - d.Defense)
	pts := amount / 10
	if pts > room {
		pts = room
	}
	if pts <= 0 {
		panic("district is fully fortified")
	}
	spend(p.Addr, pts*10, "fortify")
	d.Defense += int(pts)
	chain.Emit("FortifyTurf", "player", p.Addr.String(), "district", itoa(district), "defense", itoa(d.Defense))
}

// CollectTurf collects accrued yield from all of your districts.
func CollectTurf(cur realm) int64 {
	return collectTurf(cur.Previous().Address())
}

func collectTurf(caller address) int64 {
	assertNotPaused()
	t := now()
	p := ensurePlayer(caller)
	var total int64
	for i := 0; i < nl.NumDistricts; i++ { // fixed bound: 36 districts
		d := districts[i]
		if d.Owner == p.Addr {
			total += pending(d, t)
			d.LastCollect = t
		}
	}
	if total == 0 {
		panic("nothing to collect yet")
	}
	pay(p.Addr, total)
	addRep(p, total/20)
	chain.Emit("CollectTurf", "player", p.Addr.String(), "amount", i64(total))
	return total
}

// AbandonTurf gives up one of your districts (its yield is paid out first).
func AbandonTurf(cur realm, district int) {
	abandonTurf(cur.Previous().Address(), district)
}

func abandonTurf(caller address, district int) {
	assertNotPaused()
	p := ensurePlayer(caller)
	d := getDistrict(district)
	if d.Owner != p.Addr {
		panic("not your district")
	}
	setOwner(d, "", now())
	d.Defense = 0
	pushEvent(p.Name + " abandoned " + nl.DistrictName(district))
}

// ---------------------------------------------------------------------------
// Crews
// ---------------------------------------------------------------------------

// CreateCrew founds a crew (CrewCost NEON). You become its boss.
func CreateCrew(cur realm, name, tag string) int {
	return createCrew(cur.Previous().Address(), name, tag)
}

func createCrew(caller address, name, tag string) int {
	assertNotPaused()
	if !nl.ValidName(name) {
		panic("invalid crew name")
	}
	if !nl.ValidTag(tag) {
		panic("invalid tag: 2-5 uppercase letters/digits")
	}
	p := ensurePlayer(caller)
	if p.CrewID != 0 {
		panic("leave your current crew first")
	}
	spend(p.Addr, CrewCost, "crew charter")
	crewSeq++
	c := &Crew{ID: crewSeq, Name: name, Tag: tag, Boss: p.Addr, Members: []address{p.Addr}, Created: now()}
	crews.Set(pad(c.ID), c)
	p.CrewID = c.ID
	p.Invites = nil
	pushEvent(p.Name + " founded crew [" + tag + "] " + name)
	chain.Emit("CreateCrew", "boss", p.Addr.String(), "crew", itoa(c.ID))
	return c.ID
}

// InviteToCrew lets the boss invite a player.
func InviteToCrew(cur realm, who address) {
	inviteToCrew(cur.Previous().Address(), who)
}

func inviteToCrew(caller address, who address) {
	assertNotPaused()
	p := ensurePlayer(caller)
	c := getCrew(p.CrewID)
	if c == nil || c.Boss != p.Addr {
		panic("only a crew boss can invite")
	}
	if len(c.Members) >= MaxCrewMembers {
		panic("crew is full")
	}
	q := getPlayer(who)
	if q == nil {
		panic("that player hasn't joined the game yet")
	}
	if q.CrewID == c.ID {
		panic("already in your crew")
	}
	for _, id := range q.Invites {
		if id == c.ID {
			return
		}
	}
	if len(q.Invites) >= MaxInvites {
		q.Invites = q.Invites[1:]
	}
	q.Invites = append(q.Invites, c.ID)
	chain.Emit("InviteToCrew", "crew", itoa(c.ID), "player", who.String())
}

// JoinCrew accepts an invite.
func JoinCrew(cur realm, crewID int) {
	joinCrew(cur.Previous().Address(), crewID)
}

func joinCrew(caller address, crewID int) {
	assertNotPaused()
	p := ensurePlayer(caller)
	if p.CrewID != 0 {
		panic("leave your current crew first")
	}
	invited := false
	rest := []int{}
	for _, id := range p.Invites {
		if id == crewID {
			invited = true
		} else {
			rest = append(rest, id)
		}
	}
	if !invited {
		panic("no invite from that crew")
	}
	c := getCrew(crewID)
	if c == nil {
		panic("crew disbanded")
	}
	if len(c.Members) >= MaxCrewMembers {
		panic("crew is full")
	}
	c.Members = append(c.Members, p.Addr)
	p.CrewID = c.ID
	p.Invites = rest
	pushEvent(p.Name + " joined [" + c.Tag + "] " + c.Name)
	chain.Emit("JoinCrew", "crew", itoa(c.ID), "player", p.Addr.String())
}

func leave(p *Player, c *Crew) {
	c.Members = removeAddr(c.Members, p.Addr)
	p.CrewID = 0
	if len(c.Members) == 0 {
		crews.Remove(pad(c.ID))
		pushEvent("crew [" + c.Tag + "] " + c.Name + " disbanded")
		return
	}
	if c.Boss == p.Addr {
		c.Boss = c.Members[0]
	}
}

// LeaveCrew quits your crew. If the boss leaves, the next member takes over;
// the last member out disbands it. Your turf stays yours.
func LeaveCrew(cur realm) {
	leaveCrew(cur.Previous().Address())
}

func leaveCrew(caller address) {
	assertNotPaused()
	p := ensurePlayer(caller)
	c := getCrew(p.CrewID)
	if c == nil {
		panic("you are not in a crew")
	}
	leave(p, c)
	chain.Emit("LeaveCrew", "crew", itoa(c.ID), "player", p.Addr.String())
}

// KickFromCrew lets the boss remove a member.
func KickFromCrew(cur realm, who address) {
	kickFromCrew(cur.Previous().Address(), who)
}

func kickFromCrew(caller address, who address) {
	assertNotPaused()
	p := ensurePlayer(caller)
	c := getCrew(p.CrewID)
	if c == nil || c.Boss != p.Addr {
		panic("only a crew boss can kick")
	}
	if who == p.Addr {
		panic("use LeaveCrew")
	}
	q := getPlayer(who)
	if q == nil || q.CrewID != c.ID {
		panic("not a member")
	}
	leave(q, c)
	chain.Emit("KickFromCrew", "crew", itoa(c.ID), "player", who.String())
}

// ---------------------------------------------------------------------------
// Admin
// ---------------------------------------------------------------------------

func assertAdmin(caller address) {
	if caller != admin {
		panic("admin only")
	}
}

// SetPaused freezes or unfreezes all game actions (admin only).
func SetPaused(cur realm, v bool) {
	setPaused(cur.Previous().Address(), v)
}

func setPaused(caller address, v bool) {
	assertAdmin(caller)
	paused = v
	chain.Emit("SetPaused", "paused", strconv.FormatBool(v))
}

// TransferAdmin hands the admin role to another address (admin only).
func TransferAdmin(cur realm, to address) {
	transferAdmin(cur.Previous().Address(), to)
}

func transferAdmin(caller address, to address) {
	assertAdmin(caller)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
	chain.Emit("TransferAdmin", "to", to.String())
}

// Admin returns the current admin address.
func Admin() address { return admin }

// IsPaused reports whether the game is paused.
func IsPaused() bool { return paused }

// BalanceOf returns a player's NEON balance.
func BalanceOf(addr address) int64 { return NEON.BalanceOf(addr) }
