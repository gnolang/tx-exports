// Package audit (r/clarion/audit) is an on-chain fairness auditor for Gno.
//
// Anyone can ask it to audit a round from a supported realm. The VM then
// reads that realm's own published proof, recomputes the outcome with the
// realm's own published algorithm, and records pass or fail on-chain with
// the block height and who asked. No off-chain script, no trusted party:
// the audit is a transaction anyone can repeat.
//
// Supported today:
//   - Clarion beacon v5 and Clarion Settle (our own, audited the same way)
//   - FairDrop raffles (github.com/dorithesky/gno-fairdrop)
//   - Tavern21 roulette (github.com/Syntessa/tavern-21)
//
// FairDrop and Tavern21 are other teams' projects. Their schemes and code
// are theirs; this realm imports their deployed packages and simply checks
// that every stored result is what their own code produces from their own
// public inputs. A realm whose every audit passes is shown as Clarion
// Certified on this realm's page.
package audit

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"

	fdf "gno.land/p/g1k6cl2huxpps9fxls8tqyxknvl7fgq9hua3f2yt/fairness"
	fd "gno.land/r/g1k6cl2huxpps9fxls8tqyxknvl7fgq9hua3f2yt/fairdrop"
	t21f "gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
	t21 "gno.land/r/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/tavern/v1"

	beacon "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6"
	"gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2"
)

// Target names, as used in Audit and on the Certified board.
const (
	TargetBeacon   = "clarion-beacon"
	TargetSettle   = "clarion-settle"
	TargetFairdrop = "fairdrop"
	TargetTavern21 = "tavern21"
)

// RoulettePockets is Tavern21's wheel size (0..36 plus 00).
const RoulettePockets = 38

type target struct {
	Name     string
	Realm    string
	Author   string
	Audits   int // audit transactions run
	Passed   int // distinct rounds whose latest audit passed
	Failed   int // distinct rounds whose latest audit failed
	LastAt   int64
	subjects map[string]bool // round id -> latest result
}

type entry struct {
	Seq     uint64
	Target  string
	Subject string
	Pass    bool
	Reason  string
	Height  int64
	By      string
}

var (
	targets avl.Tree // name -> *target
	log     avl.Tree // padded seq -> *entry
	nextSeq uint64
)

func init() {
	addTarget(TargetBeacon, "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6", "Clarion")
	addTarget(TargetSettle, "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2", "Clarion")
	addTarget(TargetFairdrop, fd.RealmPath, "FairDrop team")
	addTarget(TargetTavern21, "gno.land/r/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/tavern/v1", "Tavern21 team")
}

func addTarget(name, realmPath, author string) {
	targets.Set(name, &target{Name: name, Realm: realmPath, Author: author, subjects: map[string]bool{}})
}

// Audit recomputes one round of a supported realm inside the VM and records
// the verdict. It panics only when there is nothing to audit yet (unknown
// target, round not found, not drawn yet); a dishonest result is recorded
// as a failure, never hidden.
func Audit(cur realm, targetName string, roundID uint64) (pass bool, reason string) {
	if !cur.IsCurrent() {
		panic("clarion/audit: spoofed realm")
	}
	tv := targets.Get(targetName)
	if tv == nil {
		panic("clarion/audit: unknown target " + targetName)
	}
	switch targetName {
	case TargetBeacon:
		pass, reason = auditBeacon(roundID)
	case TargetSettle:
		pass, reason = auditSettle(roundID)
	case TargetFairdrop:
		pass, reason = CheckFairdropProof(fd.Proof(roundID))
	case TargetTavern21:
		pass, reason = CheckTavern21Round(t21.RoundJSON(roundID))
	}
	record(tv.(*target), strconv.FormatUint(roundID, 10), pass, reason, cur.Previous().Address().String())
	return pass, reason
}

func record(t *target, subject string, pass bool, reason, by string) {
	h := runtime.ChainHeight()
	prev, seen := t.subjects[subject]
	if seen {
		if prev {
			t.Passed--
		} else {
			t.Failed--
		}
	}
	t.subjects[subject] = pass
	if pass {
		t.Passed++
	} else {
		t.Failed++
	}
	t.Audits++
	t.LastAt = h
	log.Set(pad(nextSeq), &entry{Seq: nextSeq, Target: t.Name, Subject: subject, Pass: pass, Reason: reason, Height: h, By: by})
	nextSeq++
}

// ---- the checks ----

func auditBeacon(id uint64) (bool, string) {
	result, ok := beacon.GetRandomness(id)
	if !ok {
		panic("clarion/audit: beacon request not fulfilled")
	}
	if !beacon.VerifyReceipt(id, result) {
		return false, "stored result does not match its reveals"
	}
	return true, "result recomputed from its reveals"
}

func auditSettle(id uint64) (bool, string) {
	if _, ok := settle.Get(id); !ok {
		panic("clarion/audit: resolution not found")
	}
	if !settle.Verify(id) {
		return false, "answer disagrees with the oracle's price history"
	}
	return true, "answer matches the oracle's price history"
}

// CheckFairdropProof audits a FairDrop draw from its Proof() JSON using
// FairDrop's own fairness package: every revealed secret must open its
// seal, the seed must be the fold of the reveals, and the recorded winners
// must be exactly what fairness.Draw picks from that seed.
func CheckFairdropProof(proof string) (bool, string) {
	v, err := parseJSON(proof)
	if err != nil {
		return false, "proof is not valid JSON"
	}
	domain, err1 := v.getStr("domain")
	chainID, err2 := v.getStr("chain_id")
	event, err3 := v.getInt("event")
	slots, err4 := v.getInt("slots")
	seed, err5 := v.getStr("seed")
	ents, err6 := v.getArr("entrants")
	for _, e := range []error{err1, err2, err3, err4, err5, err6} {
		if e != nil {
			return false, "malformed proof: " + e.Error()
		}
	}
	if seed == "" {
		panic("clarion/audit: event not drawn yet")
	}
	var eligible []fdf.Ticket
	var leaves []string
	var recorded []string
	ranked := map[int64]string{}
	for _, e := range ents {
		addr, ea := e.getStr("address")
		w, eb := e.getInt("weight")
		seal, ec := e.getStr("seal")
		secret, ed := e.getStr("secret")
		rank, ee := e.getInt("rank")
		for _, x := range []error{ea, eb, ec, ed, ee} {
			if x != nil {
				return false, "malformed entrant: " + x.Error()
			}
		}
		if rank > 0 {
			ranked[rank] = addr
		}
		if secret == "" {
			continue
		}
		if !fdf.VerifySeal(seal, domain, addr, w, secret) {
			return false, "secret of " + addr + " does not open its seal"
		}
		eligible = append(eligible, fdf.Ticket{ID: addr, Weight: uint64(w), Commit: seal})
		leaves = append(leaves, fdf.Leaf(seal, secret))
	}
	if fdf.Seed(domain, chainID, uint64(event), leaves) != seed {
		return false, "seed is not the fold of the revealed secrets"
	}
	for r := int64(1); r <= int64(len(ranked)); r++ {
		a, ok := ranked[r]
		if !ok {
			return false, "recorded ranks have a gap"
		}
		recorded = append(recorded, a)
	}
	winners := fdf.Draw(seed, eligible, int(slots))
	if len(winners) != len(recorded) {
		return false, "wrong number of winners recorded"
	}
	for i := range winners {
		if winners[i] != recorded[i] {
			return false, "winner #" + strconv.Itoa(i+1) + " is not what the draw picks"
		}
	}
	return true, strconv.Itoa(len(leaves)) + " seals, seed and " + strconv.Itoa(len(winners)) + " winner(s) recomputed"
}

// CheckTavern21Round audits a Tavern21 roulette round from its RoundJSON
// using Tavern21's own fairness package: the revealed house seed must
// match the commitment, and every bet's pocket must be what
// fairness.Derive gives for that player and client seed.
func CheckTavern21Round(round string) (bool, string) {
	v, err := parseJSON(round)
	if err != nil {
		return false, "round is not valid JSON"
	}
	id, e1 := v.getInt("id")
	commitHex, e2 := v.getStr("commit")
	seedHex, e3 := v.getStr("seed")
	bets, e4 := v.getArr("bets")
	for _, e := range []error{e1, e2, e3, e4} {
		if e != nil {
			return false, "malformed round: " + e.Error()
		}
	}
	if seedHex == "" {
		panic("clarion/audit: round not revealed yet")
	}
	seed, err := t21f.ParseHex32(seedHex)
	if err != nil {
		return false, "seed is not 32 bytes of hex"
	}
	commit, err := t21f.ParseHex32(commitHex)
	if err != nil {
		return false, "commit is not 32 bytes of hex"
	}
	if !t21f.VerifyCommit(seed[:], commit) {
		return false, "revealed seed does not match the commitment"
	}
	for i, b := range bets {
		player, ea := b.getStr("player")
		cs, eb := b.getStr("clientSeed")
		res, ec := b.getInt("result")
		for _, x := range []error{ea, eb, ec} {
			if x != nil {
				return false, "malformed bet: " + x.Error()
			}
		}
		if len(player) > t21f.MaxPlayerLen {
			return false, "player id too long"
		}
		got := t21f.Derive(seed[:], uint64(id), player, cs, RoulettePockets)
		if int64(got) != res {
			return false, "bet " + strconv.Itoa(i+1) + " landed on " + strconv.FormatUint(got, 10) +
				", stored " + strconv.FormatInt(res, 10)
		}
	}
	return true, "commitment and " + strconv.Itoa(len(bets)) + " spin(s) recomputed"
}

// ---- reads ----

// Certified reports whether every round of a target audited so far passed
// (and at least one was audited).
func Certified(targetName string) bool {
	tv := targets.Get(targetName)
	if tv == nil {
		return false
	}
	t := tv.(*target)
	return t.Passed > 0 && t.Failed == 0
}

// GetTarget returns a target's record as a plain string:
// name|realm|author|audits|passed|failed|lastAt|certified
func GetTarget(targetName string) (string, bool) {
	tv := targets.Get(targetName)
	if tv == nil {
		return "", false
	}
	t := tv.(*target)
	c := "false"
	if Certified(targetName) {
		c = "true"
	}
	return t.Name + "|" + t.Realm + "|" + t.Author + "|" + strconv.Itoa(t.Audits) + "|" + strconv.Itoa(t.Passed) + "|" +
		strconv.Itoa(t.Failed) + "|" + strconv.FormatInt(t.LastAt, 10) + "|" + c, true
}

// AuditCount is how many audits have ever run.
func AuditCount() uint64 { return nextSeq }

func pad(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
