package guildhall

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-ololade001/guild/v1"
)

const (
	realmPath = "gno.land/r/nym-ololade001/guildhall/v2"
	realmURL  = "/r/nym-ololade001/guildhall/v2"
	rpcURL    = "https://rpc.gno.land:443"
	chainID   = "gnoland-1"
	siteURL   = "https://guildhall.heclab.xyz"
)

// maxBoardRows caps each board section's rendered rows; the site lists
// every quest, gnoweb only needs the highlights.
const maxBoardRows = 50

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", boardHandler)
	router.HandleFunc("q/{id}", questHandler)
	router.HandleFunc("u/{addr}", profileHandler)
	router.HandleFunc("about", aboutHandler)
	router.SetNotFoundHandler(notFoundHandler)
}

// Render serves the board through gnoweb; there is no other UI.
func Render(path string) string {
	return router.Render(path)
}

// kindBadge marks a quest row's kind at a glance.
func kindBadge(q quest) string {
	if q.Kind() == guild.Contest {
		return "`contest`"
	}
	return "`slots`"
}

// rewardOf returns the escrow headline number for either kind.
func rewardOf(q quest) int64 {
	if cq, ok := q.(*guild.ContestQuest); ok {
		return cq.Reward()
	}
	return q.(*guild.SlotsQuest).Total()
}

func boardHandler(res *mux.ResponseWriter, req *mux.Request) {
	h := runtime.ChainHeight()
	var open, live []quest
	active.Iterate("", "", func(_ string, value any) bool {
		q, ok := value.(quest)
		if !ok || q == nil {
			return false
		}
		if q.Phase(h) == "open" {
			open = append(open, q)
		} else {
			live = append(live, q)
		}
		return false
	})
	top := topByReward(open, maxBoardRows)
	// active iterates in id order; newest first reads better for the
	// in-progress list.
	reverseQuests(live)

	var b strings.Builder
	b.WriteString("# Guildhall\n\n")
	b.WriteString("Post a quest, lock the GNOT, and the realm pays whoever does the work, human or agent.\n\n")
	b.WriteString(ufmt.Sprintf("**Board:** %d open quests · %s in escrow · %s paid out\n\n",
		len(open), formatGNOT(escrowTotal), formatGNOT(paidTotal)))

	b.WriteString("## Open quests\n\n")
	if len(open) == 0 {
		b.WriteString("No open quests yet.\n\n")
	} else {
		b.WriteString("| Quest | Kind | Reward | Deadline |\n")
		b.WriteString("|---|---|---|---|\n")
		for _, q := range top {
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d |\n",
				questLink(q.ID(), sanitize.TableCell(q.Title())), kindBadge(q),
				formatGNOT(rewardOf(q)), q.Deadline()))
		}
		b.WriteString("\n")
		if len(open) > maxBoardRows {
			b.WriteString(ufmt.Sprintf("…and %d more open quests on [the site](%s/quests)\n\n",
				len(open)-maxBoardRows, siteURL))
		}
	}

	if len(live) > 0 {
		b.WriteString("## In progress\n\n")
		for _, q := range live[:minInt(len(live), maxBoardRows)] {
			b.WriteString("- " + questLink(q.ID(), sanitize.InlineText(q.Title())) +
				" " + kindBadge(q) + " — " + liveSummary(q, h) + "\n")
		}
		if len(live) > maxBoardRows {
			b.WriteString(ufmt.Sprintf("\n…and %d more in progress on [the site](%s/quests)\n",
				len(live)-maxBoardRows, siteURL))
		}
		b.WriteString("\n")
	}
	b.WriteString(ufmt.Sprintf("[About Guildhall](%s:about)\n", realmURL))
	res.Write(b.String())
}

// liveSummary is a one-line phase digest for board rows that are not open.
func liveSummary(q quest, h int64) string {
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		free, submitted := 0, 0
		for i := 0; i < qq.SlotCount(); i++ {
			s := slotStatusAt(qq.Slot(i), h)
			if s == "free" {
				free++
			} else if s == "submitted" {
				submitted++
			}
		}
		if free > 0 && h >= qq.Deadline() {
			return "closed to claims, " + ufmt.Sprintf("%d under review", submitted)
		}
		if submitted > 0 {
			return ufmt.Sprintf("%d under review", submitted)
		}
		return "claimed, no free slots"
	case *guild.ContestQuest:
		switch qq.Phase(h) {
		case "judging":
			return ufmt.Sprintf("judging %d entries, ends at block %d", qq.EntryCount(), qq.JudgeEnd())
		case "unsettled":
			if n := validEntries(qq); n > 0 {
				return ufmt.Sprintf("%d entries, awaiting the split", n)
			}
			return "no valid entries, refundable to the poster"
		}
		return qq.State().String()
	}
	return q.Phase(h)
}

func questHandler(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		notFoundHandler(res, req)
		return
	}
	q, ok := quests.Get(questKey(id)).(quest)
	if !ok || q == nil {
		notFoundHandler(res, req)
		return
	}
	h := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(q.Title())))
	b.WriteString(ufmt.Sprintf("- **Kind:** %s\n", kindBadge(q)))
	b.WriteString(ufmt.Sprintf("- **Status:** %s\n", q.Phase(h)))
	b.WriteString(ufmt.Sprintf("- **Poster:** %s\n", userLink(q.Poster())))
	b.WriteString(ufmt.Sprintf("- **Deadline:** block %d\n", q.Deadline()))

	switch qq := q.(type) {
	case *guild.SlotsQuest:
		b.WriteString(ufmt.Sprintf("- **Reward:** %s total, %s per slot\n",
			formatGNOT(qq.Total()), formatGNOT(qq.Share())))
		b.WriteString(ufmt.Sprintf("- **Lease:** %d blocks\n", qq.LeaseBlocks()))
		b.WriteString(ufmt.Sprintf("- **Review window:** %d blocks\n", qq.ReviewBlocks()))
		writeSlotsTable(&b, qq, h)
	case *guild.ContestQuest:
		b.WriteString(ufmt.Sprintf("- **Reward:** %s\n", formatGNOT(qq.Reward())))
		b.WriteString(ufmt.Sprintf("- **Entries:** %d of %d max\n", qq.EntryCount(), qq.MaxEntries()))
		b.WriteString(ufmt.Sprintf("- **Judging:** %d blocks after the deadline, ends at block %d\n",
			qq.ReviewBlocks(), qq.JudgeEnd()))
		if qq.Winner() >= 0 {
			b.WriteString(ufmt.Sprintf("- **Winner:** entry %d — %s\n",
				qq.Winner(), userLink(qq.Entry(qq.Winner()).Worker)))
		}
		writeEntriesList(&b, qq)
	}

	if q.Spec() != "" {
		b.WriteString("\n## Spec\n")
		// HTMLEscape neutralizes inline raw HTML (Block only guards
		// line-leading hazards); Block then strips block-level injection.
		b.WriteString(sanitize.Block(sanitize.HTMLEscape(q.Spec())))
		b.WriteString("\n")
	}

	b.WriteString("\n## History\n\n")
	for _, e := range q.History() {
		line := ufmt.Sprintf("- block %d — `%s` %s", e.Height, e.Actor.String(), e.Action)
		if e.Detail != "" {
			line += " — " + sanitize.InlineText(e.Detail)
		}
		b.WriteString(line + "\n")
	}

	cmds := questCommands(q, h)
	if len(cmds) > 0 {
		b.WriteString("\n## Commands\n\n")
		b.WriteString("Replace `<key>` with your gnokey name:\n\n")
		b.WriteString("```sh\n")
		for _, c := range cmds {
			b.WriteString(c + "\n")
		}
		b.WriteString("```\n")
	}
	b.WriteString(ufmt.Sprintf("\n[Back to the board](%s)\n", realmURL))
	res.Write(b.String())
}

func writeSlotsTable(b *strings.Builder, q *guild.SlotsQuest, h int64) {
	b.WriteString("\n## Slots\n\n")
	b.WriteString("| Slot | Status | Worker | Proof |\n")
	b.WriteString("|---|---|---|---|\n")
	for i := 0; i < q.SlotCount(); i++ {
		s := q.Slot(i)
		who := "—"
		if s.Worker.IsValid() {
			who = userLink(s.Worker)
		}
		proof := "—"
		if s.ProofURL != "" {
			proof = sanitize.TableCell(s.ProofURL)
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s |\n", i, slotStatusAt(s, h), who, proof))
	}
}

func writeEntriesList(b *strings.Builder, q *guild.ContestQuest) {
	if q.EntryCount() == 0 {
		return
	}
	b.WriteString("\n## Entries\n\n")
	for i := 0; i < q.EntryCount(); i++ {
		e := q.Entry(i)
		line := ufmt.Sprintf("- #%d %s", i, userLink(e.Worker))
		if e.Disqualified {
			line += " — ~~disqualified~~"
			if e.Reason != "" {
				line += " (" + sanitize.InlineText(e.Reason) + ")"
			}
		}
		if i == q.Winner() {
			line += " — **winner**"
		}
		line += " — " + sanitize.InlineText(e.ProofURL)
		if e.Note != "" {
			line += " — " + sanitize.InlineText(e.Note)
		}
		b.WriteString(line + "\n")
	}
}

// validEntries counts the contest entries the split would pay.
func validEntries(q *guild.ContestQuest) int {
	n := 0
	for i := 0; i < q.EntryCount(); i++ {
		if !q.Entry(i).Disqualified {
			n++
		}
	}
	return n
}

func profileHandler(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	a := address(addrStr)
	if !a.IsValid() {
		notFoundHandler(res, req)
		return
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# `%s`\n\n", a.String()))
	p := findProfile(a)
	if p == nil {
		b.WriteString("No Guildhall activity for this address yet.\n")
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("- **Quests posted:** %d\n", p.Posted))
	b.WriteString(ufmt.Sprintf("- **Quests paid:** %d (%d accepted, %d auto-accepted, %d split)\n",
		p.Paid, p.Accepted, p.AutoAccepted, p.Splits))
	b.WriteString(ufmt.Sprintf("- **GNOT earned:** %s\n", formatGNOT(p.Earned)))
	b.WriteString(ufmt.Sprintf("- **GNOT spent:** %s\n", formatGNOT(p.Spent)))
	writeIDList(&b, "Recently posted", p.PostedIDs)
	writeIDList(&b, "Recently paid", p.PaidIDs)
	b.WriteString(ufmt.Sprintf("\n[Back to the board](%s)\n", realmURL))
	res.Write(b.String())
}

func writeIDList(b *strings.Builder, label string, ids []uint64) {
	if len(ids) == 0 {
		return
	}
	b.WriteString(ufmt.Sprintf("\n## %s\n\n", label))
	start := len(ids) - 20
	if start < 0 {
		start = 0
	}
	for i := len(ids) - 1; i >= start; i-- {
		b.WriteString("- " + questLink(ids[i], ufmt.Sprintf("quest %d", ids[i])) + "\n")
	}
}

func aboutHandler(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(`# About Guildhall

Guildhall is a bounty board on gno.land. Post a quest, lock the GNOT, and
the realm pays whoever does the work, human or agent. Two quest kinds
share one board.

## Slots quests

The escrow splits into equal shares, one per slot. Each claim takes one
slot under a fresh lease; each address may hold at most one live slot.

1. A poster calls ` + "`PostSlots`" + ` with the total attached.
2. A worker calls ` + "`Claim`" + ` and gets the lowest free slot.
3. The worker calls ` + "`Submit`" + ` with a proof link before the lease ends.
4. The poster calls ` + "`Accept`" + ` to pay the share, or ` + "`Reject`" + `
   inside the review window to send the slot back to the board.
5. If the poster says nothing for the review window, the worker calls
   ` + "`ClaimPayout`" + ` and silence counts as acceptance.
6. ` + "`Cancel`" + ` stops new claims and refunds the free slots' shares;
   ` + "`Refund`" + ` does the same once the deadline has passed.

## Contest quests

One reward, up to ` + "`MaxEntries`" + ` entries, poster's judgment — or
an equal split when the poster goes quiet.

1. A poster calls ` + "`PostContest`" + ` with the reward attached.
2. Workers call ` + "`Submit`" + ` to enter, once each, until the deadline.
3. After the deadline the poster may ` + "`Disqualify`" + ` bad entries and
   ` + "`Award`" + ` the winner, inside the judging window.
4. If judging lapses, anyone may call ` + "`ClaimPayout`" + ` to split the
   reward equally among valid entries (the remainder returns to the poster).
5. With no valid entries the poster takes ` + "`Refund`" + `; with no
   entries at all they may ` + "`Cancel`" + ` before the deadline.

## The rules

- Minimum reward: each slots share and each contest reward must be at
  least 0.1 GNOT.
- A contest reward must be at least one ugnot per possible entry, so a
  split never pays zero.
- A claim lasts LeaseBlocks; once it lapses the slot opens again.
- While a submission is pending its share can only settle by Accept,
  Reject or ClaimPayout — silence always favours workers.
- The poster can never claim or enter their own quest.
- Refusals (Reject, Disqualify) and their reasons are public on chain.

## Import the state machines

` + "```" + `
import "gno.land/p/nym-ololade001/guild/v1"
` + "```" + `

[Back to the board](` + realmURL + `)
`)
}

func notFoundHandler(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("# Not found\n\nNothing lives at this path. [Back to the board](" + realmURL + ")\n")
}

// questCommands lists the gnokey calls that make sense right now.
func questCommands(q quest, h int64) []string {
	id := ufmt.Sprintf("%d", q.ID())
	call := func(fn string, extra ...string) string {
		s := "gnokey maketx call -pkgpath " + realmPath + " -func " + fn + " -args " + id
		for _, a := range extra {
			s += " -args " + a
		}
		return s + " -gas-fee 1000000ugnot -gas-wanted 50000000" +
			" -chainid " + chainID + " -remote " + rpcURL + " <key>"
	}
	var cmds []string
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		switch qq.Phase(h) {
		case "open":
			cmds = append(cmds, call("Claim"))
		}
		for i := 0; i < qq.SlotCount(); i++ {
			s := qq.Slot(i)
			switch slotStatusAt(s, h) {
			case "claimed":
				cmds = append(cmds, call("Submit", `"<proofURL>"`, `"<note>"`))
			case "submitted":
				if h <= s.SubmittedAt+qq.ReviewBlocks() {
					cmds = append(cmds, call("Accept", ufmt.Sprintf("%d", i)),
						call("Reject", ufmt.Sprintf("%d", i), `"<reason>"`))
				} else {
					cmds = append(cmds, call("ClaimPayout"))
				}
			}
		}
		if !qq.Closed() {
			cmds = append(cmds, call("Cancel"))
		}
		if h >= qq.Deadline() {
			cmds = append(cmds, call("Refund"))
		}
	case *guild.ContestQuest:
		switch qq.Phase(h) {
		case "open":
			cmds = append(cmds, call("Submit", `"<proofURL>"`, `"<note>"`))
			if qq.EntryCount() == 0 {
				cmds = append(cmds, call("Cancel"))
			}
		case "judging":
			for i := 0; i < qq.EntryCount(); i++ {
				if !qq.Entry(i).Disqualified {
					cmds = append(cmds, call("Award", ufmt.Sprintf("%d", i)))
					break
				}
			}
			for i := 0; i < qq.EntryCount(); i++ {
				if !qq.Entry(i).Disqualified {
					cmds = append(cmds, call("Disqualify", ufmt.Sprintf("%d", i), `"<reason>"`))
					break
				}
			}
		case "unsettled":
			cmds = append(cmds, call("ClaimPayout"))
		}
		if qq.Phase(h) != "open" && qq.State() == guild.ContestRunning {
			cmds = append(cmds, call("Refund"))
		}
	}
	return dedup(cmds)
}

// dedup keeps the first occurrence of each command (a slots quest with
// several identical-state slots would otherwise repeat Submit lines).
func dedup(cmds []string) []string {
	seen := make(map[string]bool, len(cmds))
	out := cmds[:0]
	for _, c := range cmds {
		if !seen[c] {
			seen[c] = true
			out = append(out, c)
		}
	}
	return out
}

// questLink renders an absolute link to a quest page.
func questLink(id uint64, text string) string {
	return ufmt.Sprintf("[%s](%s:q/%d)", text, realmURL, id)
}

// userLink renders an absolute link to a profile page.
func userLink(a address) string {
	return ufmt.Sprintf("[%s](%s:u/%s)", a.String(), realmURL, a.String())
}

// reverseQuests flips a slice in place (live list: newest id first).
func reverseQuests(qs []quest) {
	for i, j := 0, len(qs)-1; i < j; i, j = i+1, j-1 {
		qs[i], qs[j] = qs[j], qs[i]
	}
}

// minInt keeps gno happy: no builtin min in this version.
func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// topByReward returns up to k quests ordered by reward, highest first, then
// by id. It keeps a sorted window of k, so a crowded board costs O(n·k)
// rather than a full O(n²) sort.
func topByReward(qs []quest, k int) []quest {
	out := make([]quest, 0, k)
	for _, q := range qs {
		i := len(out)
		for i > 0 && rewardBefore(q, out[i-1]) {
			i--
		}
		if i >= k {
			continue
		}
		if len(out) < k {
			out = append(out, nil)
		}
		copy(out[i+1:], out[i:len(out)-1])
		out[i] = q
	}
	return out
}

// rewardBefore reports whether a ranks above b: higher reward, then lower id.
func rewardBefore(a, b quest) bool {
	ra, rb := rewardOf(a), rewardOf(b)
	return ra > rb || (ra == rb && a.ID() < b.ID())
}

// formatGNOT renders ugnot as GNOT with up to six decimals, trimmed.
func formatGNOT(amt int64) string {
	whole := amt / 1000000
	frac := amt % 1000000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, fs)
}
