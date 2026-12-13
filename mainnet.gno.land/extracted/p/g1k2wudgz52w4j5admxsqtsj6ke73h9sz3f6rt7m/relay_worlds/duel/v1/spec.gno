package duel

import (
	"strconv"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
)

// Endings a game can have. Mate, time and resign have a winner; the rest are draws.
const (
	HowMate       = "mate"
	HowTime       = "time"
	HowResign     = "resign"
	HowAgreed     = "agreed"
	HowStalemate  = "stalemate"
	HowMaterial   = "material"
	HowRepetition = "repetition"
	HowFifty      = "fifty"
)

// Version names these rules. The room reports it as its PuzzleVersion.
func Version() string { return "duel-chess-1" }

// IsDraw reports whether an ending is a draw.
func IsDraw(how string) bool {
	switch how {
	case HowAgreed, HowStalemate, HowMaterial, HowRepetition, HowFifty:
		return true
	default:
		return false
	}
}

// KnownHow reports whether how is one of the endings.
func KnownHow(how string) bool {
	switch how {
	case HowMate, HowTime, HowResign:
		return true
	default:
		return IsDraw(how)
	}
}

// Clock is a tier's seconds for one move and the grace after it for signing and the block.
// A move must land before move + grace seconds have passed since the last one.
func Clock(tierID string) (move, grace int64) {
	switch tierID {
	case tier.Gentle:
		return 60, 20
	case tier.Standard:
		return 60, 10
	case tier.Hard:
		return 30, 10
	default:
		panic("Unknown tier.")
	}
}

// Tiers is the shared difficulty table as a duel plays it: one open floor,
// no budget, no hints, and a move clock.
func Tiers() string {
	ids := []string{tier.Gentle, tier.Standard, tier.Hard}
	out := "["
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		move, grace := Clock(id)
		out += `{"id":"` + id +
			`","floors":1,"attempts":0,"hintLevels":0,"budget":0` +
			`,"splitDefault":false,"splitLocked":false` +
			`,"missPenalty":` + strconv.Itoa(tier.MissPenalty(id)) +
			`,"hintPenalties":[]` +
			`,"moveSeconds":` + strconv.FormatInt(move, 10) +
			`,"graceSeconds":` + strconv.FormatInt(grace, 10) + `}`
	}
	return out + "]"
}
