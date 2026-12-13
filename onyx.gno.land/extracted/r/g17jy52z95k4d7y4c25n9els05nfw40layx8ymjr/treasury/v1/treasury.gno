// Package treasury is a live consumer realm proving how any immutable Gno.land
// realm can embed p/vigil/pulse.HeartbeatOwner to gain automatic, verifiable
// admin succession instead of being permanently bricked if a single maintainer
// loses their key.
package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/pulse"
)

const denom = "ugnot"

var (
	guard        *pulse.HeartbeatOwner
	initialized  bool
	announcement string
	disburseSeq  uint64
	totalFunded  int64
	totalSpent   int64
)

// Initialize configures the succession-guarded guild treasury once.
func Initialize(cur realm, successor, guardian address, heartbeatSec, graceSec int64, notice string) {
	if initialized {
		panic("treasury already initialized")
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	ho, err := pulse.NewHeartbeatOwner(caller, successor, guardian, heartbeatSec, graceSec, now)
	if err != nil {
		panic(err.Error())
	}
	guard = ho
	initialized = true
	announcement = notice

	chain.Emit("TreasuryInitialized",
		"owner", caller.String(),
		"successor", successor.String(),
		"heartbeat_sec", strconv.FormatInt(heartbeatSec, 10),
		"grace_sec", strconv.FormatInt(graceSec, 10),
	)
}

// Fund accepts direct GNOT contributions into the guild treasury.
func Fund(cur realm) {
	mustInit()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("send positive ugnot to fund the treasury")
	}
	totalFunded += sent[0].Amount
	chain.Emit("TreasuryFunded", "from", cur.Previous().Address().String(), "amount", strconv.FormatInt(sent[0].Amount, 10))
}

// Disburse sends GNOT from the treasury to recipient. Active owner only.
// Automatically refreshes the owner's heartbeat when not in grace.
func Disburse(cur realm, recipient address, amount int64, memo string) {
	mustInit()
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	guard.AssertOwner(caller, now)

	if err := pulse.ValidateCanonicalAddress(recipient); err != nil {
		panic(err.Error())
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), denom) < amount {
		panic("insufficient treasury balance")
	}
	b.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin(denom, amount)))
	disburseSeq++
	totalSpent += amount

	chain.Emit("TreasuryDisbursed",
		"seq", strconv.FormatUint(disburseSeq, 10),
		"by", caller.String(),
		"to", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
		"memo", memo,
	)
}

// SetAnnouncement updates the guild notice. Active owner only.
func SetAnnouncement(cur realm, notice string) {
	mustInit()
	guard.AssertOwner(cur.Previous().Address(), time.Now().Unix())
	if len(notice) > 200 {
		panic("announcement max 200 bytes")
	}
	announcement = notice
}

// CheckIn proves the active owner is alive and vetoes any pending admin handover.
func CheckIn(cur realm) {
	mustInit()
	aborted, err := guard.CheckIn(cur.Previous().Address(), time.Now().Unix())
	if err != nil {
		panic(err.Error())
	}
	chain.Emit("TreasuryCheckIn", "owner", guard.Owner().String(), "vetoed", strconv.FormatBool(aborted))
}

// StartHandover opens the mandatory grace period once the primary owner goes silent.
func StartHandover(cur realm) {
	mustInit()
	if err := guard.StartHandover(cur.Previous().Address(), time.Now().Unix()); err != nil {
		panic(err.Error())
	}
	chain.Emit("TreasuryHandoverStarted", "by", cur.Previous().Address().String(), "grace_deadline", strconv.FormatInt(guard.GraceDeadline(), 10))
}

// GuardianDelay lets the designated guardian double the handover grace period once.
func GuardianDelay(cur realm) {
	mustInit()
	if err := guard.GuardianDelay(cur.Previous().Address(), time.Now().Unix()); err != nil {
		panic(err.Error())
	}
	chain.Emit("TreasuryHandoverDelayed", "guardian", cur.Previous().Address().String())
}

// ClaimAdmin finalizes succession once the grace window expires, transferring
// realm admin control to the designated successor without redeploying the realm.
func ClaimAdmin(cur realm) {
	mustInit()
	oldOwner, newOwner, err := guard.FinalizeHandover(time.Now().Unix())
	if err != nil {
		panic(err.Error())
	}
	chain.Emit("TreasuryAdminHandedOver", "from", oldOwner.String(), "to", newOwner.String())
}

// ActiveOwner returns the current realm owner address.
func ActiveOwner() string {
	if !initialized {
		return ""
	}
	return guard.Owner().String()
}

// Render displays the immortal treasury dashboard and succession controls on gnoweb.
func Render(_ string) string {
	if !initialized {
		return "# Vigil Immortal Treasury (Demo Consumer Realm)\n\n_Not initialized yet. Call `Initialize` to bind a succession-guarded owner._\n"
	}
	now := time.Now().Unix()
	st := guard.StatusAt(now)
	var b strings.Builder
	b.WriteString("# Vigil Immortal Treasury â€” Cross-Realm Admin Succession Demo\n\n")
	b.WriteString("This realm imports `p/vigil/pulse.HeartbeatOwner` so admin authority automatically transfers to a backup successor if the primary maintainer disappears.\n\n")
	b.WriteString(guard.SummaryLine(now) + "\n\n")
	b.WriteString(ufmt.Sprintf("**Announcement:** %s\n\n", announcement))
	b.WriteString(ufmt.Sprintf("**Total Funded:** %d ugnot | **Total Disbursed:** %d ugnot (%d transfers)\n\n", totalFunded, totalSpent, disburseSeq))
	b.WriteString("## Succession Controls\n\n")
	b.WriteString(ufmt.Sprintf("- [Owner Check-In](%s)\n", txlink.Call("CheckIn")))
	b.WriteString(ufmt.Sprintf("- [Start Handover Grace](%s)\n", txlink.Call("StartHandover")))
	b.WriteString(ufmt.Sprintf("- [Claim Admin After Grace](%s)\n", txlink.Call("ClaimAdmin")))
	b.WriteString("\n_Current status: `" + st.String() + "`_\n")
	return b.String()
}

func mustInit() {
	if !initialized {
		panic("treasury not initialized")
	}
}
