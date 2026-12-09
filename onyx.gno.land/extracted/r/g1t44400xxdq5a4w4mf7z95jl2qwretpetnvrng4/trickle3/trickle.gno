// Package trickle3 is a streaming payments realm. A sender locks GNOT for a
// recipient; the funds unlock block by block (with an optional cliff), the
// recipient claims what has unlocked, and the sender can cancel to take back
// whatever has not unlocked yet. The unlock math lives in the importable
// vesting package.
package trickle3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1t44400xxdq5a4w4mf7z95jl2qwretpetnvrng4/vesting"
)

const (
	denom     = "ugnot"
	realmPath = "/r/g1t44400xxdq5a4w4mf7z95jl2qwretpetnvrng4/trickle3"
	homeRows  = 20
)

// Stream is one payment stream. IDs start at 1.
type Stream struct {
	ID          int64
	Sender      address
	Recipient   address
	Sched       vesting.Schedule
	Claimed     int64 // already paid to the recipient
	Cancelled   bool
	CancelledAt int64
}

var streams []*Stream // stream ID n is streams[n-1]

// ---- helpers ----

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	return cur.Previous().Address()
}

func mustGet(id int64) *Stream {
	if id < 1 || id > int64(len(streams)) {
		panic("no such stream")
	}
	return streams[id-1]
}

// pay sends ugnot from this realm's balance. Callers update state first.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

// ---- actions ----

// CreateStream locks the ugnot sent with the call and streams it to recipient
// over durationBlocks, starting now. Nothing unlocks until cliffBlocks have
// passed. Returns the new stream ID.
func CreateStream(cur realm, recipient address, cliffBlocks, durationBlocks int64) int64 {
	sender := caller(cur)
	if !cur.Previous().IsUserCall() {
		panic("streams must be created directly by a user")
	}
	if recipient == "" {
		panic("recipient required")
	}
	if recipient == sender {
		panic("recipient must differ from sender")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("send exactly one positive amount of ugnot with this call")
	}
	sched, err := vesting.NewSchedule(sent[0].Amount, runtime.ChainHeight(), cliffBlocks, durationBlocks)
	if err != nil {
		panic(err.Error())
	}
	id := int64(len(streams)) + 1
	streams = append(streams, &Stream{ID: id, Sender: sender, Recipient: recipient, Sched: sched})
	return id
}

// Claim pays the recipient everything unlocked so far. Returns the amount paid.
func Claim(cur realm, id int64) int64 {
	who := caller(cur)
	st := mustGet(id)
	if who != st.Recipient {
		panic("only the recipient can claim")
	}
	if st.Cancelled {
		panic("stream was cancelled")
	}
	amount := st.Sched.Claimable(runtime.ChainHeight(), st.Claimed)
	if amount <= 0 {
		panic("nothing to claim yet")
	}
	st.Claimed += amount // state first, payment second
	pay(cur, st.Recipient, amount)
	return amount
}

// Cancel ends a stream. The recipient receives what has unlocked and not yet
// been claimed; the sender receives the rest. Returns the amount refunded.
func Cancel(cur realm, id int64) int64 {
	who := caller(cur)
	st := mustGet(id)
	if who != st.Sender {
		panic("only the sender can cancel")
	}
	if st.Cancelled {
		panic("already cancelled")
	}
	now := runtime.ChainHeight()
	toRecipient, toSender := st.Sched.Split(now, st.Claimed)
	if toRecipient == 0 && toSender == 0 {
		panic("nothing left to cancel")
	}
	st.Cancelled = true
	st.CancelledAt = now
	st.Claimed += toRecipient
	pay(cur, st.Recipient, toRecipient)
	pay(cur, st.Sender, toSender)
	return toSender
}

// ---- read-only API, importable by other realms ----

// Count returns how many streams exist.
func Count() int64 { return int64(len(streams)) }

// Vested returns how much of the stream has unlocked at the current height.
func Vested(id int64) int64 {
	st := mustGet(id)
	if st.Cancelled {
		return st.Claimed
	}
	return st.Sched.Vested(runtime.ChainHeight())
}

// Claimable returns what the recipient could claim right now.
func Claimable(id int64) int64 {
	st := mustGet(id)
	if st.Cancelled {
		return 0
	}
	return st.Sched.Claimable(runtime.ChainHeight(), st.Claimed)
}

// ---- gnoweb ----

func i(n int64) string { return strconv.FormatInt(n, 10) }

func status(st *Stream, height int64) string {
	switch {
	case st.Cancelled:
		return "cancelled"
	case st.Claimed >= st.Sched.Total:
		return "complete"
	case height < st.Sched.Start+st.Sched.Cliff:
		return "waiting for cliff"
	case height >= st.Sched.Start+st.Sched.Duration:
		return "fully unlocked"
	}
	return "streaming"
}

// bar draws a 10-cell text progress bar for a percentage from 0 to 100.
func bar(pct int64) string {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	n := int(pct / 10)
	return strings.Repeat("█", n) + strings.Repeat("░", 10-n)
}

func badge(s string) string {
	switch s {
	case "cancelled":
		return "🔴 Cancelled"
	case "complete":
		return "✅ Complete"
	case "fully unlocked":
		return "🟢 Fully unlocked"
	case "waiting for cliff":
		return "⏳ Waiting for cliff"
	}
	return "🟡 Streaming"
}

func explain(s string) string {
	switch s {
	case "cancelled":
		return "_This stream was cancelled. The recipient received what had unlocked and the sender was refunded the rest._"
	case "complete":
		return "_Everything has been claimed. Nothing is left in this stream._"
	case "fully unlocked":
		return "_The whole amount has unlocked. The recipient can claim whatever they have not claimed yet._"
	case "waiting for cliff":
		return "_Nothing has unlocked yet. Funds start to unlock once the cliff block is reached. Cancelling now refunds the sender in full._"
	}
	return "_The stream is unlocking every block. The recipient can claim what has unlocked, and the sender can cancel to take back the rest._"
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	f := i(frac)
	for len(f) < 6 {
		f = "0" + f
	}
	return i(whole) + "." + f
}

func Render(path string) string {
	height := runtime.ChainHeight()
	if strings.HasPrefix(path, "stream/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "stream/"), 10, 64)
		if err != nil || id < 1 || id > int64(len(streams)) {
			return "# Not found\n\nNo such stream.\n\n[Back](" + realmPath + ")\n"
		}
		return renderStream(streams[id-1], height)
	}
	out := "# Trickle\n\n**Pay over time, on-chain.** Lock GNOT for someone, and it unlocks block by block. They claim what has unlocked, and you can cancel to take back the rest.\n\n"
	var deposited int64
	var active int64
	for _, st := range streams {
		deposited += st.Sched.Total
		if !st.Cancelled && st.Claimed < st.Sched.Total {
			active++
		}
	}
	out += "Current block: **" + i(height) + "** · Streams: **" + i(int64(len(streams))) + "** · Active: **" + i(active) + "** · Total deposited: **" + gnot(deposited) + " GNOT**\n\n"

	out += "## How it works\n\n"
	out += "1. **Create:** the sender picks a recipient, a duration (in blocks) and an optional cliff, and attaches GNOT. The realm holds the funds.\n"
	out += "2. **Unlock:** nothing unlocks before the cliff. After that, funds unlock evenly every block until the stream ends.\n"
	out += "3. **Claim:** the recipient can claim whatever has unlocked, whenever they like. Only the recipient can claim.\n"
	out += "4. **Cancel:** the sender can cancel at any time. The recipient keeps what had unlocked and the sender is refunded the rest. Only the sender can cancel, and the two parts always add up to the original amount.\n\n"

	out += "## Streams\n\n"
	if len(streams) == 0 {
		out += "_No streams yet. Create the first one below._\n\n"
	} else {
		out += "| # | Status | Unlocked | Total (GNOT) | Recipient |\n|---|---|---|---|---|\n"
		shown := 0
		for n := len(streams); n >= 1 && shown < homeRows; n-- {
			st := streams[n-1]
			v := Vested(st.ID)
			pct := v * 100 / st.Sched.Total
			out += "| [" + i(st.ID) + "](" + realmPath + ":stream/" + i(st.ID) + ") | " + badge(status(st, height)) +
				" | `" + bar(pct) + "` " + i(pct) + "% | " + gnot(st.Sched.Total) + " | " + string(st.Recipient) + " |\n"
			shown++
		}
		out += "\n_Unlocked is the share of the total that the recipient may claim, not what has already been paid out. Open a stream for the details._\n\n"
	}

	out += "## Create a stream\n\n"
	out += "Send 5 GNOT (`5000000ugnot`) that unlocks over 2000 blocks, with no cliff:\n\n"
	out += "```\ngnokey maketx call -pkgpath \"gno.land" + realmPath + "\" -func CreateStream -args <recipient-address> -args 0 -args 2000 -send 5000000ugnot -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n\n"
	out += "The arguments are the recipient, the cliff in blocks, and the duration in blocks. 1 GNOT is 1,000,000 ugnot.\n\n"
	out += "---\n\nBuilt on Gno.land and deployed to the Gno.land Onyx testnet. Source: github.com/topmember-build/trickle\n"
	return out
}

func renderStream(st *Stream, height int64) string {
	v := Vested(st.ID)
	out := "# Stream #" + i(st.ID) + "\n\n"
	pct := v * 100 / st.Sched.Total
	out += "**Status:** " + badge(status(st, height)) + "\n\n"
	out += "`" + bar(pct) + "` **" + i(pct) + "%** unlocked\n\n"
	out += "- Sender: " + string(st.Sender) + "\n"
	out += "- Recipient: " + string(st.Recipient) + "\n"
	out += "- Total: " + gnot(st.Sched.Total) + " GNOT\n"
	out += "- Unlocked so far: " + gnot(v) + " GNOT\n"
	out += "- Already claimed: " + gnot(st.Claimed) + " GNOT\n"
	out += "- Claimable now: " + gnot(Claimable(st.ID)) + " GNOT\n"
	out += "- Starts at block " + i(st.Sched.Start) + ", cliff " + i(st.Sched.Cliff) + " blocks, lasts " + i(st.Sched.Duration) + " blocks (ends at block " + i(st.Sched.Start+st.Sched.Duration) + ")\n"
	out += "- Current block: " + i(height) + "\n"
	out += "- Rate: about " + gnot(st.Sched.Total/st.Sched.Duration) + " GNOT per block\n"
	out += "- Cliff ends at block " + i(st.Sched.Start+st.Sched.Cliff) + "\n"
	if st.Cancelled {
		out += "- Cancelled at block " + i(st.CancelledAt) + "\n"
	}
	out += "\n" + explain(status(st, height)) + "\n"
	out += "\n### Try it\n\n"
	out += "The recipient claims what has unlocked:\n\n```\ngnokey maketx call -pkgpath \"gno.land" + realmPath + "\" -func Claim -args " + i(st.ID) + " -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <recipient-key>\n```\n\n"
	out += "The sender cancels and gets the locked part back:\n\n```\ngnokey maketx call -pkgpath \"gno.land" + realmPath + "\" -func Cancel -args " + i(st.ID) + " -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <sender-key>\n```\n"
	out += "\n[All streams](" + realmPath + ")\n"
	return out
}
