package tavernquests
import (
	"errors"
	"strings"
)
type Status int
const (
	StatusOpen Status = iota
	StatusClaimed
	StatusCompleted
	StatusCancelled
)
func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}
type Quest struct {
	ID     uint64
	Title  string
	Desc   string
	Poster string
	Hunter string
	Bounty uint64
	Status Status
}
const (
	MaxTitleLen = 80
	MaxDescLen  = 280
	MinBounty   = 1000 // ugnot: below this a quest is spam, not a bounty
)
var (
	ErrEmptyTitle    = errors.New("tavernquests: title is empty")
	ErrTitleTooLong  = errors.New("tavernquests: title too long")
	ErrDescTooLong   = errors.New("tavernquests: description too long")
	ErrBountyTooLow  = errors.New("tavernquests: bounty below minimum")
	ErrBadTransition = errors.New("tavernquests: invalid status transition")
)
func ValidatePosting(title, desc string, bounty uint64) error {
	if strings.TrimSpace(title) == "" {
		return ErrEmptyTitle
	}
	if len([]rune(title)) > MaxTitleLen {
		return ErrTitleTooLong
	}
	if len([]rune(desc)) > MaxDescLen {
		return ErrDescTooLong
	}
	if bounty < MinBounty {
		return ErrBountyTooLow
	}
	return nil
}
func CanTransition(from, to Status) bool {
	switch from {
	case StatusOpen:
		return to == StatusClaimed || to == StatusCancelled
	case StatusClaimed:
		return to == StatusCompleted || to == StatusOpen
	}
	return false
}
func (q *Quest) Transition(to Status) error {
	if !CanTransition(q.Status, to) {
		return ErrBadTransition
	}
	q.Status = to
	return nil
}
func RankFor(completed uint64) string {
	switch {
	case completed >= 10:
		return "Knight of the Tavern"
	case completed >= 5:
		return "Seasoned Hunter"
	case completed >= 2:
		return "Tavern Regular"
	case completed >= 1:
		return "Proven Wanderer"
	}
	return "Wanderer"
}
func SanitizeInline(s string, maxLen int) string {
	var b strings.Builder
	lastSpace := true // also trims leading spaces
	for _, r := range s {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			r = ' '
		case strings.ContainsRune("#*_`[]()<>|\\", r):
			continue
		}
		if r == ' ' {
			if lastSpace {
				continue
			}
			lastSpace = true
		} else {
			lastSpace = false
		}
		b.WriteRune(r)
	}
	out := strings.TrimSpace(b.String())
	if maxLen > 0 {
		if runes := []rune(out); len(runes) > maxLen {
			out = string(runes[:maxLen])
		}
	}
	return out
}
