package tavernboard
import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"gno.land/p/g1xv08v54y58mszyhk8s9gy0lxa0k4z2wfh8wnnx/tavernquests"
)
var (
	quests   []tavernquests.Quest
	nextID   uint64
	escrowed uint64 // ugnot locked for open+claimed quests; invariant: equals the sum of their bounties
	finished map[address]uint64
)
func init() {
	finished = make(map[address]uint64)
}
func PostQuest(cur realm, title string, desc string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("tavernboard: post with a direct call (maketx call)")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if err := tavernquests.ValidatePosting(title, desc, uint64(sent)); err != nil {
		panic(err.Error())
	}
	poster := cur.Previous().Address()
	id := nextID
	nextID++
	quests = append(quests, tavernquests.Quest{
		ID:     id,
		Title:  title,
		Desc:   desc,
		Poster: poster.String(),
		Bounty: uint64(sent),
		Status: tavernquests.StatusOpen,
	})
	escrowed += uint64(sent)
	return id
}
func ClaimQuest(cur realm, id uint64) {
	caller := directCaller(cur)
	q := questAt(id)
	if q.Poster == caller.String() {
		panic("tavernboard: the poster cannot claim their own quest")
	}
	if err := q.Transition(tavernquests.StatusClaimed); err != nil {
		panic(err.Error())
	}
	q.Hunter = caller.String()
	quests[id] = *q
}
func ReleaseQuest(cur realm, id uint64) {
	caller := directCaller(cur)
	q := questAt(id)
	if q.Hunter != caller.String() {
		panic("tavernboard: only the hunter can release this quest")
	}
	if err := q.Transition(tavernquests.StatusOpen); err != nil {
		panic(err.Error())
	}
	q.Hunter = ""
	quests[id] = *q
}
func CompleteQuest(cur realm, id uint64) {
	caller := directCaller(cur)
	q := questAt(id)
	if q.Poster != caller.String() {
		panic("tavernboard: only the poster can complete this quest")
	}
	if err := q.Transition(tavernquests.StatusCompleted); err != nil {
		panic(err.Error())
	}
	hunter := address(q.Hunter)
	pay(cur, hunter, q.Bounty)
	escrowed -= q.Bounty
	finished[hunter]++
	quests[id] = *q
}
func CancelQuest(cur realm, id uint64) {
	caller := directCaller(cur)
	q := questAt(id)
	if q.Poster != caller.String() {
		panic("tavernboard: only the poster can cancel this quest")
	}
	if err := q.Transition(tavernquests.StatusCancelled); err != nil {
		panic(err.Error())
	}
	pay(cur, caller, q.Bounty)
	escrowed -= q.Bounty
	quests[id] = *q
}
func Escrowed() uint64 {
	return escrowed
}
func CompletedBy(hunter address) uint64 {
	return finished[hunter]
}
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderBoard()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "quest/"):
		return renderQuest(strings.TrimPrefix(path, "quest/"))
	}
	return "# TavernBoard\n\nUnknown page. Try the board or the leaderboard."
}
func renderBoard() string {
	var b strings.Builder
	b.WriteString("# The Tavern Board\n\n")
	b.WriteString("Quests pinned by patrons, bounties locked in escrow. " +
		"Claim one, finish it, and the Tavern pays.\n\n")
	open := 0
	for i := range quests {
		q := &quests[i]
		if q.Status != tavernquests.StatusOpen {
			continue
		}
		open++
		b.WriteString("- **#" + strconv.FormatUint(q.ID, 10) + "** " +
			tavernquests.SanitizeInline(q.Title, tavernquests.MaxTitleLen) +
			" — " + formatGNOT(q.Bounty) + " — posted by " + shortAddr(q.Poster) + "\n")
	}
	if open == 0 {
		b.WriteString("The board is empty. Pin the first quest.\n")
	}
	b.WriteString("\nEscrow held: " + formatGNOT(escrowed) +
		". See `quest/<id>` for one quest, `leaderboard` for the hunters.\n")
	return b.String()
}
func renderQuest(idStr string) string {
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil || id >= uint64(len(quests)) {
		return "# TavernBoard\n\nNo such quest."
	}
	q := &quests[id]
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatUint(q.ID, 10) + ": " +
		tavernquests.SanitizeInline(q.Title, tavernquests.MaxTitleLen) + "\n\n")
	b.WriteString(tavernquests.SanitizeInline(q.Desc, tavernquests.MaxDescLen) + "\n\n")
	b.WriteString("- Bounty: " + formatGNOT(q.Bounty) + "\n")
	b.WriteString("- Status: " + q.Status.String() + "\n")
	b.WriteString("- Poster: " + q.Poster + "\n")
	if q.Hunter != "" {
		b.WriteString("- Hunter: " + q.Hunter + "\n")
	}
	return b.String()
}
type boardRow struct {
	addr address
	done uint64
}
func rowLess(a, b boardRow) bool {
	if a.done != b.done {
		return a.done > b.done
	}
	return a.addr.String() < b.addr.String()
}
func renderLeaderboard() string {
	rows := make([]boardRow, 0, len(finished))
	for addr, n := range finished {
		rows = append(rows, boardRow{addr, n})
	}
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rowLess(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	var b strings.Builder
	b.WriteString("# Tavern Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("No hunter has finished a quest yet.\n")
		return b.String()
	}
	for i, r := range rows {
		b.WriteString(strconv.Itoa(i+1) + ". " + r.addr.String() + " — " +
			strconv.FormatUint(r.done, 10) + " quests — " +
			tavernquests.RankFor(r.done) + "\n")
	}
	return b.String()
}
func directCaller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("tavernboard: direct call (maketx call) required")
	}
	return cur.Previous().Address()
}
func questAt(id uint64) *tavernquests.Quest {
	if id >= uint64(len(quests)) {
		panic("tavernboard: no such quest")
	}
	q := quests[id]
	return &q
}
func pay(cur realm, to address, amount uint64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", int64(amount))))
}
func formatGNOT(ugnot uint64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatUint(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatUint(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatUint(whole, 10) + "." + fracStr + " GNOT"
}
func shortAddr(a string) string {
	if len(a) <= 13 {
		return a
	}
	return a[:6] + "..." + a[len(a)-4:]
}
