// Package uncork is a tavern raffle with provably fair winners.
//
// Anyone can open a raffle. Players first commit a sealed secret, then
// reveal it. The winner is derived from all revealed secrets using the
// commitreveal package, so nobody (not even the raffle creator) can steer the
// result. Every raffle page shows the commitments, the seed and the winner,
// so anyone can check the outcome.
//
// The public functions at the top (CreateRaffle, Commit, Reveal, Finalize)
// are thin wrappers. The real logic lives in small internal functions that
// take the caller and block height as plain arguments, which keeps them easy
// to test.
package uncork

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g139fuw5e4twcfzcvzcm02fs553wp2xng98wxw27/commitreveal"
)

const (
	maxTitleLen   = 80
	maxWindow     = int64(1000000)
	maxMinReveals = 1000
)

var (
	ErrNoRaffle    = errors.New("uncork: no such raffle")
	ErrBadTitle    = errors.New("uncork: title must be 1 to 80 characters")
	ErrBadWindow   = errors.New("uncork: commit and reveal windows must each be 1 to 1000000 blocks")
	ErrBadMin      = errors.New("uncork: minReveals must be between 1 and 1000")
	ErrAlreadyDone = errors.New("uncork: raffle already finished")
)

// Raffle is one tavern raffle.
type Raffle struct {
	ID        int
	Title     string
	Creator   string
	CreatedAt int64
	Round     *commitreveal.Round
	Committed []string          // players in commit order
	Secrets   map[string]string // revealed secrets, by player
	Done      bool              // finalized or aborted
	Aborted   bool              // too few reveals
	Seed      string
	Winner    string
	Forfeited []string // committed but never revealed (set when done)
}

// Stats is a player's tavern record.
type Stats struct {
	Played   int // raffles joined
	Reveals  int // secrets revealed
	Forfeits int // committed but never revealed
	Wins     int
}

var (
	raffles []*Raffle
	stats   = map[string]*Stats{}
	players []string // addresses in first-seen order
)

// ---- public (state-changing) functions ----

// CreateRaffle opens a new raffle and returns its number.
// Commits are accepted for commitBlocks blocks, then reveals for revealBlocks
// blocks. The raffle needs at least minReveals reveals to produce a winner.
func CreateRaffle(cur realm, title string, commitBlocks, revealBlocks int64, minReveals int) int {
	id, err := createRaffle(caller(), title, commitBlocks, revealBlocks, minReveals, height())
	check(err)
	return id
}

// Commit joins a raffle with a sealed commitment. Compute the commitment with
// ComputeCommitment (locally or through a query), never by sending your secret
// in a transaction.
func Commit(cur realm, id int, commitment string) {
	check(commitTo(id, caller(), commitment, height()))
}

// Reveal uncorks your secret during the reveal window.
func Reveal(cur realm, id int, secret string) {
	check(revealFor(id, caller(), secret, height()))
}

// Finalize closes the raffle and picks the winner. Anyone can call it once
// the reveal window is over (or earlier if every player has revealed).
func Finalize(cur realm, id int) {
	check(finalizeRaffle(id, height()))
}

// ---- public (read-only) functions ----

// ComputeCommitment returns the commitment for a player address and secret.
// Use it in a query or locally. Do not put your real secret in a transaction.
func ComputeCommitment(player, secret string) string {
	return commitreveal.MakeCommitment(player, secret)
}

// Secret returns a player's revealed secret, or "" if not revealed (yet).
func Secret(id int, player string) string {
	rf, err := getRaffle(id)
	if err != nil {
		return ""
	}
	return rf.Secrets[player]
}

// RaffleCount returns how many raffles exist.
func RaffleCount() int {
	return len(raffles)
}

// ---- internal logic ----

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func getRaffle(id int) (*Raffle, error) {
	if id < 0 || id >= len(raffles) {
		return nil, ErrNoRaffle
	}
	return raffles[id], nil
}

func statOf(addr string) *Stats {
	s, ok := stats[addr]
	if !ok {
		s = &Stats{}
		stats[addr] = s
		players = append(players, addr)
	}
	return s
}

func createRaffle(creator, title string, commitBlocks, revealBlocks int64, minReveals int, now int64) (int, error) {
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > maxTitleLen {
		return 0, ErrBadTitle
	}
	if commitBlocks < 1 || commitBlocks > maxWindow || revealBlocks < 1 || revealBlocks > maxWindow {
		return 0, ErrBadWindow
	}
	if minReveals < 1 || minReveals > maxMinReveals {
		return 0, ErrBadMin
	}
	id := len(raffles)
	commitEnd := now + commitBlocks
	revealEnd := commitEnd + revealBlocks
	round, err := commitreveal.NewRound("uncork-raffle-"+strconv.Itoa(id), commitEnd, revealEnd, minReveals)
	if err != nil {
		return 0, err
	}
	raffles = append(raffles, &Raffle{
		ID:        id,
		Title:     title,
		Creator:   creator,
		CreatedAt: now,
		Round:     round,
		Secrets:   make(map[string]string),
	})
	return id, nil
}

func commitTo(id int, player, commitment string, now int64) error {
	rf, err := getRaffle(id)
	if err != nil {
		return err
	}
	if err := rf.Round.Commit(player, commitment, now); err != nil {
		return err
	}
	rf.Committed = append(rf.Committed, player)
	statOf(player).Played++
	return nil
}

func revealFor(id int, player, secret string, now int64) error {
	rf, err := getRaffle(id)
	if err != nil {
		return err
	}
	if err := rf.Round.Reveal(player, secret, now); err != nil {
		return err
	}
	rf.Secrets[player] = secret
	statOf(player).Reveals++
	return nil
}

func finalizeRaffle(id int, now int64) error {
	rf, err := getRaffle(id)
	if err != nil {
		return err
	}
	if rf.Done {
		return ErrAlreadyDone
	}

	err = rf.Round.Finalize(now)
	switch {
	case err == nil:
		seed, serr := rf.Round.Seed()
		if serr != nil {
			return serr
		}
		winner, werr := rf.Round.PickWinner(0)
		if werr != nil {
			return werr
		}
		rf.Seed = seed
		rf.Winner = winner
		statOf(winner).Wins++
	case err == commitreveal.ErrNotEnoughReveals:
		// Not an error for the realm: the raffle simply has no winner.
		// We must return normally so the forfeits below are saved.
		rf.Aborted = true
	default:
		return err
	}

	rf.Done = true
	forfeited, ferr := rf.Round.Forfeited()
	if ferr != nil {
		return ferr
	}
	rf.Forfeited = forfeited
	for _, p := range forfeited {
		statOf(p).Forfeits++
	}
	return nil
}
