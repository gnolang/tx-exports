// Package commit hides a player's orders until everyone has sent theirs.
//
// For each epoch a player first commits to Hash(orders, salt), and reveals the
// orders and salt afterwards. A Round collects one epoch's commitments and
// turns them into the engine's Turn.
//
// Only a player who committed and then did not reveal is penalised. A player
// who sent nothing at all is simply not part of the round.
//
// This hides orders that are still pending. It does not hide anything else:
// everything a realm stores is public.
package commit

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

const (
	minSalt = 8
	maxSalt = 64
)

// Hash is the commitment for a player's orders in one epoch. scope names the
// game (for example the realm path and season), so a commitment cannot be
// replayed in another game, epoch or seat.
func Hash(scope string, epoch, player int, orders, salt string) string {
	// Orders and salt are preceded by their lengths, so no two different
	// inputs share a message.
	msg := scope + "\x00" + strconv.Itoa(epoch) + "\x00" + strconv.Itoa(player) + "\x00" +
		strconv.Itoa(len(orders)) + ":" + orders + strconv.Itoa(len(salt)) + ":" + salt
	sum := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(sum[:])
}

type entry struct {
	player   int
	hash     string
	revealed bool
	orders   string
	salt     string
}

// Round holds the commitments of one epoch.
type Round struct {
	scope   string
	epoch   int
	entries []entry // ascending by player
}

// NewRound starts the collection for one epoch.
func NewRound(scope string, epoch int) *Round {
	return &Round{scope: scope, epoch: epoch}
}

// Epoch is the epoch the round collects orders for.
func (r *Round) Epoch() int { return r.epoch }

// Commit records a player's commitment. It can be replaced until the player
// reveals.
func (r *Round) Commit(player int, hash string) error {
	if player < 1 {
		return errors.New("commit: unknown player")
	}
	if len(hash) != 2*sha256.Size {
		return errors.New("commit: a commitment is 64 hex characters")
	}
	i, found := r.find(player)
	if !found {
		r.entries = append(r.entries, entry{})
		copy(r.entries[i+1:], r.entries[i:])
	} else if r.entries[i].revealed {
		return errors.New("commit: these orders are already revealed")
	}
	r.entries[i] = entry{player: player, hash: hash}
	return nil
}

// Reveal opens a player's commitment. A reveal that does not match is refused
// and the player can try again.
func (r *Round) Reveal(player int, orders, salt string) error {
	i, found := r.find(player)
	if !found {
		return errors.New("commit: nothing to reveal")
	}
	e := &r.entries[i]
	if e.revealed {
		return errors.New("commit: these orders are already revealed")
	}
	if len(salt) < minSalt || len(salt) > maxSalt {
		return errors.New("commit: the salt must be 8 to 64 characters")
	}
	if Hash(r.scope, r.epoch, player, orders, salt) != e.hash {
		return errors.New("commit: orders and salt do not match the commitment")
	}
	e.revealed, e.orders, e.salt = true, orders, salt
	return nil
}

// Committed reports whether a player has a commitment in this round, and
// whether it has been revealed.
func (r *Round) Committed(player int) (committed, revealed bool) {
	i, found := r.find(player)
	if !found {
		return false, false
	}
	return true, r.entries[i].revealed
}

// Turn is what the engine resolves: the revealed orders, and as forfeits the
// players who committed and never revealed. Revealed orders that cannot be
// parsed count as no orders.
//
// The turn's seed mixes extra, which the host chooses, with every revealed
// salt, so no player knows it while committing. The last player to reveal can
// still choose between two seeds by holding back, at the price of the forfeit.
func (r *Round) Turn(extra []byte) engine.Turn {
	t := engine.Turn{Epoch: r.epoch}
	mix := append([]byte(r.scope+"\x00"+strconv.Itoa(r.epoch)+"\x00"), extra...)
	for _, e := range r.entries {
		if !e.revealed {
			t.Forfeits = append(t.Forfeits, e.player)
			continue
		}
		mix = append(mix, []byte("\x00"+e.salt)...)
		orders, err := engine.ParseOrders(e.orders)
		if err == nil && len(orders) > 0 {
			t.Orders = append(t.Orders, engine.PlayerOrders{Player: e.player, Orders: orders})
		}
	}
	sum := sha256.Sum256(mix)
	t.Seed = sum[:]
	return t
}

// find returns the position of a player's entry, or where it would go.
func (r *Round) find(player int) (int, bool) {
	i := 0
	for i < len(r.entries) && r.entries[i].player < player {
		i++
	}
	return i, i < len(r.entries) && r.entries[i].player == player
}
