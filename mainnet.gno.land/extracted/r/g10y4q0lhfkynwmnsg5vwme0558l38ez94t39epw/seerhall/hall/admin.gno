package hall

import (
	"chain"
	"strconv"
)

// assertAdmin panics unless the caller is the admin. Admin functions take
// no coins.
func assertAdmin(cur realm) {
	noCoins(cur)
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

// AddHost lets addr ask questions (e.g. a DAO or project that needs forecasts).
func AddHost(cur realm, addr address) {
	assertAdmin(cur)
	hosts.Set(addr.String(), true)
	chain.Emit("HostAdded", "host", addr.String())
}

// RemoveHost stops addr from asking new questions. Questions it already
// asked are unaffected and still cannot be forecast by it.
func RemoveHost(cur realm, addr address) {
	assertAdmin(cur)
	hosts.Remove(addr.String())
	chain.Emit("HostRemoved", "host", addr.String())
}

// AddElder seeds the jury while few players have reached the jury level.
func AddElder(cur realm, addr address) {
	assertAdmin(cur)
	elders.Set(addr.String(), true)
	chain.Emit("ElderAdded", "elder", addr.String())
}

// RemoveElder removes addr from the elders. It can still judge if it
// qualifies by level.
func RemoveElder(cur realm, addr address) {
	assertAdmin(cur)
	elders.Remove(addr.String())
	chain.Emit("ElderRemoved", "elder", addr.String())
}

// SetParams changes the rules for questions asked from now on. Questions
// already asked keep the deposit and windows they were asked with.
//
//	bond           deposit to report or challenge, in ugnot (0 = none)
//	challengeSecs  how long a report can be challenged (>= 60)
//	voteSecs       how long the jury votes on a dispute (>= 60)
//	staleSecs      a question nobody reports is annulled this long after
//	               its resolve time (>= 60)
//	juryMinLevel   level a player needs to judge (1-10)
//	requireName    jurors who are not elders need a registered username
//
// The defaults are 1 GNOT, 24 hours, 48 hours, 30 days, level 3 and true.
func SetParams(cur realm, bond, challengeSecs, voteSecs, staleSecs int64, juryMinLevel int, requireName bool) {
	assertAdmin(cur)
	if bond < 0 {
		panic("bond must not be negative")
	}
	if challengeSecs < minWindow || voteSecs < minWindow || staleSecs < minWindow {
		panic("windows must be at least " + strconv.Itoa(minWindow) + " seconds")
	}
	if juryMinLevel < 1 || juryMinLevel > 10 {
		panic("juryMinLevel must be 1-10")
	}
	params = Params{bond, challengeSecs, voteSecs, staleSecs, juryMinLevel, requireName}
	chain.Emit("ParamsChanged")
}

// TransferAdmin hands the hall to a new admin (e.g. a DAO).
func TransferAdmin(cur realm, to address) {
	assertAdmin(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
	chain.Emit("AdminTransferred", "to", to.String())
}
