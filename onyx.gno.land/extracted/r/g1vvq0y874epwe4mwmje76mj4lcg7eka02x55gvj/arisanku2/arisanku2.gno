package arisanku2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

type Arisan struct {
	Creator      address
	AmtPerRound  int64 // in ugnot
	TotalRounds  int
	CurrentRound int // 0 = registration, 1..TotalRounds = active, TotalRounds+1 = completed
	Members      []address
	Rotations    map[int]address
	IsActive     bool
	IsCompleted  bool
}

var arisan Arisan

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := false
	if n < 0 {
		neg = true
		n = -n
	}
	buf := ""
	for n > 0 {
		digit := byte('0' + (n % 10))
		buf = string([]byte{digit}) + buf
		n /= 10
	}
	if neg {
		buf = "-" + buf
	}
	return buf
}

func formatInt(n int64, base int) string {
	if n == 0 {
		return "0"
	}
	neg := false
	if n < 0 {
		neg = true
		n = -n
	}
	buf := ""
	for n > 0 {
		digit := byte('0' + (n % int64(base)))
		buf = string([]byte{digit}) + buf
		n /= int64(base)
	}
	if neg {
		buf = "-" + buf
	}
	return buf
}

type stringBuilder struct {
	s string
}

func (sb *stringBuilder) WriteString(s string) {
	sb.s += s
}

func (sb *stringBuilder) String() string {
	return sb.s
}

func NewArisan(cur realm, amtPerRound int64, totalRounds int) {
	caller := unsafe.OriginCaller()
	if amtPerRound <= 0 || totalRounds <= 0 {
		panic("invalid arisan parameters")
	}
	if arisan.IsActive {
		panic("an arisan is already active")
	}
	arisan = Arisan{
		Creator:      caller,
		AmtPerRound:  amtPerRound,
		TotalRounds:  totalRounds,
		CurrentRound: 0,
		Members:      nil,
		Rotations:    make(map[int]address),
		IsActive:     false,
		IsCompleted:  false,
	}
}

func JoinArisan(cur realm) {
	if arisan.CurrentRound != 0 {
		panic("arisan is not in registration phase")
	}
	if len(arisan.Members) >= arisan.TotalRounds {
		panic("arisan is full")
	}
	caller := unsafe.OriginCaller()
	for _, m := range arisan.Members {
		if m == caller {
			panic("already joined this arisan")
		}
	}

	send := unsafe.OriginSend()
	required := arisan.AmtPerRound * int64(arisan.TotalRounds)
	if len(send) != 1 || send[0].Denom != "ugnot" || send[0].Amount != required {
		panic("incorrect deposit amount: required " + formatInt(required, 10) + " ugnot")
	}

	arisan.Members = append(arisan.Members, caller)
}

func StartArisan(cur realm) {
	caller := unsafe.OriginCaller()
	if caller != arisan.Creator {
		panic("only creator can start arisan")
	}
	if arisan.CurrentRound != 0 {
		panic("arisan already started")
	}
	if len(arisan.Members) != arisan.TotalRounds {
		panic("members count does not match total rounds")
	}

	arisan.CurrentRound = 1
	arisan.IsActive = true
	arisan.Rotations = make(map[int]address)
	for i := 0; i < arisan.TotalRounds; i++ {
		arisan.Rotations[i+1] = arisan.Members[i]
	}
}

func ClaimRound(cur realm) {
	if !arisan.IsActive {
		panic("arisan is not active")
	}
	if arisan.CurrentRound > arisan.TotalRounds {
		panic("arisan is already completed")
	}

	caller := unsafe.OriginCaller()
	winner := arisan.Rotations[arisan.CurrentRound]
	if caller != winner && caller != arisan.Creator {
		panic("only the scheduled round winner or creator can claim")
	}

	potSize := arisan.AmtPerRound * int64(len(arisan.Members))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	b.SendCoins(realmAddr, winner, chain.Coins{chain.Coin{Denom: "ugnot", Amount: potSize}})

	arisan.CurrentRound++
	if arisan.CurrentRound > arisan.TotalRounds {
		arisan.IsActive = false
		arisan.IsCompleted = true
	}
}

func Render(path string) string {
	var sb stringBuilder
	sb.WriteString("# ArisanKu — Decentralized Prepaid Rotating Savings Circle\n\n")
	if arisan.Creator == "" {
		sb.WriteString("Status: **No Arisan Initialized**\n")
		return sb.String()
	}

	status := "Registration Phase"
	if arisan.IsActive {
		status = "Active (Round " + itoa(arisan.CurrentRound) + " of " + itoa(arisan.TotalRounds) + ")"
	} else if arisan.IsCompleted {
		status = "Completed"
	}
	sb.WriteString("Status: **" + status + "**\n\n")

	sb.WriteString("- **Creator**: " + string(arisan.Creator) + "\n")
	sb.WriteString("- **Amount Per Round**: " + formatInt(arisan.AmtPerRound, 10) + " ugnot\n")
	sb.WriteString("- **Total Rounds**: " + itoa(arisan.TotalRounds) + "\n")
	sb.WriteString("- **Members Joined**: " + itoa(len(arisan.Members)) + " / " + itoa(arisan.TotalRounds) + "\n\n")

	sb.WriteString("## Members\n")
	if len(arisan.Members) == 0 {
		sb.WriteString("No members yet.\n")
	} else {
		for i, m := range arisan.Members {
			sb.WriteString(itoa(i+1) + ". " + string(m) + "\n")
		}
	}
	sb.WriteString("\n")

	sb.WriteString("## Rotation Schedule\n")
	if len(arisan.Rotations) == 0 {
		sb.WriteString("Rotation schedule will be locked when Arisan starts.\n")
	} else {
		for r := 1; r <= arisan.TotalRounds; r++ {
			w := arisan.Rotations[r]
			sb.WriteString("- Round " + itoa(r) + ": " + string(w) + "\n")
		}
	}
	return sb.String()
}
