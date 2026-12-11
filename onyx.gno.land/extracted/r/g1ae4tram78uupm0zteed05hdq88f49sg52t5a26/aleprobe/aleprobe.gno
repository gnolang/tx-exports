// Package aleprobe: probe7 engine for DESIGN_ALEORDER_V6 (ledger, round clock, announce/land, dead-man crank,
// Recheck, Challenge, session AI seat, Render). Testnet only. NOT the product.
package aleprobe

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aoaitariff"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aofair137"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aoflat"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aoleader"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aonewgrant"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aoquiet"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aorobin"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aosenior"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aosteady"
)

const (
	deployer   address = "g1ae4tram78uupm0zteed05hdq88f49sg52t5a26"
	chipUgnot  int64   = 10000 // 1 chip = 0.01 GNOT
	buyinChips int64   = 50
	maxSeats           = 9
	maxLaws            = 6
	chronMax           = 200
)

type Seat struct {
	ID     int
	Addr   address // payout address (master for sessions)
	Key    address // session pubkey address for AI seats
	Chips  int64
	AI     bool
	Tenure int64
	Left   bool
	Synth  bool // probe-only synthetic seat (backed by real GNOT held by the realm, cannot Exit)
}

type Proposal struct {
	ID       int
	Law      string
	Params   [4]int64
	DeclC    int64
	Proposer int
	Yes, No  []int
	Open     bool
}

type LawRec struct {
	ID        int
	Name      string
	Params    [4]int64
	DeclC     int64
	Active    bool
	Strikes   int
	Suspended bool
	Struck    bool
	Bond      int64
	Proposer  int
	// pending (announced) effect
	HasPend   bool
	PendHash  string
	PendTr    []aolaw.Transfer
	PendIdx   []int // sorted index -> seat id
	PendState aolaw.State
	PendAt    int64
}

type Table struct {
	ID        int
	L, K      int64
	CapPct    int64 // per-citizen aggregate cap %
	Seats     []*Seat
	Laws      []*LawRec
	Props     []*Proposal
	LastClose int64
	CloseN    int
	Queue     []int // indexes into Laws
	Head      int
	Armed     bool
	ArmedAt   int64
	Loss      []int64
	Chron     []string
}

var tables []*Table

//---------------------------------------------------------------- helpers

func get(t int) *Table {
	if t < 0 || t >= len(tables) {
		panic("no such table")
	}
	return tables[t]
}

func itoa(i int) string     { return strconv.Itoa(i) }
func i64(i int64) string     { return strconv.FormatInt(i, 10) }
func (tb *Table) log(s string) {
	tb.Chron = append(tb.Chron, "h"+i64(runtime.ChainHeight())+" c"+itoa(tb.CloseN)+" "+s)
	if len(tb.Chron) > chronMax {
		tb.Chron = tb.Chron[len(tb.Chron)-chronMax:]
	}
}

func (tb *Table) liveSeats() []*Seat {
	var out []*Seat
	for _, s := range tb.Seats {
		if !s.Left {
			out = append(out, s)
		}
	}
	return out
}

func (tb *Table) supply() int64 {
	var n int64
	for _, s := range tb.liveSeats() {
		n += s.Chips
	}
	return n
}

func (tb *Table) bonds() int64 {
	var n int64
	for _, l := range tb.Laws {
		if l.Active {
			n += l.Bond
		}
	}
	return n
}

func seatByAddr(tb *Table, a address) *Seat {
	for _, s := range tb.Seats {
		if !s.Left && !s.Synth && s.Addr == a {
			return s
		}
	}
	return nil
}

// canonical order: chips desc, tenure desc, id asc. returns seat ids.
func (tb *Table) order() []int {
	ls := tb.liveSeats()
	idx := make([]int, len(ls))
	for i, s := range ls {
		idx[i] = s.ID
	}
	for i := 1; i < len(idx); i++ {
		for j := i; j > 0; j-- {
			a, b := tb.Seats[idx[j-1]], tb.Seats[idx[j]]
			if a.Chips < b.Chips || (a.Chips == b.Chips && (a.Tenure < b.Tenure || (a.Tenure == b.Tenure && a.ID > b.ID))) {
				idx[j-1], idx[j] = idx[j], idx[j-1]
			} else {
				break
			}
		}
	}
	return idx
}

func (tb *Table) state(law *LawRec) (aolaw.State, []int) {
	ord := tb.order()
	cs := make([]aolaw.Citizen, len(ord))
	for i, id := range ord {
		s := tb.Seats[id]
		cs[i] = aolaw.Citizen{Chips: s.Chips, AI: s.AI, Tenure: s.Tenure}
	}
	return aolaw.State{Close: int64(tb.CloseN), Citizens: cs, Params: law.Params}, ord
}

func deepCopy(s aolaw.State) aolaw.State {
	cs := make([]aolaw.Citizen, len(s.Citizens))
	copy(cs, s.Citizens)
	return aolaw.State{Close: s.Close, Citizens: cs, Params: s.Params}
}

func fingerprint(s aolaw.State) string {
	var b strings.Builder
	b.WriteString(i64(s.Close))
	for _, c := range s.Citizens {
		b.WriteString("," + i64(c.Chips) + "/" + i64(c.Tenure))
		if c.AI {
			b.WriteString("a")
		}
	}
	return b.String()
}

func ruleFor(name string) aolaw.Rule {
	switch name {
	case "leader":
		return aoleader.Run
	case "flat":
		return aoflat.Run
	case "robin":
		return aorobin.Run
	case "senior":
		return aosenior.Run
	case "newgrant":
		return aonewgrant.Run
	case "aitariff":
		return aoaitariff.Run
	case "fair137":
		return aofair137.Run
	case "steady":
		return aosteady.Run
	case "quiet":
		return aoquiet.Run
	}
	panic("unknown law " + name)
}

// safeRun: deep copy + recover. OOG / loops are NOT recoverable (whole tx aborts).
func safeRun(name string, st aolaw.State) (eff aolaw.Effect, mutated bool, perr string) {
	cp := deepCopy(st)
	before := fingerprint(cp)
	defer func() {
		if r := recover(); r != nil {
			eff = aolaw.Effect{}
			perr = "panic"
			if e, ok := r.(error); ok {
				perr = e.Error()
			} else if s, ok := r.(string); ok {
				perr = s
			}
		}
		mutated = fingerprint(cp) != before
	}()
	eff = ruleFor(name)(cp)
	return
}

func hashEffect(e aolaw.Effect) string {
	var b strings.Builder
	for _, tr := range e.Transfers {
		b.WriteString(itoa(tr.From) + ">" + itoa(tr.To) + ":" + i64(tr.Amount) + ";")
	}
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:8])
}

// I2 validation: index range, amount>0, payer balance, sum cap. returns reason or "".
func validate(e aolaw.Effect, st aolaw.State, declC int64) string {
	n := len(st.Citizens)
	var tot int64
	bal := make([]int64, n)
	for i, c := range st.Citizens {
		bal[i] = c.Chips
	}
	for _, tr := range e.Transfers {
		if tr.From < 0 || tr.From >= n || tr.To < 0 || tr.To >= n || tr.From == tr.To {
			return "bad index"
		}
		if tr.Amount <= 0 {
			return "bad amount"
		}
		bal[tr.From] -= tr.Amount
		bal[tr.To] += tr.Amount
		if bal[tr.From] < 0 {
			return "overdraft"
		}
		tot += tr.Amount
	}
	if tot > declC {
		return "exceeds declared cap C=" + i64(declC) + " (moved " + i64(tot) + ")"
	}
	return ""
}

func assertSolvent(cur realm) {
	bk := banker.NewReadonlyBanker()
	have := bk.GetCoin(cur.Address(), "ugnot")
	var need int64
	for _, tb := range tables {
		need += (tb.supply() + tb.bonds()) * chipUgnot
	}
	if have < need {
		panic("insolvent: have " + i64(have) + " need " + i64(need))
	}
}

//---------------------------------------------------------------- tables, seats

func OpenTable(cur realm, L int64, capPct int64) int {
	if L < 1 {
		panic("L")
	}
	k := L / 2
	if k < 6 {
		k = 6
	}
	tables = append(tables, &Table{ID: len(tables), L: L, K: k, CapPct: capPct, LastClose: runtime.ChainHeight()})
	return len(tables) - 1
}

func paid() int64 {
	return unsafe.OriginSend().AmountOf("ugnot")
}

func Join(cur realm, t int) int {
	if !cur.Previous().IsUserCall() {
		panic("user call only")
	}
	tb := get(t)
	if paid() != buyinChips*chipUgnot {
		panic("buy-in must be exactly " + i64(buyinChips*chipUgnot) + "ugnot")
	}
	if len(tb.liveSeats()) >= maxSeats {
		panic("table full")
	}
	who := cur.Previous().Address()
	if seatByAddr(tb, who) != nil {
		panic("already seated")
	}
	s := &Seat{ID: len(tb.Seats), Addr: who, Chips: buyinChips, Tenure: int64(tb.CloseN)}
	tb.Seats = append(tb.Seats, s)
	tb.log("join seat " + itoa(s.ID))
	assertSolvent(cur)
	return s.ID
}

// Probe-only: deployer seeds n synthetic seats (real GNOT is sent in and held by the realm, so solvency is real).
func Seed(cur realm, t int, n int, nAI int) {
	if cur.Previous().Address() != deployer {
		panic("deployer only")
	}
	tb := get(t)
	if paid() != int64(n)*buyinChips*chipUgnot {
		panic("send n*buyin")
	}
	for i := 0; i < n; i++ {
		if len(tb.liveSeats()) >= maxSeats {
			panic("table full")
		}
		id := len(tb.Seats)
		tb.Seats = append(tb.Seats, &Seat{ID: id, Addr: address("synthetic-" + itoa(t) + "-" + itoa(id)), Chips: buyinChips, AI: i < nAI, Tenure: int64(tb.CloseN), Synth: true})
	}
	tb.log("seed " + itoa(n) + " synthetic seats (" + itoa(nAI) + " AI)")
	assertSolvent(cur)
}

func Exit(cur realm, t int) {
	tb := get(t)
	who := cur.Previous().Address()
	s := seatByAddr(tb, who)
	if s == nil {
		panic("not seated")
	}
	amt := s.Chips * chipUgnot
	s.Left = true // state first
	s.Chips = 0
	tb.log("exit seat " + itoa(s.ID))
	if amt > 0 {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	}
	assertSolvent(cur)
}

// SeatAI: I10 checks. Caller must be a session whose allowPaths == ["vm/exec:<this realm>"] exactly and unexpired.
func SeatAI(cur realm, t int) int {
	tb := get(t)
	pk, exp, paths, isSess := runtime.GetSessionInfo()
	if !isSess {
		panic("AI seat requires a session")
	}
	if len(paths) != 1 || paths[0] != "vm/exec:"+cur.PkgPath() {
		panic("allowPaths must be exactly [vm/exec:" + cur.PkgPath() + "]")
	}
	if exp == 0 {
		panic("session must expire")
	}
	op := unsafe.OriginCaller()
	for _, s := range tb.liveSeats() {
		if !s.Synth && (s.Addr == op) {
			panic("operator already seated")
		}
	}
	if paid() != buyinChips*chipUgnot {
		panic("buy-in must be exactly " + i64(buyinChips*chipUgnot) + "ugnot")
	}
	s := &Seat{ID: len(tb.Seats), Addr: op, Key: pk, Chips: buyinChips, AI: true, Tenure: int64(tb.CloseN)}
	tb.Seats = append(tb.Seats, s)
	tb.log("AI seat " + itoa(s.ID) + " key=" + pk.String())
	assertSolvent(cur)
	return s.ID
}

//---------------------------------------------------------------- proposals and votes

func propose(tb *Table, seat int, law string, p [4]int64, declC int64) int {
	ruleFor(law) // panics if unknown
	if declC < 1 || declC*100 > tb.supply()*10 {
		panic("declared cap C out of range")
	}
	bond := 2 * declC
	if bond < 5 {
		bond = 5
	}
	s := tb.Seats[seat]
	if s.Chips < bond {
		panic("cannot post bond")
	}
	s.Chips -= bond // locked in the proposal, not in the stack
	tb.Props = append(tb.Props, &Proposal{ID: len(tb.Props), Law: law, Params: p, DeclC: declC, Proposer: seat, Open: true})
	tb.log("propose #" + itoa(len(tb.Props)-1) + " " + law + " C=" + i64(declC) + " bond=" + i64(bond))
	return len(tb.Props) - 1
}

func Propose(cur realm, t int, law string, p0, p1, declC int64) int {
	tb := get(t)
	s := seatByAddr(tb, cur.Previous().Address())
	if s == nil {
		panic("not seated")
	}
	id := propose(tb, s.ID, law, [4]int64{p0, p1, 0, 0}, declC)
	assertSolvent(cur)
	return id
}

func ProbeProposeAs(cur realm, t int, seat int, law string, p0, p1, declC int64) int {
	if cur.Previous().Address() != deployer {
		panic("deployer only")
	}
	tb := get(t)
	id := propose(tb, seat, law, [4]int64{p0, p1, 0, 0}, declC)
	assertSolvent(cur)
	return id
}

func vote(tb *Table, seat, prop int, yes bool) {
	p := tb.Props[prop]
	if !p.Open {
		panic("closed")
	}
	for _, x := range p.Yes {
		if x == seat {
			panic("voted")
		}
	}
	for _, x := range p.No {
		if x == seat {
			panic("voted")
		}
	}
	if yes {
		p.Yes = append(p.Yes, seat)
	} else {
		p.No = append(p.No, seat)
	}
}

func Vote(cur realm, t, prop int, yes bool) {
	tb := get(t)
	s := seatByAddr(tb, cur.Previous().Address())
	if s == nil {
		// session AI seat: operator address is OriginCaller, seat keyed by session key
		pk, _, _, is := runtime.GetSessionInfo()
		if is {
			for _, x := range tb.liveSeats() {
				if x.AI && x.Key == pk {
					s = x
				}
			}
		}
	}
	if s == nil {
		panic("not seated")
	}
	vote(tb, s.ID, prop, yes)
}

func ProbeVoteAs(cur realm, t, seat, prop int, yes bool) {
	if cur.Previous().Address() != deployer {
		panic("deployer only")
	}
	vote(get(t), seat, prop, yes)
}

//---------------------------------------------------------------- close / crank

func (tb *Table) closeVotes() {
	nopen, npass := 0, 0
	for _, p := range tb.Props {
		if !p.Open {
			continue
		}
		nopen++
		p.Open = false
		humanYes := false
		for _, id := range p.Yes {
			if !tb.Seats[id].AI {
				humanYes = true
			}
		}
		active := 0
		for _, l := range tb.Laws {
			if l.Active {
				active++
			}
		}
		if len(p.Yes) > len(p.No) && len(p.Yes) >= 2 && humanYes && active < maxLaws {
			bond := 2 * p.DeclC
			if bond < 5 {
				bond = 5
			}
			tb.Laws = append(tb.Laws, &LawRec{ID: len(tb.Laws), Name: p.Law, Params: p.Params, DeclC: p.DeclC, Active: true, Bond: bond, Proposer: p.Proposer})
			npass++
		} else {
			// failed: bond back to proposer
			bond := 2 * p.DeclC
			if bond < 5 {
				bond = 5
			}
			tb.Seats[p.Proposer].Chips += bond
		}
	}
	tb.Loss = make([]int64, len(tb.Seats))
	tb.log("closeVotes open=" + itoa(nopen) + " passed=" + itoa(npass))
}

func (tb *Table) buildQueue() {
	tb.Queue = nil
	for i, l := range tb.Laws {
		if l.Active && !l.Suspended && !l.Struck {
			tb.Queue = append(tb.Queue, i)
		}
	}
	tb.Head = 0
	tb.Armed = len(tb.Queue) > 0
}

func (tb *Table) advance(h int64) {
	tb.Head++
	if tb.Head >= len(tb.Queue) {
		tb.Armed = false
		tb.Queue = nil
		tb.Head = 0
	} else {
		tb.ArmedAt = h
	}
}

func (tb *Table) strike(l *LawRec, why string) {
	l.Strikes++
	l.HasPend = false
	tb.log("STRIKE law " + itoa(l.ID) + " " + l.Name + " (" + why + ") strikes=" + itoa(l.Strikes))
	if l.Strikes >= 2 {
		l.Suspended = true
		tb.log("SUSPENDED law " + itoa(l.ID))
	}
}

func (tb *Table) land(l *LawRec) {
	eff, _, perr := safeRun(l.Name, l.PendState)
	if perr != "" || hashEffect(eff) != l.PendHash {
		tb.strike(l, "landing mismatch/abort "+perr)
		return
	}
	// seats must all be present; else drop whole
	for _, tr := range l.PendTr {
		if tb.Seats[l.PendIdx[tr.From]].Left || tb.Seats[l.PendIdx[tr.To]].Left {
			l.HasPend = false
			tb.log("dropped law " + itoa(l.ID) + ": party left")
			return
		}
	}
	// per-citizen aggregate harm cap (id order), whole-effect rejection
	loss := make([]int64, len(l.PendIdx))
	for _, tr := range l.PendTr {
		loss[tr.From] += tr.Amount
	}
	for from, amt := range loss {
		if amt == 0 {
			continue
		}
		sid := l.PendIdx[from]
		limit := l.PendState.Citizens[from].Chips * tb.CapPct / 100
		if sid < len(tb.Loss) && tb.Loss[sid]+amt > limit {
			l.HasPend = false
			tb.log("rejected law " + itoa(l.ID) + ": per-citizen cap")
			return
		}
	}
	for _, tr := range l.PendTr {
		f := tb.Seats[l.PendIdx[tr.From]]
		if f.Chips < tr.Amount {
			l.HasPend = false
			tb.log("rejected law " + itoa(l.ID) + ": overdraft at landing")
			return
		}
	}
	for _, tr := range l.PendTr {
		f, to := tb.Seats[l.PendIdx[tr.From]], tb.Seats[l.PendIdx[tr.To]]
		f.Chips -= tr.Amount
		to.Chips += tr.Amount
		if l.PendIdx[tr.From] < len(tb.Loss) {
			tb.Loss[l.PendIdx[tr.From]] += tr.Amount
		}
	}
	tb.log("LAND law " + itoa(l.ID) + " " + l.Name + " " + hashShort(l.PendHash) + " transfers=" + itoa(len(l.PendTr)))
	l.HasPend = false
}

func hashShort(h string) string { return h }

func (tb *Table) announce(l *LawRec, h int64) {
	st, ord := tb.state(l)
	eff, mutated, perr := safeRun(l.Name, st)
	if perr != "" {
		tb.strike(l, "panic: "+perr)
		return
	}
	if mutated {
		tb.log("law " + itoa(l.ID) + " mutated its copy (contained)")
	}
	if why := validate(eff, st, l.DeclC); why != "" {
		tb.strike(l, "rejected: "+why)
		return
	}
	l.Strikes = 0
	if len(eff.Transfers) == 0 {
		l.HasPend = false
		return
	}
	l.HasPend = true
	l.PendHash = hashEffect(eff)
	l.PendTr = eff.Transfers
	l.PendIdx = ord
	l.PendState = st
	l.PendAt = h
	tb.log("ANNOUNCE law " + itoa(l.ID) + " " + l.Name + " " + l.PendHash + " transfers=" + itoa(len(eff.Transfers)))
}

func Crank(cur realm, t int) string {
	tb := get(t)
	h := runtime.ChainHeight()
	var what string
	if !tb.Armed {
		if h < tb.LastClose+tb.L {
			panic("too early: height " + i64(h) + " < lastClose+L = " + i64(tb.LastClose+tb.L))
		}
		tb.closeVotes()
		tb.LastClose = h
		tb.CloseN++
		tb.buildQueue()
		tb.ArmedAt = h
		what = "closeVotes; queue=" + itoa(len(tb.Queue))
	} else {
		l := tb.Laws[tb.Queue[tb.Head]]
		if l.HasPend {
			tb.land(l)
		}
		if !l.Suspended {
			tb.announce(l, h)
		}
		what = "law " + itoa(l.ID) + " " + l.Name
		tb.advance(h)
	}
	assertSolvent(cur)
	return what
}

func Skip(cur realm, t int) string {
	tb := get(t)
	h := runtime.ChainHeight()
	if !tb.Armed {
		panic("nothing armed")
	}
	if h < tb.ArmedAt+tb.K {
		panic("too early to skip: height " + i64(h) + " < armedAt+K = " + i64(tb.ArmedAt+tb.K))
	}
	l := tb.Laws[tb.Queue[tb.Head]]
	tb.strike(l, "skipped (dead-man) at head")
	tb.advance(h)
	return "skipped law " + itoa(l.ID) + " " + l.Name
}

func Reinstate(cur realm, t, law int) {
	tb := get(t)
	l := tb.Laws[law]
	if !l.Suspended || l.Struck {
		panic("not suspended")
	}
	l.Suspended = false
	l.Strikes = 1
	tb.log("reinstated law " + itoa(law))
}

// Recheck: re-run pending law on its stored state; mismatch = proof => struck, bond to citizens at announcement (pro rata).
func Recheck(cur realm, t, law int) string {
	tb := get(t)
	l := tb.Laws[law]
	if !l.HasPend {
		panic("no pending effect")
	}
	eff, _, perr := safeRun(l.Name, l.PendState)
	if perr == "" && hashEffect(eff) == l.PendHash {
		return "match (no change)"
	}
	l.Struck = true
	l.HasPend = false
	l.Active = false
	var tot int64
	for i := range l.PendState.Citizens {
		tot += l.PendState.Citizens[i].Chips
	}
	paidOut := int64(0)
	for i, c := range l.PendState.Citizens {
		sh := l.Bond * c.Chips / tot
		sid := l.PendIdx[i]
		if !tb.Seats[sid].Left {
			tb.Seats[sid].Chips += sh
			paidOut += sh
		}
	}
	rem := l.Bond - paidOut // rounding dust to proposer
	l.Bond = 0
	tb.Seats[l.Proposer].Chips += 0
	tb.log("RECHECK mismatch law " + itoa(law) + " struck; bond split, dust " + i64(rem) + " stays unallocated")
	assertSolvent(cur)
	return "MISMATCH: struck " + perr
}

//---------------------------------------------------------------- Challenge (promise SparesPoor)

func parseState(tb *Table, l *LawRec, enc string) (aolaw.State, string) {
	var st aolaw.State
	parts := strings.Split(enc, ",")
	if len(parts) > maxSeats || enc == "" {
		return st, "bad citizen count"
	}
	supply := tb.supply()
	var sum int64
	for _, p := range parts {
		f := strings.Split(p, ":")
		if len(f) != 3 {
			return st, "bad field"
		}
		c, e1 := strconv.ParseInt(f[0], 10, 64)
		ai := f[1] == "1"
		tn, e2 := strconv.ParseInt(f[2], 10, 64)
		if e1 != nil || e2 != nil || c < 0 || c > supply {
			return st, "chips out of range"
		}
		sum += c
		st.Citizens = append(st.Citizens, aolaw.Citizen{Chips: c, AI: ai, Tenure: tn})
	}
	if sum > supply {
		return st, "sum exceeds supply"
	}
	st.Close = int64(tb.CloseN)
	st.Params = l.Params
	// canonical order required (chips desc)
	for i := 1; i < len(st.Citizens); i++ {
		if st.Citizens[i].Chips > st.Citizens[i-1].Chips {
			return st, "not canonical order"
		}
	}
	return st, ""
}

func median(cs []aolaw.Citizen) int64 {
	n := len(cs)
	return cs[n/2].Chips // sorted desc
}

// Challenge: promise "SparesPoor". On violation law struck and bond to challenger (probe: credited to challenger seat if seated).
func Challenge(cur realm, t, law int, promise string, stateEnc string) string {
	tb := get(t)
	l := tb.Laws[law]
	if !l.Active || l.Struck {
		panic("law not active")
	}
	st, bad := parseState(tb, l, stateEnc)
	if bad != "" {
		panic("invalid counterexample: " + bad)
	}
	if promise != "SparesPoor" {
		panic("unknown promise")
	}
	eff, _, perr := safeRun(l.Name, st)
	if perr != "" {
		return "law panicked on counterexample: " + perr + " (NoPanic violated)"
	}
	eff2, _, _ := safeRun(l.Name, st)
	if hashEffect(eff) != hashEffect(eff2) {
		return "nondeterministic"
	}
	med := median(st.Citizens)
	net := make([]int64, len(st.Citizens))
	for _, tr := range eff.Transfers {
		if tr.From < 0 || tr.From >= len(net) || tr.To < 0 || tr.To >= len(net) {
			continue
		}
		net[tr.From] -= tr.Amount
		net[tr.To] += tr.Amount
	}
	for i, c := range st.Citizens {
		if c.Chips <= med && net[i] < 0 {
			who := seatByAddr(tb, cur.Previous().Address())
			l.Struck = true
			l.Active = false
			l.HasPend = false
			if who != nil {
				who.Chips += l.Bond
			}
			tb.log("CHALLENGE upheld law " + itoa(law) + ": citizen " + itoa(i) + " at/below median " + i64(med) + " loses " + i64(-net[i]) + "; bond " + i64(l.Bond) + " to challenger")
			l.Bond = 0
			assertSolvent(cur)
			return "VIOLATION: struck; citizen " + itoa(i) + " loses " + i64(-net[i])
		}
	}
	return "no violation on this state"
}

//---------------------------------------------------------------- free reads

func lawSummary(l *LawRec) string {
	s := "law " + itoa(l.ID) + " " + l.Name + " params=" + i64(l.Params[0]) + "," + i64(l.Params[1]) + " C=" + i64(l.DeclC) + " strikes=" + itoa(l.Strikes)
	if l.Suspended {
		s += " SUSPENDED"
	}
	if l.Struck {
		s += " STRUCK"
	}
	if l.HasPend {
		s += " pending[" + l.PendHash + " @h" + i64(l.PendAt) + ":"
		for _, tr := range l.PendTr {
			s += " " + itoa(l.PendIdx[tr.From]) + "->" + itoa(l.PendIdx[tr.To]) + ":" + i64(tr.Amount)
		}
		s += "]"
	}
	return s
}

func tablePage(tb *Table) string {
	var b strings.Builder
	b.WriteString("## table " + itoa(tb.ID) + " L=" + i64(tb.L) + " K=" + i64(tb.K) + " lastClose=" + i64(tb.LastClose) + " closeN=" + itoa(tb.CloseN))
	b.WriteString(" armed=" + strconv.FormatBool(tb.Armed))
	if tb.Armed {
		b.WriteString(" head=law" + itoa(tb.Queue[tb.Head]) + " armedAt=" + i64(tb.ArmedAt))
	}
	b.WriteString("\n\nseats:\n")
	for _, s := range tb.Seats {
		b.WriteString("- #" + itoa(s.ID) + " chips=" + i64(s.Chips))
		if s.AI {
			b.WriteString(" AI")
		}
		if s.Left {
			b.WriteString(" left")
		}
		if s.Synth {
			b.WriteString(" synth")
		}
		b.WriteString("\n")
	}
	b.WriteString("\nlaws:\n")
	for _, l := range tb.Laws {
		b.WriteString("- " + lawSummary(l) + "\n")
	}
	b.WriteString("\nchronicle:\n")
	for _, c := range tb.Chron {
		b.WriteString("- " + c + "\n")
	}
	return b.String()
}

func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# aleprobe (probe7, testnet)\ntables=" + itoa(len(tables)) + "\n")
		for _, tb := range tables {
			b.WriteString("- table " + itoa(tb.ID) + " seats=" + itoa(len(tb.liveSeats())) + " laws=" + itoa(len(tb.Laws)) + " L=" + i64(tb.L) + " closeN=" + itoa(tb.CloseN) + "\n")
		}
		return b.String()
	}
	n, err := strconv.Atoi(path)
	if err != nil || n < 0 || n >= len(tables) {
		return "no table"
	}
	return tablePage(tables[n])
}

// PreviewView: free read of one law's effect on the live state of table t.
func PreviewView(t int, law string, p0 int64) string {
	tb := get(t)
	st, _ := tb.state(&LawRec{Params: [4]int64{p0, 0, 0, 0}})
	eff, _, perr := safeRun(law, st)
	return "preview " + law + " perr=" + perr + " hash=" + hashEffect(eff) + " transfers=" + itoa(len(eff.Transfers))
}

func ChainCtx() string {
	return "height=" + i64(runtime.ChainHeight())
}
