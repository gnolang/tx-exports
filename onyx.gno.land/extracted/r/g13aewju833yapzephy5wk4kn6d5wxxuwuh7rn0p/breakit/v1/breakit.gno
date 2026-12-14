package breakit

// BreakIt v1: bug bounties the chain pays out by itself.
//
// An author's code realm registers a Check (a pure /p/ function that
// returns true when an input breaks a public rule). Anyone can fund it.
// A hunter seals an input first (Commit), then reveals it in a later
// block (Reveal). The hub runs the check. A real break opens a short
// settle window where any strictly earlier seal can take priority, then
// anyone can Settle and the pot goes to the earliest sealed finder.
//
// Money can leave this realm only two ways:
//   1. Settle: the whole pot of a broken bounty to its proven finder.
//   2. Withdraw: a funder's own contribution back to that funder, after a
//      public notice period during which it can still be won.
// There is no owner, no admin key, no pause and no upgrade path.

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/rule"
	"gno.land/p/nt/avl/v0"
)

// HubPath is this realm's package path. It is part of every seal.
const HubPath = "gno.land/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1"

// Limits. Mainnet makes a block about every 3.5 seconds (measured on
// 13 Dec 2026 over 2,000 blocks), which sets the human-sized windows.
const (
	MaxInputBytes         = 2048   // hard cap on any bounty's input size
	MaxOpenSealsPerHunter = 3      // open seals per hunter per bounty
	SettleWindowBlocks    = 30     // about 1 to 2 minutes for earlier seals to take priority
	MinNoticeBlocks       = 25000  // about 24 hours before a funder can take money back
	MaxNoticeBlocks       = 750000 // about 30 days
	MinFund               = 100000 // 0.1 GNOT, in ugnot
	Denom                 = "ugnot"
	MaxTitle              = 80
	MaxRuleText           = 500
	MaxSourceRef          = 200
	MaxListLimit          = 50
)

// Bounty status values.
const (
	StatusOpen     = "open"
	StatusSettling = "settling"
	StatusBroken   = "broken"
)

type contribution struct {
	amount  int64
	readyAt int64 // 0 = no withdraw request; else the first height Withdraw works
}

type sealRec struct {
	hunter address
	height int64
}

type finding struct {
	hunter       address
	sealHeight   int64
	revealHeight int64
	input        string
	crashed      bool
}

type bounty struct {
	id            uint64
	registrar     string
	title         string
	ruleText      string
	sourceRef     string
	check         rule.Check
	crashCounts   bool
	maxInput      int
	noticeBlocks  int64
	status        string
	pot           int64
	contributions *avl.Tree // funder address -> *contribution
	seals         *avl.Tree // seal hex -> *sealRec
	openSeals     *avl.Tree // hunter address -> int
	sealCount     int
	heldCount     int
	provisional   *finding
	settleAt      int64
	winner        *finding
	paid          int64
	paidHeight    int64
	createdHeight int64
}

var (
	bounties    = avl.NewTree() // padded id -> *bounty
	nextID      uint64
	totalPaid   int64
	totalHeld   int64 // sum of all pots, kept in step with every money move
	brokenCount int
)

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getBounty(id uint64) *bounty {
	v := bounties.Get(padID(id))
	if v == nil {
		panic("bounty not found")
	}
	return v.(*bounty)
}

func height() int64 { return runtime.ChainHeight() }

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func utoa(n uint64) string { return strconv.FormatUint(n, 10) }

// Register adds a new bounty. Only a deployed code realm can call it, so
// the check it passes is always readable on chain (MsgRun scripts and
// plain user calls are refused). The check should live in a /p/ package.
func Register(cur realm, check rule.Check, title, ruleText, sourceRef string, maxInput int, noticeBlocks int64, crashCounts bool) uint64 {
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("only a deployed code realm can register a bounty")
	}
	if check == nil {
		panic("check is required")
	}
	if len(title) == 0 || len(title) > MaxTitle || !rule.IsPlain(title) {
		panic("title must be 1 to 80 plain characters")
	}
	if len(ruleText) == 0 || len(ruleText) > MaxRuleText || !rule.IsPlain(ruleText) {
		panic("rule text must be 1 to 500 plain characters")
	}
	if len(sourceRef) > MaxSourceRef || !rule.IsPlain(sourceRef) {
		panic("source ref must be at most 200 plain characters")
	}
	if maxInput < 1 || maxInput > MaxInputBytes {
		panic("max input must be 1 to 2048 bytes")
	}
	if noticeBlocks < MinNoticeBlocks || noticeBlocks > MaxNoticeBlocks {
		panic("notice blocks out of range")
	}
	nextID++
	b := &bounty{
		id:            nextID,
		registrar:     caller.PkgPath(),
		title:         title,
		ruleText:      ruleText,
		sourceRef:     sourceRef,
		check:         check,
		crashCounts:   crashCounts,
		maxInput:      maxInput,
		noticeBlocks:  noticeBlocks,
		status:        StatusOpen,
		contributions: avl.NewTree(),
		seals:         avl.NewTree(),
		openSeals:     avl.NewTree(),
		createdHeight: height(),
	}
	bounties.Set(padID(b.id), b)
	chain.Emit("BountyRegistered", "id", utoa(b.id), "registrar", b.registrar)
	return b.id
}

func avlNew() *avl.Tree { return avl.NewTree() }
