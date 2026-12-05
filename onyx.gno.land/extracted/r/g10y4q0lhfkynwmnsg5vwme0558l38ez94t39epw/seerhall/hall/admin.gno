package hall

import (
	"chain"
	"strconv"
)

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

func RemoveElder(cur realm, addr address) {
	assertAdmin(cur)
	elders.Remove(addr.String())
	chain.Emit("ElderRemoved", "elder", addr.String())
}

// SetParams changes the rules for questions asked from now on.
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
