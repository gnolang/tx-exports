package michihack

import (
	"chain"
	"sort"
	"strconv"
	"strings"
	"time"

	kit "gno.land/p/g1xf9eym8hxl2rqaypj2chysyq0d362ayvxs087v/michikit/v1"
)

// Judge records one cat's vote in the ballot that is open.
//
// picks holds the ids of the assigned projects the judge votes for, in any
// order ("4,17,9"): as many as there are seats to fill, three at most. So a
// group round takes three, each worth one point, and the final takes one: the
// champion. GetHack tells the seats.
//
// marks is the judge's notebook: a number from 0 to 63 per assigned project,
// in the order GetAssignment returns them, adding 1 if the video explains the
// problem, 2 if it shows the project working, 4 if it explains how it's made,
// 8 if the idea is new, 16 if the judge would use it and 32 if it is easy to
// follow. Authors see them; they don't change the score.
//
// notes is empty or has one line per project, which may be empty too.
// Runoffs take neither marks nor notes.
func Judge(cur realm, catID int, picks, marks, notes string) {
	mustUser(cur.Previous().IsUserCall())
	c := mustOwnCat(cur.Previous().Address(), catID)
	h := mustHack(c.hackID)
	now := time.Now().Unix()
	if h.status != judging || now < h.roundStart || now >= h.roundEnd {
		panic("there is no open round")
	}
	if c.voted == h.ballot {
		panic("this cat already voted in this round")
	}
	assigned := h.assignment(c)
	if len(assigned) == 0 {
		panic("tied projects don't vote in their own runoff")
	}
	chosen := parsePicks(picks, h.picks(len(assigned)), assigned)

	if h.tie > 0 {
		if marks != "" || notes != "" {
			panic("runoffs don't take feedback")
		}
	} else {
		b := &ballot{projects: string(packIDs(assigned)), marks: parseMarks(marks, len(assigned)), text: notes}
		if notes != "" {
			lines := strings.Split(notes, "\n")
			if len(lines) != len(assigned) {
				panic("write one line for each of your " + strconv.Itoa(len(assigned)) + " projects, even if it's empty")
			}
			for _, line := range lines {
				if line != "" {
					mustText("feedback", line, minNote, maxNote)
				}
			}
		}
		h.notes.Set(ballotKey(h.round, c.seat), b)
	}

	for _, id := range assigned {
		h.project(id).seen++
	}
	for _, id := range chosen {
		h.project(id).points++
	}

	c.voted = h.ballot
	h.ballots++
	// Runoffs come without notice, so missing one never costs the deposit.
	if h.tie == 0 && c.judged == h.round-1 {
		c.judged++
		h.complete++
	}
	chain.Emit("Judged", "hack", strconv.Itoa(h.id), "round", strconv.Itoa(h.round), "cat", strconv.Itoa(c.id))
}

// Advance moves a hackathon on when a stage reaches its closing time. Anyone
// can call it, so nothing depends on the organizer. It must be a direct call:
// see newRng.
func Advance(cur realm, hackID int) {
	mustUser(cur.Previous().IsUserCall())
	h := mustHack(hackID)
	now := time.Now().Unix()

	switch h.status {
	case building:
		if now < h.buildEnds {
			panic("projects can still be submitted")
		}
		n := h.projects.Size()
		if n < minProjects {
			h.status = refunding
			break
		}
		ids := make([]int, n)
		for i := range ids {
			ids[i] = i
		}
		h.status = judging
		h.startRound(ids)

	case judging:
		if now < h.roundEnd {
			panic("this round is still open")
		}
		h.closeBallot()

	default:
		panic("this hackathon is over")
	}
	chain.Emit("Advanced", "hack", strconv.Itoa(h.id), "status", h.status.String(),
		"round", strconv.Itoa(h.round), "runoff", strconv.Itoa(h.tie))
}

// startRound begins a group round or the final in its own slot of the calendar.
// If the previous one ended early, judges can already see their projects but
// voting waits for the published hour.
func (h *hack) startRound(ids []int) {
	h.round++
	h.tie = 0
	h.complete = 0
	h.safe = nil
	h.final = len(ids) <= finalists
	h.seats = 1
	if h.final {
		h.finalists = packIDs(ids)
	} else if h.seats = len(ids) / 10; h.seats < finalists {
		h.seats = finalists
	}
	h.openBallot(ids, h.slotStart(), h.slotStart()+h.slot/2)
}

func (h *hack) slotStart() int64 { return h.buildEnds + h.delay + int64(h.round-1)*h.slot }

// startRunoff repeats the vote among tied projects only, with less and less
// time, inside the same slot.
func (h *hack) startRunoff(ids []int) {
	h.tie++
	from := h.slotStart() + h.slot - h.slot>>uint(h.tie)
	to := h.slotStart() + h.slot
	if h.tie < maxRunoffs {
		to = from + h.slot>>uint(h.tie+1)
	}
	h.openBallot(ids, from, to)
}

// openBallot sets the vote for its published hours. A small delay in calling
// Advance comes out of the voting time. After a bigger one, more than a quarter
// of it, people are no longer waiting: the vote keeps its full length and opens
// after as much notice, and the rest of the calendar moves with it.
func (h *hack) openBallot(ids []int, from, to int64) {
	length := to - from
	if now := time.Now().Unix(); now > from+length/4 {
		h.delay += now + length - from
		from = now + length
		to = from + length
	} else if now > from {
		from = now
	}
	h.roundStart, h.roundEnd = from, to
	h.ballot++
	h.ballots = 0
	h.alive = packIDs(ids)
	if len(ids) > finalists {
		h.draw = kit.NewDraw(len(ids), newRng(pad(h.id)+"|"+strconv.Itoa(h.ballot)).next)
	}
}

// picks is how many projects a judge votes for in the open ballot: one for
// each seat, three at most, and always fewer than the judge was given.
func (h *hack) picks(assigned int) int {
	n := picksPerBallot
	if h.seats < n {
		n = h.seats
	}
	if assigned <= n {
		n = assigned - 1
	}
	return n
}

// assignment lists the projects a cat judges now, never its own: all of them
// when ten or fewer remain, nine drawn at random otherwise. It is empty for
// the cats whose project is in a runoff.
func (h *hack) assignment(c *cat) []int {
	out := []int{}
	n := aliveCount(h.alive)
	if h.tie > 0 {
		for i := 0; i < n; i++ {
			if aliveAt(h.alive, i) == c.project {
				return out
			}
		}
	}
	if n <= finalists {
		for i := 0; i < n; i++ {
			if id := aliveAt(h.alive, i); id != c.project {
				out = append(out, id)
			}
		}
		return out
	}
	for _, pos := range h.draw.Positions(c.seat) {
		if id := aliveAt(h.alive, pos); id != c.project {
			out = append(out, id)
		}
	}
	return out
}

// closeBallot counts the votes. Projects clearly above the cut go through and
// those clearly below are out. The ones tied on the line play a runoff for the
// seats left, up to three times. The final works the same, with one seat.
func (h *hack) closeBallot() {
	if h.ballots == 0 && h.tie == 0 {
		h.status = refunding // nobody judged: nobody deserves the pot
		return
	}
	n := aliveCount(h.alive)
	rank := ranking{list: make([]*project, n), luck: newRng(pad(h.id) + "|" + strconv.Itoa(h.ballot) + "|luck").next()}
	for i := range rank.list {
		p := h.project(aliveAt(h.alive, i))
		p.score = p.points
		if n > finalists {
			p.score = rate(p.points, p.seen, h.picks(kit.Seats))
		}
		if h.tie == 0 && !h.final {
			p.prior = p.score
		}
		rank.list[i] = p
	}
	sort.Sort(rank)

	// [from, to) are the projects level with the last one that would go through
	line := rank.list[h.seats-1].score
	from, to := h.seats-1, h.seats
	for from > 0 && rank.list[from-1].score == line {
		from--
	}
	for to < n && rank.list[to].score == line {
		to++
	}
	tied := to > h.seats
	voters := h.cats.Size() - (to - from) // the tied ones can't vote
	if !tied || h.tie == maxRunoffs || h.ballots == 0 || voters == 0 {
		from, to = h.seats, h.seats // settled, if needed by the rest of the ranking
		tied = false
	}

	through := rank.ids(0, from)
	contenders := rank.ids(from, to)
	for i, p := range rank.list {
		if i >= to && !h.final {
			p.out = h.round
		}
		p.points, p.seen = 0, 0
	}

	switch {
	case tied:
		h.safe = append(h.safe, packIDs(through)...)
		h.seats -= from
		h.startRunoff(contenders)
	case h.final:
		h.finish(through[0])
	default:
		for i := 0; i < aliveCount(h.safe); i++ {
			through = append(through, aliveAt(h.safe, i))
		}
		h.startRound(through)
	}
}

// rate turns votes into a score from 0 to 1,000,000 when each project was seen
// by different judges. It is the share of the judges who saw a project that
// voted for it, so judges who don't show up never hurt it. Two imaginary
// average judges (who vote for picks of every nine projects) keep a single
// lucky vote from beating a project many judges liked.
func rate(points, seen, picks int) int {
	return (points*kit.Seats + 2*picks) * 1_000_000 / ((seen + 2) * kit.Seats)
}

// finish sets every prize.
func (h *hack) finish(champion int) {
	// Deposits of judges who missed a round join the prize.
	total := h.pot + int64(h.cats.Size()-h.complete)*h.deposit
	h.feeDue = total * h.feeBps / 10000
	n := aliveCount(h.finalists)
	each := (total - h.feeDue - total*championPct/100) / int64(n-1)
	for i := 0; i < n; i++ {
		id := aliveAt(h.finalists, i)
		c := mustCat(h.project(id).catID)
		if id == champion {
			c.prize = total - h.feeDue - each*int64(n-1) // rounding goes to the champion
			c.crown = crownOf(h.kind)
		} else {
			c.prize = each
		}
	}
	h.champion = champion
	h.status = finished
}

func ballotKey(round, seat int) string { return pad(round) + "/" + pad(seat) }

// eachNote visits the feedback about a project, reading at most scan votes from
// a key on, until fn returns true. It returns the key to go on from, or an
// empty string at the end: in a big event one query can't read every vote.
func (h *hack) eachNote(projectID int, from string, scan int, fn func(round, seat, marks int, text string) bool) string {
	next, stop := "", false
	h.notes.Iterate(from, "", func(key string, v any) bool {
		if stop || scan == 0 {
			next = key
			return true
		}
		scan--
		b := v.(*ballot)
		ids := []byte(b.projects)
		for i := 0; i < aliveCount(ids); i++ {
			if aliveAt(ids, i) == projectID {
				round, _ := strconv.Atoi(key[:7])
				seat, _ := strconv.Atoi(key[8:])
				text := ""
				if b.text != "" && b.hidden&(1<<uint(i)) == 0 {
					text = strings.Split(b.text, "\n")[i]
				}
				stop = fn(round, seat, int(b.marks[i]), text)
				break
			}
		}
		return false
	})
	return next
}

func parseMarks(s string, want int) string {
	parts := strings.Split(s, ",")
	if len(parts) != want {
		panic("mark the notebook for each of your " + strconv.Itoa(want) + " projects")
	}
	out := make([]byte, want)
	for i, part := range parts {
		n, err := strconv.Atoi(part)
		if err != nil || n < 0 || n >= 1<<criteria {
			panic("each mark must be between 0 and " + strconv.Itoa(1<<criteria-1))
		}
		out[i] = byte(n)
	}
	return string(out)
}

func parsePicks(s string, want int, assigned []int) []int {
	parts := strings.Split(s, ",")
	if len(parts) != want {
		panic("choose exactly " + strconv.Itoa(want))
	}
	out := make([]int, 0, want)
	for _, part := range parts {
		id, err := strconv.Atoi(part)
		if err != nil || !contains(assigned, id) {
			panic("you can only choose projects assigned to you")
		}
		if contains(out, id) {
			panic("choose different projects")
		}
		out = append(out, id)
	}
	return out
}

func contains(list []int, v int) bool {
	for _, x := range list {
		if x == v {
			return true
		}
	}
	return false
}

// ranking orders projects from best to worst. Only the score decides who goes
// through without a runoff. The rest settles what is still level after the
// last one: the last group round and then luck, drawn when the votes are
// counted. Submitting early gives nothing, so nobody rushes in a placeholder.
// Mix never gives two ids the same number, so the order is never in doubt.
type ranking struct {
	list []*project
	luck uint64
}

func (r ranking) Len() int      { return len(r.list) }
func (r ranking) Swap(i, j int) { r.list[i], r.list[j] = r.list[j], r.list[i] }
func (r ranking) Less(i, j int) bool {
	a, b := r.list[i], r.list[j]
	if a.score != b.score {
		return a.score > b.score
	}
	if a.prior != b.prior {
		return a.prior > b.prior
	}
	return kit.Mix(r.luck+uint64(a.id)) < kit.Mix(r.luck+uint64(b.id))
}

func (r ranking) ids(from, to int) []int {
	out := make([]int, 0, to-from)
	for _, p := range r.list[from:to] {
		out = append(out, p.id)
	}
	return out
}
