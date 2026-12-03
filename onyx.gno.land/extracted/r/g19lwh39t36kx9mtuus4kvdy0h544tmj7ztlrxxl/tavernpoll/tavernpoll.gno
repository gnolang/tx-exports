package tavernpoll

import (
	"strconv"
	"strings"
)

type Poll struct {
	ID      uint64
	Title   string
	Options []string
	Tallies []int
	Creator address
	Closed  bool
	Votes   map[address]int
}

var polls []*Poll

func findPoll(id uint64) *Poll {
	for _, p := range polls {
		if p.ID == id {
			return p
		}
	}
	return nil
}

func CreatePoll(cur realm, title string, optionsCSV string) string {
	title = strings.TrimSpace(title)
	if title == "" {
		panic("title must not be empty")
	}

	raw := strings.Split(optionsCSV, ",")
	options := make([]string, 0, len(raw))
	for _, r := range raw {
		opt := strings.TrimSpace(r)
		if opt != "" {
			options = append(options, opt)
		}
	}
	if len(options) < 2 || len(options) > 6 {
		panic("poll requires 2 to 6 non-empty options")
	}

	id := uint64(len(polls))
	p := &Poll{
		ID:      id,
		Title:   title,
		Options: options,
		Tallies: make([]int, len(options)),
		Creator: cur.Previous().Address(),
		Closed:  false,
		Votes:   make(map[address]int),
	}
	polls = append(polls, p)

	return "Poll created with ID " + strconv.Itoa(int(id))
}

func Vote(cur realm, pollID uint64, optionIndex int) {
	p := findPoll(pollID)
	if p == nil {
		panic("poll not found")
	}
	if p.Closed {
		panic("poll is closed")
	}
	if optionIndex < 0 || optionIndex >= len(p.Options) {
		panic("option index out of range")
	}

	voter := cur.Previous().Address()
	old, exists := p.Votes[voter]
	if exists {
		if old == optionIndex {
			return
		}
		if old >= 0 && old < len(p.Tallies) {
			p.Tallies[old]--
		}
	}

	p.Tallies[optionIndex]++
	p.Votes[voter] = optionIndex
}

func ClosePoll(cur realm, pollID uint64) {
	p := findPoll(pollID)
	if p == nil {
		panic("poll not found")
	}
	if p.Creator != cur.Previous().Address() {
		panic("only the poll creator may close it")
	}
	if p.Closed {
		panic("poll is already closed")
	}
	p.Closed = true
}

func PollCount() int {
	return len(polls)
}

func TitleOf(pollID uint64) string {
	p := findPoll(pollID)
	if p == nil {
		return ""
	}
	return p.Title
}

func OptionsOf(pollID uint64) string {
	p := findPoll(pollID)
	if p == nil {
		return ""
	}
	out := ""
	for i, opt := range p.Options {
		if i > 0 {
			out += ","
		}
		out += opt
	}
	return out
}

func TallyOf(pollID uint64, optionIndex int) int {
	p := findPoll(pollID)
	if p == nil {
		return 0
	}
	if optionIndex < 0 || optionIndex >= len(p.Tallies) {
		return 0
	}
	return p.Tallies[optionIndex]
}

func IsClosed(pollID uint64) bool {
	p := findPoll(pollID)
	if p == nil {
		return false
	}
	return p.Closed
}

func VoteOf(pollID uint64, voter address) int {
	p := findPoll(pollID)
	if p == nil {
		return -1
	}
	idx, ok := p.Votes[voter]
	if !ok {
		return -1
	}
	return idx
}

func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	if strings.HasPrefix(path, "poll/") {
		idStr := path[5:]
		if strings.HasPrefix(idStr, "-") {
			return notFound()
		}
		idInt, err := strconv.Atoi(idStr)
		if err != nil || idInt < 0 {
			return notFound()
		}
		p := findPoll(uint64(idInt))
		if p == nil {
			return notFound()
		}
		return renderPoll(p)
	}
	return notFound()
}

func notFound() string {
	return "# Not Found\n\nNo such poll.\n"
}

func renderIndex() string {
	s := "# TavernPoll\n\n"
	s += "A simple on-chain polling booth. Create a poll, vote once (and change your vote), and watch the tallies.\n\n"
	if len(polls) == 0 {
		s += "No polls yet.\n"
		return s
	}
	for _, p := range polls {
		total := 0
		for _, t := range p.Tallies {
			total += t
		}
		status := "Open"
		if p.Closed {
			status = "Closed"
		}
		s += "- [" + p.Title + "](poll/" + strconv.Itoa(int(p.ID)) + ") — " + strconv.Itoa(total) + " votes, " + status + "\n"
	}
	return s
}

func renderPoll(p *Poll) string {
	s := "# " + p.Title + "\n\n"
	if p.Closed {
		s += "**Status:** Closed\n\n"
	} else {
		s += "**Status:** Open\n\n"
	}
	s += "**Creator:** `" + string(p.Creator) + "`\n\n"

	total := 0
	for _, t := range p.Tallies {
		total += t
	}

	for i, opt := range p.Options {
		tally := p.Tallies[i]
		pct := 0
		blocks := 0
		if total > 0 {
			pct = (tally * 100) / total
			blocks = (tally * 20) / total
		}
		s += "- " + opt + " — " + strconv.Itoa(tally) + " votes (" + strconv.Itoa(pct) + "%) " + repeatBlock(blocks) + "\n"
	}

	s += "\nTotal votes: " + strconv.Itoa(total) + "\n"
	return s
}

func repeatBlock(n int) string {
	s := ""
	for i := 0; i < n; i++ {
		s += "█"
	}
	return s
}
