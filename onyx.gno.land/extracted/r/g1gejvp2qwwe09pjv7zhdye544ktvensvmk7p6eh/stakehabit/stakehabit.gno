// StakeHabit — on-chain accountability.
// Stake GNOT on a habit, check in every window, miss a check-in and
// your stake is split among everyone who stayed consistent.
package stakehabit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type Participant struct {
	addr     address
	checkins int
	settled  bool
}

type Habit struct {
	id          int
	title       string
	owner       address
	stake       int64 // ugnot per participant
	startHeight int64
	endHeight   int64
	interval    int64 // blocks per check-in window
	pot         int64 // total escrowed stake
	closed      bool
	slots       int
	participants map[address]*Participant
	order        []address // stable iteration order
}

var habits []*Habit

func NumHabits() int { return len(habits) }

// CreateHabit escrows the sender's stake and opens a new habit challenge.
func CreateHabit(cur realm, title string, interval, slots int64) int {
	caller := unsafe.OriginCaller()
	std_assert(title != "", "title is required")
	std_assert(interval > 0, "interval must be positive")
	std_assert(slots >= 2, "need at least 2 check-in windows")
	stake := unsafe.OriginSend().AmountOf("ugnot")
	std_assert(stake > 0, "send ugnot to stake your habit")
	h := &Habit{
		id:           len(habits),
		title:        title,
		owner:        caller,
		stake:        stake,
		startHeight:  runtime.ChainHeight(),
		endHeight:    runtime.ChainHeight() + interval*slots,
		interval:     interval,
		pot:          stake,
		slots:        int(slots),
		participants: map[address]*Participant{},
	}
	h.participants[caller] = &Participant{addr: caller}
	h.order = append(h.order, caller)
	habits = append(habits, h)
	chain.Emit("HabitCreated", "id", strconv.Itoa(h.id), "owner", string(caller), "stake", strconv.FormatInt(stake, 10))
	return h.id
}

// Join escrows stake and adds the caller to habit id before it ends.
func Join(cur realm, id int) {
	h := getHabit(id)
	caller := unsafe.OriginCaller()
	std_assert(!h.closed, "habit already closed")
	std_assert(runtime.ChainHeight() < h.endHeight, "habit already ended")
	p := h.participants[caller]
	if p != nil {
		panic("already joined")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	std_assert(sent == h.stake, "send exactly the habit stake in ugnot")
	h.participants[caller] = &Participant{addr: caller}
	h.order = append(h.order, caller)
	h.pot += sent
	chain.Emit("Joined", "id", strconv.Itoa(id), "addr", string(caller))
}

// CheckIn records the caller's presence for the current window of habit id.
func CheckIn(cur realm, id int) {
	h := getHabit(id)
	caller := unsafe.OriginCaller()
	std_assert(!h.closed, "habit already closed")
	p := h.participants[caller]
	std_assert(p != nil, "not a participant")
	w := int64(currentWindow(h))
	std_assert(int64(p.checkins) <= w, "already checked in for this window")
	p.checkins++
	chain.Emit("CheckIn", "id", strconv.Itoa(id), "addr", string(caller), "count", strconv.Itoa(p.checkins))
}

// Settle closes a finished habit: anyone who missed any window forfeits
// their stake; the forfeited pot is split equally among the consistent.
func Settle(cur realm, id int) {
	h := getHabit(id)
	std_assert(!h.closed, "habit already closed")
	std_assert(runtime.ChainHeight() >= h.endHeight, "habit not finished yet")
	h.closed = true
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	windows := int64(h.slots)
	var winners []*Participant
	var losers []*Participant
	for _, addr := range h.order {
		p := h.participants[addr]
		if int64(p.checkins) >= windows {
			winners = append(winners, p)
		} else {
			losers = append(losers, p)
		}
	}
	if len(winners) == 0 || len(losers) == 0 {
		// everyone consistent or everyone failed: refund everyone
		for _, addr := range h.order {
			b.SendCoins(habitAddr(cur), addr, chain.Coins{chain.NewCoin("ugnot", h.stake)})
			chain.Emit("Refunded", "id", strconv.Itoa(id), "addr", string(addr))
		}
		return
	}
	forfeit := int64(0)
	for _, l := range losers {
		forfeit += h.stake
		chain.Emit("Forfeited", "id", strconv.Itoa(id), "addr", string(l.addr))
	}
	share := forfeit / int64(len(winners))
	remainder := forfeit - share*int64(len(winners))
	for i, w := range winners {
		amount := h.stake + share
		if int64(i) < remainder {
			amount++
		}
		b.SendCoins(habitAddr(cur), w.addr, chain.Coins{chain.NewCoin("ugnot", amount)})
		chain.Emit("Rewarded", "id", strconv.Itoa(id), "addr", string(w.addr), "amount", strconv.FormatInt(amount, 10))
	}
}

func currentWindow(h *Habit) int {
	w := (runtime.ChainHeight() - h.startHeight) / h.interval
	if w < 0 {
		return 0
	}
	return int(w)
}

func getHabit(id int) *Habit {
	if id < 0 || id >= len(habits) {
		panic("habit not found")
	}
	return habits[id]
}

func habitAddr(cur realm) address { return cur.Address() }

func std_assert(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// ---- read / render API ----

func HabitInfo(id int) string {
	h := getHabit(id)
	var sb strings.Builder
	sb.WriteString("# " + h.title + "\n\n")
	sb.WriteString("- stake: " + strconv.FormatInt(h.stake, 10) + " ugnot\n")
	sb.WriteString("- window: " + strconv.FormatInt(h.interval, 10) + " blocks x " + strconv.Itoa(h.slots) + " slots\n")
	sb.WriteString("- pot: " + strconv.FormatInt(h.pot, 10) + " ugnot\n")
	sb.WriteString("- closed: " + strconv.FormatBool(h.closed) + "\n\n")
	sb.WriteString("| participant | check-ins |\n|---|---|\n")
	for _, addr := range h.order {
		p := h.participants[addr]
		sb.WriteString("| " + shortAddr(addr) + " | " + strconv.Itoa(p.checkins) + " |\n")
	}
	return sb.String()
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 10 {
		return s[:10] + "…"
	}
	return s
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# StakeHabit\n\n")
	sb.WriteString("Stake ugnot on a habit, check in every window. Miss one and your stake funds the consistent.\n\n")
	if path != "" {
		if id, err := strconv.Atoi(strings.TrimPrefix(path, "/")); err == nil && id >= 0 && id < len(habits) {
			return sb.String() + HabitInfo(id)
		}
	}
	sb.WriteString("| id | habit | stake | participants | pot |\n|---|---|---|---|---|\n")
	for _, h := range habits {
		sb.WriteString("| " + strconv.Itoa(h.id) + " | [" + h.title + "](/r/" + "gno.land/r/g1gejvp2qwwe09pjv7zhdye544ktvensvmk7p6eh/stakehabit" + ":" + strconv.Itoa(h.id) + ") | " +
			strconv.FormatInt(h.stake, 10) + " | " + strconv.Itoa(len(h.order)) + " | " + strconv.FormatInt(h.pot, 10) + " |\n")
	}
	if len(habits) == 0 {
		sb.WriteString("\nNo habits yet. Be the first to stake one.\n")
	}
	return sb.String()
}
