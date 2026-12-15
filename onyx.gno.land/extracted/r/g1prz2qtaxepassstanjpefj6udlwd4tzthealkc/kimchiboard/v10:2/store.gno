package kimchiboard

import (
	"strconv"
	"strings"
)

// Storage. Every stored object on gno.land carries its own header, and each
// stored byte locks a deposit, so past rounds are not kept as structs. Only
// the round in progress (current) is a struct, so a report never has to
// decode earlier reports. When the first report of the next round arrives,
// the finished round is folded into one line of integers in rounds, and its
// raw reports into their original payload lines in raw, kept while the round
// is among the newest RawRounds. A *Round for a past round is a decoded view.

const summaryFields = 7 + 5*nAssets

// encodeSummary writes the round's medians and premiums as comma-separated
// integers: NReports, Updated, FX, USDT, USDTPPM, Confirmed, NUsed, then for
// each coin Upbit, Bithumb, USD, UpbitPPM, BithumbPPM.
func encodeSummary(rd *Round) string {
	conf := int64(0)
	if rd.Confirmed {
		conf = 1
	}
	v := []int64{int64(rd.NReports), rd.Updated, rd.FX, rd.USDT, rd.USDTPPM, conf, int64(rd.NUsed)}
	for i := range assets {
		m := rd.Med[i]
		v = append(v, m.Upbit, m.Bithumb, m.USD, rd.UpbitPPM[i], rd.BithumbPPM[i])
	}
	parts := make([]string, len(v))
	for i, n := range v {
		parts[i] = strconv.FormatInt(n, 10)
	}
	return strings.Join(parts, ",")
}

func decodeSummary(id int64, s string) *Round {
	f := strings.Split(s, ",")
	if len(f) != summaryFields {
		panic("corrupt round " + strconv.FormatInt(id, 10))
	}
	v := make([]int64, len(f))
	for i, x := range f {
		n, err := strconv.ParseInt(x, 10, 64)
		if err != nil {
			panic("corrupt round " + strconv.FormatInt(id, 10))
		}
		v[i] = n
	}
	rd := &Round{ID: id, NReports: int(v[0]), Updated: v[1], FX: v[2], USDT: v[3], USDTPPM: v[4], Confirmed: v[5] == 1, NUsed: int(v[6])}
	for i := range assets {
		b := 7 + 5*i
		rd.Med[i] = Obs{Upbit: v[b], Bithumb: v[b+1], USD: v[b+2]}
		rd.UpbitPPM[i], rd.BithumbPPM[i] = v[b+3], v[b+4]
	}
	return rd
}

// encodeRaw keeps each report as "address|included|flag|payload", one per
// line; flag is "x" when the report was left out of the medians.
func encodeRaw(reports []Report) string {
	lines := make([]string, len(reports))
	for i, r := range reports {
		flag := "-"
		if r.Excluded {
			flag = "x"
		}
		lines[i] = r.Reporter.String() + "|" + strconv.FormatInt(r.IncludedAt, 10) + "|" + flag + "|" + r.Payload
	}
	return strings.Join(lines, "\n")
}

func decodeRaw(s string) []Report {
	var out []Report
	for _, line := range strings.Split(s, "\n") {
		f := strings.SplitN(line, "|", 4)
		if len(f) != 4 {
			continue
		}
		r, err := parsePayload(f[3])
		if err != "" {
			continue
		}
		r.Reporter = address(f[0])
		r.IncludedAt, _ = strconv.ParseInt(f[1], 10, 64)
		r.Excluded = f[2] == "x"
		r.Payload = f[3]
		out = append(out, r)
	}
	return out
}

// loadRound decodes a stored round, with its raw reports when they are
// still kept.
func loadRound(id int64) (*Round, bool) {
	if current != nil && current.ID == id {
		return current, true
	}
	v := rounds.Get(roundKey(id))
	if v == nil {
		return nil, false
	}
	rd := decodeSummary(id, v.(string))
	if rv := raw.Get(roundKey(id)); rv != nil {
		rd.Reports = decodeRaw(rv.(string))
	}
	return rd, true
}

// loadSummary is loadRound without the raw reports, for pages that only
// need medians and premiums.
func loadSummary(id int64) (*Round, bool) {
	if current != nil && current.ID == id {
		return current, true
	}
	v := rounds.Get(roundKey(id))
	if v == nil {
		return nil, false
	}
	return decodeSummary(id, v.(string)), true
}

// fold writes a finished round into the compact trees.
func fold(rd *Round) {
	rounds.Set(roundKey(rd.ID), encodeSummary(rd))
	raw.Set(roundKey(rd.ID), encodeRaw(rd.Reports))
}
