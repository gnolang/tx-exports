package gbreak3

// Wallet features v2: 64 bits describing a proposed payment against the
// vault's own state (its paid history, balance, confirmed recipients, weekly
// ring and the time of the owner's last action). No oracles. The bit table
// is in docs/FEATURES.md; tools/wallet/features.py is the Python twin, and
// the tests check Gno == Python on payments made through this realm.

const (
	// HistCap is the number of paid transfers a guarded wallet keeps for features.
	HistCap = 64
	// NFeatures is the number of feature bits (the model input width).
	NFeatures = 64
	// MaxAmount bounds balances and amounts: 1e15 ugnot.
	MaxAmount = int64(1000000000000000)
	// MaxWeek clamps the weekly sum and reference: 1e16 ugnot.
	MaxWeek = int64(10000000000000000)
	// NearPre and NearSuf define a lookalike address: same first 2+NearPre
	// and last NearSuf characters as a confirmed one.
	NearPre = 4
	NearSuf = 4
)

// featState holds the inputs beyond the transfer itself, all vault-owned state.
type featState struct {
	Confirmed []string // owner-confirmed recipients
	WeekCount int64    // paid transfers in the 168-hour ring
	WeekSum   int64    // paid amount in the 168-hour ring
	WeekRef   int64    // owner-set weekly reference, 0 = unset
	OwnerT    int64    // unix time of the last authenticated owner action (initialised at creation)
}

// HistTx is one retained paid transfer of the vault.
type HistTx struct {
	Amount int64
	To     string
	Height int64
	Time   int64
}

// features returns the 64 v2 feature bits packed LSB-first into 8 bytes.
// Preconditions (the caller checks them): 0 < amount <= bal <= MaxAmount,
// nowT >= every hist Time. Panics: "vault: bad amount/balance".
func features(hist []HistTx, amount int64, to string, bal int64, nowT int64, vs *featState) string {
	if amount <= 0 || amount > bal || bal > MaxAmount {
		panic("vault: bad amount/balance")
	}
	if len(hist) > HistCap {
		hist = hist[len(hist)-HistCap:]
	}
	var f [NFeatures]bool
	A := amount
	B := bal
	N := int64(len(hist))

	r := A * 100 / B
	f[0] = r >= 10
	f[1] = r >= 25
	f[2] = r >= 50
	f[3] = r >= 75
	f[4] = r >= 90
	f[5] = r >= 95
	f[6] = r >= 99
	f[7] = A == B
	f[8] = N >= 1
	f[9] = N >= 3
	f[10] = N >= 10
	f[11] = N >= 30

	// one pass over history for all aggregates
	var M, sum, c, Mr, n10m, n1h, n24h, S24 int64
	firstTo := int64(-1)
	for i := 0; i < len(hist); i++ {
		tx := hist[i]
		if tx.Amount > M {
			M = tx.Amount
		}
		sum += tx.Amount
		if tx.To == to {
			c++
			if tx.Amount > Mr {
				Mr = tx.Amount
			}
			if firstTo < 0 {
				firstTo = tx.Time
			}
		}
		d := nowT - tx.Time
		if d < 600 {
			n10m++
		}
		if d < 3600 {
			n1h++
		}
		if d < 86400 {
			n24h++
			S24 += tx.Amount
		}
	}
	if N > 0 {
		mean := sum / N
		f[12] = A*100 >= M*100
		f[13] = A*100 >= M*150
		f[14] = A*100 >= M*200
		f[15] = A*100 >= M*400
		f[16] = A*100 >= M*1000
		f[17] = A*100 >= mean*50
		f[18] = A*100 >= mean*100
		f[19] = A*100 >= mean*200
		f[20] = A*100 >= mean*500
		f[21] = A*100 >= mean*1000
		f[25] = c*100 >= N*20
		f[26] = c*100 >= N*50
		d := nowT - hist[len(hist)-1].Time
		f[35] = d < 60
		f[36] = d < 600
		f[37] = d < 3600
	}
	f[22] = c >= 1
	f[23] = c >= 2
	f[24] = c >= 5
	f[27] = n10m >= 1
	f[28] = n10m >= 2
	f[29] = n10m >= 4
	f[30] = n1h >= 1
	f[31] = n1h >= 3
	f[32] = n1h >= 6
	f[33] = n24h >= 3
	f[34] = n24h >= 10

	// distinct recipients in the 24h window (+ `to`), and how many are new (first seen < 24h ago)
	win := make([]string, 0, 8)
	for i := 0; i < len(hist); i++ {
		if nowT-hist[i].Time < 86400 && !contains(win, hist[i].To) {
			win = append(win, hist[i].To)
		}
	}
	if !contains(win, to) {
		win = append(win, to)
	}
	new24 := 0
	for _, x := range win {
		fx := int64(-1)
		for i := 0; i < len(hist); i++ {
			if hist[i].To == x {
				fx = hist[i].Time
				break
			}
		}
		if fx < 0 || nowT-fx < 86400 {
			new24++
		}
	}
	nw := len(win)
	f[38] = nw >= 2
	f[39] = nw >= 3
	f[40] = nw >= 5
	f[41] = new24 >= 1
	f[42] = new24 >= 2
	f[43] = new24 >= 4

	B0 := B + S24
	f[44] = (S24+A)*100 >= B0*25
	f[45] = (S24+A)*100 >= B0*50
	f[46] = (S24+A)*100 >= B0*75
	f[47] = (S24+A)*100 >= B0*90

	if N >= 5 {
		h := (nowT / 3600) % 24
		var cnt int64
		for i := 0; i < len(hist); i++ {
			dh := (hist[i].Time/3600)%24 - h
			if dh < 0 {
				dh = -dh
			}
			if 24-dh < dh {
				dh = 24 - dh
			}
			if dh <= 1 {
				cnt++
			}
		}
		f[48] = cnt*100 < N*35
		f[49] = cnt*100 < N*20
		f[50] = cnt*100 < N*10
		f[51] = cnt == 0
	}

	f[52] = c > 0 && A*100 >= Mr*200
	f[53] = c == 0 && r >= 50
	f[54] = c == 0 && N >= 5
	f[55] = c > 0 && nowT-firstTo < 86400

	f[56] = nearMatch(to, vs.Confirmed)
	f[57] = vs.WeekCount >= 8
	f[58] = vs.WeekCount >= 32
	W := vs.WeekRef
	if W > MaxWeek {
		W = MaxWeek
	}
	if W > 0 {
		ws := vs.WeekSum
		if ws > MaxWeek {
			ws = MaxWeek
		}
		f[59] = (ws+A)*100 >= W*50
		f[60] = (ws+A)*100 >= W*90
	}
	g := nowT - vs.OwnerT
	f[61] = g >= 3600
	f[62] = g >= 86400
	f[63] = g >= 604800

	var out [NFeatures / 8]byte
	for i := 0; i < NFeatures; i++ {
		if f[i] {
			out[i/8] |= 1 << uint(i%8)
		}
	}
	return string(out[:])
}

func contains(xs []string, s string) bool {
	for _, x := range xs {
		if x == s {
			return true
		}
	}
	return false
}

// nearMatch: `to` is not confirmed but shares the first 2+NearPre and last NearSuf chars with a confirmed address.
func nearMatch(to string, confirmed []string) bool {
	if contains(confirmed, to) {
		return false
	}
	p := 2 + NearPre
	for _, y := range confirmed {
		if len(y) == len(to) && len(y) >= p+NearSuf && y[:p] == to[:p] && y[len(y)-NearSuf:] == to[len(to)-NearSuf:] {
			return true
		}
	}
	return false
}
