// Package hearthledger implements HearthLedger, an on-chain tavern
// reputation, daily streak, and community quest board as a native
// Gno realm.
//
// On-chain path:
//
//	gno.land/r/g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe/hearthledger
//
// Patrons check in once per UTC day to grow a streak and earn a
// tavern title, post categorized notices (QUEST, BOUNTY, RUMOR,
// NOTE) on the board, cheer useful notices, reply to them, and close
// their own quests when solved. All state lives in avl.Tree
// structures; pure logic is factored into the reusable hearthcore
// package.
//
// API (state-changing functions take `cur realm` and panic on
// invalid input, so bad transactions revert atomically):
//
//	CheckIn(cur realm) string
//	PostNotice(cur realm, category, title, body string) uint64
//	Cheer(cur realm, noticeID uint64) int
//	ReplyNotice(cur realm, noticeID uint64, text string) int
//	CloseQuest(cur realm, noticeID uint64, solverAddr string)
//	TotalCheckIns() int
//	TotalNotices() int
//	TotalCheers() int
//	NoticeExists(id uint64) bool
//	GetProfile(addr address) string
//	Render(path string) string
package hearthledger

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe/hearthcore"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/r/sys/users"
)

const (
	maxTitleBytes  = 80
	minTitleBytes  = 3
	maxBodyBytes   = 280
	maxReplyBytes  = 200
	maxNoticesDay  = 3
	maxReplies     = 20
	noticesPerPage = 10
	realmPath      = "gno.land/r/g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe/hearthledger"
)

// Profile is one patron's ledger entry.
type Profile struct {
	Addr           address
	TotalVisits    int
	CurrentStreak  int
	BestStreak     int
	LastVisitDay   int64
	PostsToday     int
	LastPostDay    int64
	CheersReceived int
	QuestsPosted   int
}

// Reply is one short answer under a notice.
type Reply struct {
	Author    address
	Text      string
	CreatedAt int64
}

// Notice is one board entry.
type Notice struct {
	ID        uint64
	Author    address
	Category  string
	Title     string
	Body      string
	CreatedAt int64
	Day       int64
	Cheers    int
	Open      bool
	ClaimedBy string
	Replies   []Reply
}

var (
	profiles      *avl.Tree // addr.String() -> *Profile
	notices       *avl.Tree // hearthcore.PadID(id) -> *Notice
	cheered       *avl.Tree // PadID(id)+":"+addr -> bool
	totalCheckIns int
	totalNotices  int
	totalCheers   int
	nextNoticeID  uint64
	router        *mux.Router
)

func init() {
	profiles = avl.NewTree()
	notices = avl.NewTree()
	cheered = avl.NewTree()
	nextNoticeID = 1

	router = mux.NewRouter()
	router.HandleFunc("", renderBoard)
	router.HandleFunc("quests", renderQuests)
	router.HandleFunc("leaderboard", renderLeaderboard)
	router.HandleFunc("u/{addr}", renderProfile)
	router.HandleFunc("post/{id}", renderPost)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# HearthLedger\n\nPage not found. [Back to the board](:)\n")
	})
}

func now() int64 { return time.Now().UTC().Unix() }

func today() int64 { return now() / 86400 }

func profileOf(addr address) *Profile {
	if v := profiles.Get(addr.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{Addr: addr}
	profiles.Set(addr.String(), p)
	return p
}

func noticeOf(id uint64) *Notice {
	if v := notices.Get(hearthcore.PadID(id)); v != nil {
		return v.(*Notice)
	}
	return nil
}

// CheckIn records the caller's daily visit, updating streak and
// title. A second check-in on the same UTC day panics.
func CheckIn(cur realm) string {
	caller := cur.Previous().Address()
	return checkInAt(caller, today())
}

func checkInAt(addr address, day int64) string {
	p := profileOf(addr)
	streak, duplicate := hearthcore.ComputeStreak(p.LastVisitDay, day, p.CurrentStreak)
	if duplicate {
		panic("already checked in today")
	}
	p.CurrentStreak = streak
	if streak > p.BestStreak {
		p.BestStreak = streak
	}
	p.LastVisitDay = day
	p.TotalVisits++
	totalCheckIns++
	chain.Emit("CheckIn", "addr", addr.String(), "streak", strconv.Itoa(streak))
	return "checked in, visit #" + strconv.Itoa(p.TotalVisits) +
		", streak " + strconv.Itoa(streak) +
		", title " + hearthcore.RankTitle(p.TotalVisits, p.BestStreak, p.CheersReceived)
}

// PostNotice adds a categorized notice to the board and returns its
// id. At most maxNoticesDay notices per address per UTC day, which
// keeps the board from being wiped by spam.
func PostNotice(cur realm, category, title, body string) uint64 {
	caller := cur.Previous().Address()
	return postNoticeAt(caller, category, title, body, now())
}

func postNoticeAt(addr address, category, title, body string, ts int64) uint64 {
	if !hearthcore.ValidCategory(category) {
		panic("invalid category")
	}
	title = hearthcore.SanitizeText(title, maxTitleBytes)
	if len(title) < minTitleBytes {
		panic("title too short")
	}
	body = hearthcore.SanitizeText(body, maxBodyBytes)

	day := ts / 86400
	p := profileOf(addr)
	if p.LastPostDay != day {
		p.LastPostDay = day
		p.PostsToday = 0
	}
	if p.PostsToday >= maxNoticesDay {
		panic("daily notice limit reached")
	}
	p.PostsToday++
	if category == "QUEST" || category == "BOUNTY" {
		p.QuestsPosted++
	}

	id := nextNoticeID
	nextNoticeID++
	notices.Set(hearthcore.PadID(id), &Notice{
		ID:        id,
		Author:    addr,
		Category:  category,
		Title:     title,
		Body:      body,
		CreatedAt: ts,
		Day:       day,
		Open:      true,
	})
	totalNotices++
	chain.Emit("PostNotice", "id", strconv.FormatUint(id, 10), "category", category, "author", addr.String())
	return id
}

// Cheer gives one cheer to a notice. Cheering your own notice or
// cheering twice panics.
func Cheer(cur realm, noticeID uint64) int {
	caller := cur.Previous().Address()
	return cheerAs(caller, noticeID)
}

func cheerAs(addr address, noticeID uint64) int {
	n := noticeOf(noticeID)
	if n == nil {
		panic("notice not found")
	}
	if n.Author == addr {
		panic("cannot cheer your own notice")
	}
	key := hearthcore.PadID(noticeID) + ":" + addr.String()
	if cheered.Has(key) {
		panic("already cheered")
	}
	cheered.Set(key, true)
	n.Cheers++
	profileOf(n.Author).CheersReceived++
	totalCheers++
	chain.Emit("Cheer", "id", strconv.FormatUint(noticeID, 10), "from", addr.String())
	return n.Cheers
}

// ReplyNotice appends a short reply to a notice and returns the
// reply count.
func ReplyNotice(cur realm, noticeID uint64, text string) int {
	caller := cur.Previous().Address()
	return replyAs(caller, noticeID, text, now())
}

func replyAs(addr address, noticeID uint64, text string, ts int64) int {
	n := noticeOf(noticeID)
	if n == nil {
		panic("notice not found")
	}
	text = hearthcore.SanitizeText(text, maxReplyBytes)
	if len(n.Replies) >= maxReplies {
		panic("reply limit reached")
	}
	n.Replies = append(n.Replies, Reply{Author: addr, Text: text, CreatedAt: ts})
	chain.Emit("ReplyNotice", "id", strconv.FormatUint(noticeID, 10), "from", addr.String())
	return len(n.Replies)
}

// CloseQuest marks a QUEST or BOUNTY notice solved. Only its author
// may close it.
func CloseQuest(cur realm, noticeID uint64, solverAddr string) {
	caller := cur.Previous().Address()
	closeQuestAs(caller, noticeID, solverAddr)
}

func closeQuestAs(addr address, noticeID uint64, solverAddr string) {
	n := noticeOf(noticeID)
	if n == nil {
		panic("notice not found")
	}
	if n.Category != "QUEST" && n.Category != "BOUNTY" {
		panic("only QUEST or BOUNTY notices can be closed")
	}
	if n.Author != addr {
		panic("unauthorized")
	}
	if !n.Open {
		panic("already closed")
	}
	n.Open = false
	n.ClaimedBy = hearthcore.SanitizeText(solverAddr, 64)
	chain.Emit("CloseQuest", "id", strconv.FormatUint(noticeID, 10), "solver", n.ClaimedBy)
}

// TotalCheckIns returns the lifetime check-in count.
func TotalCheckIns() int { return totalCheckIns }

// TotalNotices returns the lifetime notice count.
func TotalNotices() int { return totalNotices }

// TotalCheers returns the lifetime cheer count.
func TotalCheers() int { return totalCheers }

// NoticeExists reports whether a notice id is on the board.
func NoticeExists(id uint64) bool { return noticeOf(id) != nil }

// GetProfile returns a one-line summary of a patron, for other
// realms integrating with HearthLedger.
func GetProfile(addr address) string {
	v := profiles.Get(addr.String())
	if v == nil {
		return "unknown patron"
	}
	p := v.(*Profile)
	return "visits=" + strconv.Itoa(p.TotalVisits) +
		" streak=" + strconv.Itoa(p.CurrentStreak) +
		" best=" + strconv.Itoa(p.BestStreak) +
		" cheers=" + strconv.Itoa(p.CheersReceived) +
		" title=" + hearthcore.RankTitle(p.TotalVisits, p.BestStreak, p.CheersReceived)
}

// Render is the gnoweb entry point. Routes: "" (board), "quests",
// "leaderboard", "u/{addr}", "post/{id}", each with ?page=N where a
// list is shown.
func Render(path string) string {
	return router.Render(path)
}

func authorName(addr address) string {
	if u := users.ResolveAddress(addr); u != nil {
		return "@" + u.Name()
	}
	s := addr.String()
	return "[" + s[:8] + "..." + s[len(s)-6:] + "](:u/" + s + ")"
}

func nav() string {
	return "[Board](:) | [Quests](:quests) | [Leaderboard](:leaderboard) | " +
		"[Daily Check-In](" + txlink.Call("CheckIn") + ") | " +
		"[Post Notice](" + txlink.Call("PostNotice", "category", "NOTE", "title", "", "body", "") + ")\n\n"
}

func header() string {
	return "# HearthLedger\n\n" +
		"On-chain tavern reputation, daily streaks, and a community quest board.\n\n" +
		nav() +
		"Check-ins: " + strconv.Itoa(totalCheckIns) +
		" | Patrons: " + strconv.Itoa(profiles.Size()) +
		" | Notices: " + strconv.Itoa(totalNotices) +
		" | Cheers: " + strconv.Itoa(totalCheers) + "\n\n"
}

func noticeLine(n *Notice) string {
	status := "OPEN"
	if !n.Open {
		status = "CLOSED"
	}
	out := "- " + md.Bold("["+n.Category+"] "+hearthcore.EscapeForRender(n.Title)) +
		" (" + status + ") by " + authorName(n.Author) +
		", " + hearthcore.FormatUTC(n.CreatedAt) + "\n"
	out += "  " + hearthcore.EscapeForRender(n.Body) + "\n"
	out += "  Cheers: " + strconv.Itoa(n.Cheers) +
		" [+1 Cheer](" + txlink.Call("Cheer", "noticeID", strconv.FormatUint(n.ID, 10)) + ")" +
		" | [Detail and replies](:post/" + strconv.FormatUint(n.ID, 10) + ")" +
		" | Replies: " + strconv.Itoa(len(n.Replies)) + "\n"
	return out
}

// collectNotices returns notices newest first, optionally filtered.
func collectNotices(filter func(*Notice) bool) []*Notice {
	var out []*Notice
	notices.ReverseIterate("", "", func(key string, value any) bool {
		n := value.(*Notice)
		if filter == nil || filter(n) {
			out = append(out, n)
		}
		return false
	})
	return out
}

func pageOf(req *mux.Request) int {
	page, err := strconv.Atoi(req.Query.Get("page"))
	if err != nil || page < 1 {
		return 1
	}
	return page
}

func renderList(res *mux.ResponseWriter, req *mux.Request, title string, list []*Notice, route string) {
	out := header() + "## " + title + "\n\n"
	if len(list) == 0 {
		out += "Nothing here yet. Be the first to post.\n"
		res.Write(out)
		return
	}
	page := pageOf(req)
	start := (page - 1) * noticesPerPage
	if start >= len(list) {
		out += "No more notices on this page.\n"
		res.Write(out)
		return
	}
	end := start + noticesPerPage
	if end > len(list) {
		end = len(list)
	}
	for _, n := range list[start:end] {
		out += noticeLine(n)
	}
	out += "\n"
	if page > 1 {
		out += "[Previous](:" + route + "?page=" + strconv.Itoa(page-1) + ") "
	}
	if end < len(list) {
		out += "[Next](:" + route + "?page=" + strconv.Itoa(page+1) + ")"
	}
	out += "\n"
	res.Write(out)
}

func renderBoard(res *mux.ResponseWriter, req *mux.Request) {
	renderList(res, req, "Board", collectNotices(nil), "")
}

func renderQuests(res *mux.ResponseWriter, req *mux.Request) {
	renderList(res, req, "Quests and bounties", collectNotices(func(n *Notice) bool {
		return n.Category == "QUEST" || n.Category == "BOUNTY"
	}), "quests")
}

func renderLeaderboard(res *mux.ResponseWriter, req *mux.Request) {
	var patrons []*Profile
	profiles.Iterate("", "", func(key string, value any) bool {
		patrons = append(patrons, value.(*Profile))
		return false
	})
	// Insertion sort by best streak, then visits, then cheers.
	for i := 1; i < len(patrons); i++ {
		for j := i; j > 0 && patronLess(patrons[j-1], patrons[j]); j-- {
			patrons[j-1], patrons[j] = patrons[j], patrons[j-1]
		}
	}
	out := header() + "## Leaderboard\n\n"
	if len(patrons) == 0 {
		out += "No patrons yet. Check in to claim the first seat.\n"
		res.Write(out)
		return
	}
	out += "| Rank | Patron | Title | Best streak | Visits | Cheers |\n"
	out += "| --- | --- | --- | --- | --- | --- |\n"
	for i, p := range patrons {
		if i >= 25 {
			break
		}
		out += "| " + strconv.Itoa(i+1) + " | " + authorName(p.Addr) +
			" | " + hearthcore.RankTitle(p.TotalVisits, p.BestStreak, p.CheersReceived) +
			" | " + strconv.Itoa(p.BestStreak) +
			" | " + strconv.Itoa(p.TotalVisits) +
			" | " + strconv.Itoa(p.CheersReceived) + " |\n"
	}
	res.Write(out)
}

func patronLess(a, b *Profile) bool {
	if a.BestStreak != b.BestStreak {
		return a.BestStreak < b.BestStreak
	}
	if a.TotalVisits != b.TotalVisits {
		return a.TotalVisits < b.TotalVisits
	}
	return a.CheersReceived < b.CheersReceived
}

func renderProfile(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	out := header() + "## Patron\n\n"
	v := profiles.Get(addrStr)
	if v == nil {
		out += "Unknown patron `" + hearthcore.EscapeForRender(addrStr) + "`.\n"
		res.Write(out)
		return
	}
	p := v.(*Profile)
	out += authorName(p.Addr) + " — " +
		hearthcore.RankTitle(p.TotalVisits, p.BestStreak, p.CheersReceived) + "\n\n"
	out += "- Visits: " + strconv.Itoa(p.TotalVisits) + "\n"
	out += "- Current streak: " + strconv.Itoa(p.CurrentStreak) + "\n"
	out += "- Best streak: " + strconv.Itoa(p.BestStreak) + "\n"
	out += "- Cheers received: " + strconv.Itoa(p.CheersReceived) + "\n"
	out += "- Quests posted: " + strconv.Itoa(p.QuestsPosted) + "\n\n"
	out += "### Notices by this patron\n\n"
	mine := collectNotices(func(n *Notice) bool { return n.Author.String() == addrStr })
	if len(mine) == 0 {
		out += "No notices yet.\n"
	}
	for _, n := range mine {
		out += noticeLine(n)
	}
	res.Write(out)
}

func renderPost(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	out := header()
	if err != nil {
		out += "Invalid notice id.\n"
		res.Write(out)
		return
	}
	n := noticeOf(id)
	if n == nil {
		out += "Notice not found.\n"
		res.Write(out)
		return
	}
	status := "OPEN"
	if !n.Open {
		status = "CLOSED, solved by " + hearthcore.EscapeForRender(n.ClaimedBy)
	}
	out += "## [" + n.Category + "] " + hearthcore.EscapeForRender(n.Title) + "\n\n"
	out += "By " + authorName(n.Author) + ", " + hearthcore.FormatUTC(n.CreatedAt) +
		" — " + status + "\n\n"
	out += hearthcore.EscapeForRender(n.Body) + "\n\n"
	out += "Cheers: " + strconv.Itoa(n.Cheers) +
		" [+1 Cheer](" + txlink.Call("Cheer", "noticeID", strconv.FormatUint(n.ID, 10)) + ")" +
		" | [Reply](" + txlink.Call("ReplyNotice", "noticeID", strconv.FormatUint(n.ID, 10), "text", "") + ")\n\n"
	out += "### Replies\n\n"
	if len(n.Replies) == 0 {
		out += "No replies yet.\n"
	}
	for _, r := range n.Replies {
		out += "- " + authorName(r.Author) + ", " + hearthcore.FormatUTC(r.CreatedAt) +
			": " + hearthcore.EscapeForRender(r.Text) + "\n"
	}
	if !strings.Contains(out, "Board") {
		out += "\n[Back to the board](:)\n"
	}
	res.Write(out)
}
