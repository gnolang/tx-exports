// Package progress is the one JSON snapshot the Run Hub returns.
// Format 3 is the floor, tier, and sealed-half snapshot. Earlier reads used
// positional fields and did not carry this object.
package progress

import (
	"strconv"
	"strings"
)

// Format is the version a client must accept.
const Format = 3

const (
	StageInvitation = "invitation"
	StageCode       = "code"
	StageSequence   = "sequence"
	StageFinale     = "finale"
	StageOrchard    = "orchard"
	StageDuel       = "duel"
	StageGuest      = "guest"
	StageEnded      = "ended"
	StageComplete   = "complete"
)

// Floor is one floor's recorded misses, hints, solve heights, and revealed key.
// A height of 0 means that room is not solved. Key is empty until the floor's
// code is solved or missed.
type Floor struct {
	MissCode       int
	MissSequence   int
	HintCode       int
	HintSequence   int
	CodeHeight     int64
	SequenceHeight int64
	Key            string
	// Detail is the room's own JSON object. Empty encodes as {}.
	Detail string
}

// Snapshot is everything the run page reads for one run.
// TriesLeft is ignored when TriesUnlimited is set, and the JSON then uses null.
type Snapshot struct {
	World           string
	RunID           int64
	Tier            string
	Split           bool
	InviteDismissed bool
	Stage           string
	Floor           int
	SeatA           string
	SeatB           string
	TriesLeft       int
	TriesUnlimited  bool
	HintLevel       int
	BudgetStart     int64
	BudgetLen       int
	BankSeat        string
	BankAt          int
	Banked          int
	Failed          string
	Rank            int
	PubA            string
	PubB            string
	Anchor          string
	RekeySeat       string
	RekeyPub        string
	RekeySealed     string
	// Guests is a JSON array of the world's guest rooms. Empty means none.
	Guests string
	Floors []Floor
}

// Encode returns the snapshot as one JSON object with the fields in a fixed order.
func Encode(s Snapshot) string {
	var b strings.Builder
	b.WriteString(`{"format":`)
	b.WriteString(strconv.Itoa(Format))
	b.WriteString(`,"world":`)
	writeQuote(&b, s.World)
	b.WriteString(`,"runID":`)
	b.WriteString(strconv.FormatInt(s.RunID, 10))
	b.WriteString(`,"tier":`)
	writeQuote(&b, s.Tier)
	b.WriteString(`,"split":`)
	b.WriteString(jsonBool(s.Split))
	if s.InviteDismissed {
		b.WriteString(`,"inviteDismissed":true`)
	}
	b.WriteString(`,"stage":`)
	writeQuote(&b, s.Stage)
	b.WriteString(`,"floor":`)
	b.WriteString(strconv.Itoa(s.Floor))
	b.WriteString(`,"seats":{"a":`)
	writeQuote(&b, s.SeatA)
	b.WriteString(`,"b":`)
	writeQuote(&b, s.SeatB)
	b.WriteString(`},"triesLeft":`)
	if s.TriesUnlimited {
		b.WriteString("null")
	} else {
		b.WriteString(strconv.Itoa(s.TriesLeft))
	}
	b.WriteString(`,"hintLevel":`)
	b.WriteString(strconv.Itoa(s.HintLevel))
	b.WriteString(`,"budget":{"start":`)
	b.WriteString(strconv.FormatInt(s.BudgetStart, 10))
	b.WriteString(`,"length":`)
	b.WriteString(strconv.Itoa(s.BudgetLen))
	b.WriteString(`},"bank":{"seat":`)
	writeQuote(&b, s.BankSeat)
	b.WriteString(`,"floor":`)
	b.WriteString(strconv.Itoa(s.BankAt))
	b.WriteString(`},"banked":`)
	b.WriteString(strconv.Itoa(s.Banked))
	b.WriteString(`,"failed":`)
	writeQuote(&b, s.Failed)
	b.WriteString(`,"rank":`)
	b.WriteString(strconv.Itoa(s.Rank))
	b.WriteString(`,"keys":{"pubA":`)
	writeQuote(&b, s.PubA)
	b.WriteString(`,"pubB":`)
	writeQuote(&b, s.PubB)
	b.WriteString(`,"anchor":`)
	writeQuote(&b, s.Anchor)
	b.WriteString(`,"rekeySeat":`)
	writeQuote(&b, s.RekeySeat)
	b.WriteString(`,"rekeyPub":`)
	writeQuote(&b, s.RekeyPub)
	b.WriteString(`,"rekeySealed":`)
	writeQuote(&b, s.RekeySealed)
	b.WriteString(`},"guests":`)
	if s.Guests == "" {
		b.WriteString("[]")
	} else {
		b.WriteString(s.Guests)
	}
	b.WriteString(`,"floors":[`)
	for i, floor := range s.Floors {
		if i > 0 {
			b.WriteByte(',')
		}
		writeFloor(&b, floor)
	}
	b.WriteString("]}")
	return b.String()
}

func writeFloor(b *strings.Builder, floor Floor) {
	b.WriteString(`{"missCode":`)
	b.WriteString(strconv.Itoa(floor.MissCode))
	b.WriteString(`,"missSequence":`)
	b.WriteString(strconv.Itoa(floor.MissSequence))
	b.WriteString(`,"hintCode":`)
	b.WriteString(strconv.Itoa(floor.HintCode))
	b.WriteString(`,"hintSequence":`)
	b.WriteString(strconv.Itoa(floor.HintSequence))
	b.WriteString(`,"codeHeight":`)
	b.WriteString(strconv.FormatInt(floor.CodeHeight, 10))
	b.WriteString(`,"sequenceHeight":`)
	b.WriteString(strconv.FormatInt(floor.SequenceHeight, 10))
	b.WriteString(`,"key":`)
	writeQuote(b, floor.Key)
	b.WriteString(`,"detail":`)
	if floor.Detail == "" {
		b.WriteString("{}")
	} else {
		b.WriteString(floor.Detail)
	}
	b.WriteByte('}')
}

func writeQuote(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\\' || c == '"' {
			b.WriteByte('\\')
		}
		b.WriteByte(c)
	}
	b.WriteByte('"')
}

func jsonBool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
