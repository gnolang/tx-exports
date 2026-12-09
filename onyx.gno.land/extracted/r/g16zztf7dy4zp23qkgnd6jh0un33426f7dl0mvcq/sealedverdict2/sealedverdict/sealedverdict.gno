package sealedverdict

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

type vote struct {
	voter      string
	commitment string
	choice     string
	revealed   bool
}

type proposal struct {
	id             int
	title          string
	description    string
	options        []string
	commitDeadline int64
	revealDeadline int64
	creator        string
	votes          []*vote
}

var proposals []*proposal

func HashVote(choice string, salt string, voter string) string {
	sum := sha256.Sum256([]byte(choice + "|" + salt + "|" + voter))
	return hex.EncodeToString(sum[:])
}

func CreateProposal(cur realm, title string, description string, optionsCSV string, commitDeadline int64, revealDeadline int64) int {
	title = strings.TrimSpace(title)
	if title == "" {
		panic("title is required")
	}
	parts := strings.Split(optionsCSV, ",")
	if len(parts) < 2 || len(parts) > 5 {
		panic("proposal needs 2 to 5 options")
	}
	options := []string{}
	for _, part := range parts {
		option := strings.TrimSpace(part)
		if option == "" {
			panic("options must not be empty")
		}
		for _, existing := range options {
			if existing == option {
				panic("options must be unique")
			}
		}
		options = append(options, option)
	}
	if commitDeadline <= runtime.ChainHeight() {
		panic("commit deadline must be in the future")
	}
	if revealDeadline <= commitDeadline {
		panic("reveal deadline must be after commit deadline")
	}
	p := &proposal{id: len(proposals) + 1, title: title, description: strings.TrimSpace(description), options: options, commitDeadline: commitDeadline, revealDeadline: revealDeadline, creator: string(cur.Previous().Address())}
	proposals = append(proposals, p)
	return p.id
}

func getProposal(id int) *proposal {
	if id < 1 || id > len(proposals) {
		panic("proposal not found")
	}
	return proposals[id-1]
}

func phaseOf(p *proposal) string {
	height := runtime.ChainHeight()
	if height <= p.commitDeadline {
		return "commit"
	}
	if height <= p.revealDeadline {
		return "reveal"
	}
	return "finished"
}

func CommitVote(cur realm, proposalID int, commitment string) {
	p := getProposal(proposalID)
	if phaseOf(p) != "commit" {
		panic("commit phase is closed")
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	decoded, err := hex.DecodeString(commitment)
	if err != nil || len(decoded) != 32 {
		panic("commitment must be a 64 character hex sha256 hash")
	}
	voter := string(cur.Previous().Address())
	for _, v := range p.votes {
		if v.voter == voter {
			panic("already committed")
		}
	}
	p.votes = append(p.votes, &vote{voter: voter, commitment: commitment})
}

func RevealVote(cur realm, proposalID int, choice string, salt string) {
	p := getProposal(proposalID)
	if phaseOf(p) != "reveal" {
		panic("reveal phase is not open")
	}
	valid := false
	for _, option := range p.options {
		if option == choice {
			valid = true
		}
	}
	if !valid {
		panic("invalid choice")
	}
	voter := string(cur.Previous().Address())
	for _, v := range p.votes {
		if v.voter == voter {
			if v.revealed {
				panic("already revealed")
			}
			if HashVote(choice, salt, voter) != v.commitment {
				panic("reveal does not match commitment")
			}
			v.choice = choice
			v.revealed = true
			return
		}
	}
	panic("no commitment found for voter")
}

func tally(p *proposal, option string) int {
	count := 0
	for _, v := range p.votes {
		if v.revealed && v.choice == option {
			count++
		}
	}
	return count
}

func winnerText(p *proposal) string {
	if phaseOf(p) != "finished" {
		return "not decided yet"
	}
	best := 0
	winner := ""
	tie := false
	for _, option := range p.options {
		count := tally(p, option)
		if count > best {
			best = count
			winner = option
			tie = false
		} else if count == best && count > 0 {
			tie = true
		}
	}
	if best == 0 {
		return "no revealed votes"
	}
	if tie {
		return "tie"
	}
	return winner
}

func renderProposal(p *proposal) string {
	out := "## Proposal " + strconv.Itoa(p.id) + ": " + p.title + "\n\n"
	if p.description != "" {
		out += p.description + "\n\n"
	}
	out += "- Phase: " + phaseOf(p) + "\n"
	out += "- Current block height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n"
	out += "- Commit deadline block: " + strconv.FormatInt(p.commitDeadline, 10) + "\n"
	out += "- Reveal deadline block: " + strconv.FormatInt(p.revealDeadline, 10) + "\n"
	out += "- Creator: " + p.creator + "\n"
	out += "- Commitments: " + strconv.Itoa(len(p.votes)) + "\n\n"
	out += "### Revealed votes\n\n"
	for _, option := range p.options {
		out += "- " + option + ": " + strconv.Itoa(tally(p, option)) + "\n"
	}
	out += "\nWinner: " + winnerText(p) + "\n"
	if phaseOf(p) == "finished" {
		out += "\n### Unrevealed votes\n\n"
		sealed := 0
		for _, v := range p.votes {
			if !v.revealed {
				sealed++
				out += "- " + v.voter + " (sealed, not counted)\n"
			}
		}
		if sealed == 0 {
			out += "None.\n"
		}
	}
	return out
}

func Render(path string) string {
	if path == "" {
		out := "# Sealed Verdict\n\nCommit a sealed vote, reveal it later, and let the chain count only what was opened.\n\n"
		if len(proposals) == 0 {
			return out + "No proposals yet.\n"
		}
		for _, p := range proposals {
			out += renderProposal(p) + "\n"
		}
		return out
	}
	if strings.HasPrefix(path, "proposal/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "proposal/"))
		if err != nil {
			return "# Sealed Verdict\n\nProposal not found.\n"
		}
		if id < 1 || id > len(proposals) {
			return "# Sealed Verdict\n\nProposal not found.\n"
		}
		return "# Sealed Verdict\n\n" + renderProposal(proposals[id-1])
	}
	return "# Sealed Verdict\n\nPage not found.\n"
}
