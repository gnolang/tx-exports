// Package mintmark_keeper posts Lamplighter jobs that sweep the commons of
// MintMark demurrage series. Value that has decayed since the last touch then
// reaches the series commons address without anyone minting or redeeming.
//
// SweepCommons takes no coins and can pay nobody but the commons, so the
// callback needs no special rights and this realm never holds GNOT.
//
// There is deliberately no ReclaimExpired job. In mintmark/v2 only the issuer
// of a series can reclaim it, and this realm issued none of the live series,
// so such a job would fail on every run. It becomes possible only if a keeper
// issues the series itself (the backing is then paid to the keeper realm, which
// needs a function to send it on) or if a later MintMark opens ReclaimExpired
// to any caller.
package mintmark_keeper

import (
	"errors"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

const (
	// RewardWhileListFills is the ugnot per run while MintMark's activity list
	// still has room. Each sweep adds an entry of about 1,200 bytes, and the
	// account that runs the job locks about 120,000 ugnot of storage deposit
	// for it. A smaller reward would leave that account worse off.
	RewardWhileListFills int64 = 200000

	// RewardOnceListFull is enough once the list holds its 20 entries: a new
	// entry then replaces an old one and locks almost nothing more.
	RewardOnceListFull int64 = 50000

	// operator alone can open and close jobs. It is written here rather than
	// taken from whoever deployed the realm.
	operator address = "g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2"
)

// job is what the callback needs to know about one registry job. Runs are not
// counted here: the registry already does, and a counter would add storage
// that the account running the job pays for.
type job struct {
	symbol   string
	minSweep int64
}

var jobs avl.Tree // job id -> *job

// Open posts a job that sweeps the commons of symbol and returns its id. The
// job starts empty: anyone can add oil with the registry's Fund.
//
// firstDue is a Unix time, and one in the past means now. interval is in
// seconds, and 0 means the job runs once. minSweep is the least ugnot a run
// must move. The reward of a job cannot change, so to switch from
// RewardWhileListFills to RewardOnceListFull, close the job and open another.
//
// A repeating job needs minSweep of at least its reward. SweepCommons also
// moves GNOT that someone sent straight to the vault, so with a lower minSweep
// a runner could send that little, run the job and keep the reward, at every
// interval until the oil is gone. With this rule each reward paid puts at least
// as much into the commons. A job that runs once may go lower: it can lose one
// reward at most.
func Open(cur realm, symbol string, firstDue, interval, reward, minSweep int64) uint64 {
	assertOperator(cur)
	if !mintmark.HasSeries(symbol) {
		panic("unknown series: " + symbol)
	}
	if minSweep <= 0 {
		panic("minSweep must be positive")
	}
	if interval != 0 && minSweep < reward {
		panic("a repeating job needs minSweep of at least its reward")
	}
	id := registry.Register(cross(cur), "MintMark: sweep commons of "+symbol, firstDue, interval, reward, sweep)
	jobs.Set(key(id), &job{symbol: symbol, minSweep: minSweep})
	return id
}

// Close cancels a job, whether or not it has run, and returns the oil it still
// holds to the operator.
func Close(cur realm, id uint64) {
	assertOperator(cur)
	if _, removed := jobs.Remove(key(id)); !removed {
		panic("not a job of this keeper")
	}
	registry.Cancel(cross(cur), id, operator)
}

// sweep is the callback the registry holds.
//
// The registry runs any callback for anyone, so another realm could post a job
// of its own that points here. The job id ties a call to a job opened above.
//
// When too little has accrued it returns an error, not nil. The registry then
// aborts the transaction, which undoes the transfer, keeps the oil and leaves
// the job due. A bot that simulates first spends nothing.
func sweep(cur realm, id uint64) error {
	if cur.Previous().PkgPath() != registry.Path() {
		return errors.New("only the lamplighter registry may call this")
	}
	v := jobs.Get(key(id))
	if v == nil {
		return errors.New("not a job of this keeper")
	}
	j := v.(*job)
	if mintmark.SweepCommons(cross(cur), j.symbol) < j.minSweep {
		return errors.New("too little to sweep yet")
	}
	return nil
}

// Operator returns the only account that can open and close jobs.
func Operator() address { return operator }

// JobInfo returns the series a job sweeps and the least ugnot a run must move.
// ok is false if the job is not open here.
func JobInfo(id uint64) (symbol string, minSweep int64, ok bool) {
	v := jobs.Get(key(id))
	if v == nil {
		return "", 0, false
	}
	j := v.(*job)
	return j.symbol, j.minSweep, true
}

func assertOperator(cur realm) {
	if cur.Previous().Address() != operator {
		panic("only the operator can do this")
	}
}

// key pads the id so the tree iterates in the order jobs were opened.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
