// Package govern reports how GovDAO is set up and what it allows, read from its
// code on chain, so an article can compare it with the constitution. Anyone may
// call Refresh or Report.
package govern

import (
	"strconv"
	"strings"

	"gno.land/r/gov/dao"
	"gno.land/r/gov/dao/memberstore/v0"
	"gno.land/r/nym-kiniapp001/kini/v5"
	sysnames "gno.land/r/sys/names"
	"gno.land/r/sys/params"
)

const maxScan = 200 // proposals counted per call

var (
	names     = []string{"t1-votes", "t2-votes", "t3-votes", "t1-target", "proposals", "names-enforced", "run-allowlist", "code", "validator-fee", "key-rotation-blocks"}
	proposals int64 // counted so far; they are numbered without gaps
)

// Refresh reports every fact.
func Refresh(cur realm) {
	count()
	for _, name := range names {
		kini.Record(cross(cur), name, read(name))
	}
}

// Report reports one fact.
func Report(cur realm, name string) {
	count()
	kini.Record(cross(cur), name, read(name))
}

func count() {
	proposals = countFrom(proposals, func(id int64) bool {
		_, err := dao.GetProposal(dao.ProposalID(id))
		return err == nil
	})
}

// countFrom goes on from n proposals. The first one has number 0.
func countFrom(n int64, exists func(id int64) bool) int64 {
	for i := 0; i < maxScan && exists(n); i++ {
		n++
	}
	return n
}

func read(name string) string {
	switch name {
	case "t1-votes":
		return votes(memberstore.T1)
	case "t2-votes":
		return votes(memberstore.T2)
	case "t3-votes":
		return votes(memberstore.T3)
	case "t1-target": // the fewest T1 members GovDAO aims for
		var none memberstore.TiersByName // T1 does not look at the other tiers
		return strconv.Itoa(tier(memberstore.T1).MinSize(memberstore.NewMembersByTier(), none))
	case "proposals":
		return strconv.FormatInt(proposals, 10)
	case "names-enforced": // only the holder of a name can deploy under it
		if sysnames.IsEnabled() && !sysnames.IsPaused() {
			return "yes"
		}
		return "no"
	case "run-allowlist": // how many addresses may use "maketx run"; 0 means everybody
		return strconv.Itoa(len(params.GetRunSubmitters()))
	case "code":
		return strings.Join(dao.AllowedDAOs(), " ")
	case "validator-fee": // ugnot, to register as a validator operator
		return strconv.FormatUint(params.GetValoperRegisterFee(), 10)
	case "key-rotation-blocks": // between two changes of a validator's signing key
		return strconv.FormatInt(params.GetValoperRotationPeriodBlocks(), 10)
	}
	panic("no such fact: " + name)
}

func votes(name string) string {
	return strconv.FormatFloat(tier(name).BasePower, 'f', -1, 64)
}

func tier(name string) memberstore.Tier {
	t, ok := memberstore.GetTier(name)
	if !ok {
		panic("GovDAO has no tier " + name)
	}
	return t
}

// Render shows the last count and what the code says right now.
func Render(_ string) string {
	about := []string{"Votes of a T1 member", "Votes of a T2 member, before the cap", "Votes of a T3 member, before the cap",
		"The fewest T1 members GovDAO aims for", "Proposals made so far, at the last report", "Only the holder of a name can deploy under it",
		"Addresses that may use `maketx run`; 0 means everybody", "The code that runs GovDAO now",
		"Fee in ugnot to register as a validator operator", "Blocks between two changes of a validator's signing key"}
	out := "# GovDAO facts for Kini\n\nRead from the code of [GovDAO](/r/gov/dao):\n\n| Fact | Value | Meaning |\n|---|---|---|\n"
	for i, name := range names {
		out += "| " + name + " | " + read(name) + " | " + about[i] + " |\n"
	}
	return out + "\n<gno-button href=\"/r/nym-kiniapp001/govern/v5$help&func=Refresh\" label=\"Report these to Kini\" />\n"
}
