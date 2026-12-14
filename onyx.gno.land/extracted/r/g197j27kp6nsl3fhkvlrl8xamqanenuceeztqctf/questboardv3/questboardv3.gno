// Package questboardv3 implements QuestBoard: an on-chain quest/bounty
// board with real GNOT escrow for the Gnome Tavern hackathon
// (DoraHacks x Gno.land, closes 18 Dec 2026 01:00 UTC).
//
// Flow: a poster locks GNOT in the realm when posting a quest
// (gnokey maketx call -send <amount>ugnot), a hunter claims it and
// submits a proof hash/link, and the poster approves — the escrowed
// GNOT is paid to the hunter by the realm itself. Cancelling an open
// quest refunds the poster. Approvals build hunter reputation on-chain.
//
// Safety: PostQuest only accepts direct user calls (maketx call), so
// unsafe.OriginSend() always describes coins that really landed in
// this realm; an intermediate realm cannot fake a deposit and drain
// escrow. Inputs are length-bounded and markdown-escaped in Render.
//
// Views (gnoweb Render paths):
//
//	""            board: stats, escrow locked, quests, leaderboard, events
//	"open" etc.   quests filtered by status
//	"leaderboard" hunters ranked by approvals, then GNOT earned
//	"events"      full on-chain event log, newest first
//	"hunter/<g1>" one hunter's reputation, earnings and quest history
package questboardv3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	maxTitleLen   = 80
	maxDetailsLen = 500
	maxProofLen   = 280
	maxQuests     = 500
)

type Quest struct {
	ID      int
	Poster  address
	Title   string
	Details string
	Reward  int64 // ugnot locked in escrow by the poster
	Hunter  address
	Proof   string
	Status  string // open, claimed, submitted, approved, cancelled
}

type Event struct {
	Seq     int
	Kind    string
	QuestID int
	Actor   address
}

var (
	quests []Quest
	events []Event
	nextID int
	rep    = map[address]int{}
	earned = map[address]int64{}
	posted = map[address]int{}
)

func caller(cur realm) address { return cur.Previous().Address() }

func logEvent(kind string, questID int, actor address) {
	events = append(events, Event{Seq: len(events) + 1, Kind: kind, QuestID: questID, Actor: actor})
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// PostQuest creates a quest and locks the GNOT sent with the call in escrow.
func PostQuest(cur realm, title string, details string) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	title = strings.TrimSpace(title)
	if title == "" {
		panic("title required")
	}
	if len(title) > maxTitleLen {
		panic("title too long (max 80 chars)")
	}
	if len(details) > maxDetailsLen {
		panic("details too long (max 500 chars)")
	}
	if len(quests) >= maxQuests {
		panic("quest board full")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("send exactly one positive ugnot amount as escrow, e.g. -send 1000000ugnot")
	}
	nextID++
	q := Quest{ID: nextID, Poster: caller(cur), Title: title, Details: details, Reward: sent[0].Amount, Status: "open"}
	quests = append(quests, q)
	posted[q.Poster]++
	logEvent("posted", q.ID, q.Poster)
	return q.ID
}

func find(id int) *Quest {
	for i := range quests {
		if quests[i].ID == id {
			return &quests[i]
		}
	}
	panic("quest not found")
}

// GetQuest returns a one-line summary of a quest.
func GetQuest(id int) string {
	q := find(id)
	return "#" + strconv.Itoa(q.ID) + " " + q.Title + " — " + q.Status + ", escrow " + strconv.FormatInt(q.Reward, 10) + " ugnot, poster " + string(q.Poster)
}

// ClaimQuest assigns an open quest to the caller.
func ClaimQuest(cur realm, id int) {
	q := find(id)
	if q.Status != "open" {
		panic("quest not open")
	}
	if caller(cur) == q.Poster {
		panic("poster cannot claim own quest")
	}
	q.Hunter = caller(cur)
	q.Status = "claimed"
	logEvent("claimed", q.ID, q.Hunter)
}

// AbandonQuest returns a claimed quest to the board (hunter only).
func AbandonQuest(cur realm, id int) {
	q := find(id)
	if q.Status != "claimed" {
		panic("quest not claimed")
	}
	if caller(cur) != q.Hunter {
		panic("only hunter can abandon")
	}
	q.Hunter = ""
	q.Proof = ""
	q.Status = "open"
	logEvent("abandoned", q.ID, caller(cur))
}

// SubmitProof records a proof hash or link for a claimed quest.
func SubmitProof(cur realm, id int, proof string) {
	q := find(id)
	if q.Status != "claimed" {
		panic("quest not claimed")
	}
	if caller(cur) != q.Hunter {
		panic("only hunter can submit proof")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" {
		panic("proof required")
	}
	if len(proof) > maxProofLen {
		panic("proof too long (max 280 chars)")
	}
	q.Proof = proof
	q.Status = "submitted"
	logEvent("submitted", q.ID, q.Hunter)
}

// ApproveQuest pays the escrowed GNOT to the hunter and credits reputation.
func ApproveQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can approve")
	}
	if q.Status != "submitted" {
		panic("quest not submitted")
	}
	q.Status = "approved"
	rep[q.Hunter]++
	earned[q.Hunter] += q.Reward
	logEvent("approved", q.ID, q.Poster)
	pay(cur, q.Hunter, q.Reward)
}

// RejectQuest sends a submitted quest back to claimed for another attempt.
func RejectQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can reject")
	}
	if q.Status != "submitted" {
		panic("quest not submitted")
	}
	q.Proof = ""
	q.Status = "claimed"
	logEvent("rejected", q.ID, q.Poster)
}

// CancelQuest cancels an open quest and refunds the escrow (poster only).
func CancelQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can cancel")
	}
	if q.Status != "open" {
		panic("only open quests can be cancelled")
	}
	q.Status = "cancelled"
	logEvent("cancelled", q.ID, q.Poster)
	pay(cur, q.Poster, q.Reward)
}

func rankedHunters() []address {
	var hs []address
	for h := range rep {
		hs = append(hs, h)
	}
	for i := 0; i < len(hs); i++ {
		for j := i + 1; j < len(hs); j++ {
			a, c := hs[i], hs[j]
			swap := rep[c] > rep[a] || (rep[c] == rep[a] && earned[c] > earned[a]) || (rep[c] == rep[a] && earned[c] == earned[a] && string(c) < string(a))
			if swap {
				hs[i], hs[j] = c, a
			}
		}
	}
	return hs
}

func statusCounts() (open, active, approved int, locked, paidOut int64) {
	for _, q := range quests {
		switch q.Status {
		case "open":
			open++
			locked += q.Reward
		case "claimed", "submitted":
			active++
			locked += q.Reward
		case "approved":
			approved++
			paidOut += q.Reward
		}
	}
	return
}

func esc(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_", "[", "\\[", "]", "\\]", "<", "\\<", ">", "\\>", "#", "\\#", "\n", " ", "\r", " ")
	return r.Replace(s)
}

func writeQuest(b *strings.Builder, q Quest) {
	b.WriteString("- **#" + strconv.Itoa(q.ID) + " " + esc(q.Title) + "** — " + q.Status + ", escrow " + strconv.FormatInt(q.Reward, 10) + " ugnot, poster `" + string(q.Poster) + "`")
	if string(q.Hunter) != "" {
		b.WriteString(", hunter `" + string(q.Hunter) + "`")
	}
	b.WriteString("\n")
	if q.Details != "" {
		b.WriteString("  " + esc(q.Details) + "\n")
	}
	if q.Proof != "" {
		b.WriteString("  Proof: " + esc(q.Proof) + "\n")
	}
}

func writeLeaderboard(b *strings.Builder) {
	b.WriteString("## Hunter leaderboard\n\n")
	hs := rankedHunters()
	if len(hs) == 0 {
		b.WriteString("No approved quests yet.\n")
		return
	}
	for i, h := range hs {
		b.WriteString(strconv.Itoa(i+1) + ". `" + string(h) + "` — " + strconv.Itoa(rep[h]) + " approved, " + strconv.FormatInt(earned[h], 10) + " ugnot earned\n")
	}
}

func writeEvents(b *strings.Builder, limit int) {
	b.WriteString("## Activity log\n\n")
	if len(events) == 0 {
		b.WriteString("No activity yet.\n")
		return
	}
	shown := 0
	for i := len(events) - 1; i >= 0 && (limit <= 0 || shown < limit); i-- {
		e := events[i]
		b.WriteString("- #" + strconv.Itoa(e.Seq) + " quest " + strconv.Itoa(e.QuestID) + " " + e.Kind + " by `" + string(e.Actor) + "`\n")
		shown++
	}
}

var validStatus = map[string]bool{"open": true, "claimed": true, "submitted": true, "approved": true, "cancelled": true}

// Render is the gnoweb page router. See package doc for paths.
func Render(path string) string {
	path = strings.Trim(path, "/")
	var b strings.Builder
	b.WriteString("# QuestBoard\n\nOn-chain quest board with real GNOT escrow on Gno.land. Post a quest and lock GNOT, a hunter claims it and submits proof, approval pays the hunter from escrow. Cancelling an open quest refunds the poster.\n\n")
	if path == "leaderboard" {
		writeLeaderboard(&b)
		return b.String()
	}
	if path == "events" {
		writeEvents(&b, 0)
		return b.String()
	}
	if strings.HasPrefix(path, "hunter/") {
		h := address(strings.TrimPrefix(path, "hunter/"))
		b.WriteString("## Hunter `" + string(h) + "`\n\n")
		b.WriteString("- Approved: " + strconv.Itoa(rep[h]) + "\n")
		b.WriteString("- GNOT earned: " + strconv.FormatInt(earned[h], 10) + " ugnot\n")
		b.WriteString("- Quests posted: " + strconv.Itoa(posted[h]) + "\n\n### Quest history\n\n")
		found := false
		for _, q := range quests {
			if q.Hunter == h || q.Poster == h {
				writeQuest(&b, q)
				found = true
			}
		}
		if !found {
			b.WriteString("No quests yet for this address.\n")
		}
		return b.String()
	}
	if validStatus[path] {
		b.WriteString("## Quests — " + path + "\n\n")
		found := false
		for _, q := range quests {
			if q.Status == path {
				writeQuest(&b, q)
				found = true
			}
		}
		if !found {
			b.WriteString("No " + path + " quests.\n")
		}
		return b.String()
	}
	open, active, approved, locked, paidOut := statusCounts()
	b.WriteString("**Stats:** " + strconv.Itoa(len(quests)) + " quests · " + strconv.Itoa(open) + " open · " + strconv.Itoa(active) + " in progress · " + strconv.Itoa(approved) + " approved · " + strconv.FormatInt(locked, 10) + " ugnot locked in escrow · " + strconv.FormatInt(paidOut, 10) + " ugnot paid out\n\n")
	b.WriteString("Views: `open` · `claimed` · `submitted` · `approved` · `leaderboard` · `events` · `hunter/<address>`\n\n## Quests\n\n")
	if len(quests) == 0 {
		b.WriteString("No quests yet. Post the first one with `PostQuest` and `-send <amount>ugnot`.\n")
	}
	for _, q := range quests {
		writeQuest(&b, q)
	}
	b.WriteString("\n")
	writeLeaderboard(&b)
	b.WriteString("\n")
	writeEvents(&b, 10)
	return b.String()
}
