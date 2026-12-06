package crossnotes

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"

)

// JSON pages for apps (read with vm/qrender): api/stats, api/notes, api/note/{id},
// api/rater/{addr}. The web front end at hk-gnome-tavern.fly.dev reads only these.

func init() {
	router.HandleFunc("api/stats", apiStats)
	router.HandleFunc("api/notes", apiNotes)
	router.HandleFunc("api/notes/{page}", apiNotes)
	router.HandleFunc("api/note/{id}", apiNote)
	router.HandleFunc("api/rater/{addr}", apiRater)
}

func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r < 0x20 || r == 0x2028 || r == 0x2029 || r == '<' || r == '>':
			b.WriteString("\\u")
			h := strconv.FormatInt(int64(r), 16)
			b.WriteString(strings.Repeat("0", 4-len(h)) + h)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jnum(v float64) string { return strconv.FormatFloat(v, 'f', 4, 64) }

func jbins(a [Bins]int) string {
	parts := make([]string, Bins)
	for i, v := range a {
		parts[i] = strconv.Itoa(v)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func noteJSON(n *Note, full bool) string {
	s := combined(n)
	var b strings.Builder
	b.WriteString("{\"id\":" + jstr(n.ID))
	b.WriteString(",\"status\":" + jstr(n.Status.String()))
	b.WriteString(",\"intercept\":" + jnum(n.Intercept) + ",\"agreement\":" + jnum(agreement(n.Intercept)) + ",\"factor\":" + jnum(n.Factor))
	b.WriteString(",\"n\":" + strconv.Itoa(s.N) + ",\"live\":" + strconv.Itoa(n.Live.N))
	b.WriteString(",\"seeded\":" + strconv.FormatBool(n.Seeded) + ",\"calibrate\":" + strconv.FormatBool(n.Calibrate))
	b.WriteString(",\"x\":" + jstr(n.XStatus))
	if n.Seeded { // seeded texts and URLs are JSON-safe by construction (data/build_seed.py)
		b.WriteString(",\"text\":\"" + n.Text + "\",\"post\":\"" + n.PostURL + "\"")
	} else {
		b.WriteString(",\"text\":" + jstr(n.Text) + ",\"post\":" + jstr(n.PostURL))
	}
	b.WriteString(",\"helpful\":" + jbins(n.Helpful) + ",\"unhelpful\":" + jbins(n.Unhelpful))
	b.WriteString(",\"height\":" + strconv.FormatInt(n.Height, 10))
	if !n.Seeded {
		b.WriteString(",\"author\":" + jstr(n.Author.String()))
	}
	if full {
		b.WriteString(",\"gap\":" + jnum(model.GapToShown(n.Intercept)))
	}
	b.WriteString("}")
	return b.String()
}

func apiStats(res *mux.ResponseWriter, _ *mux.Request) {
	shown, notShown, nmr := counts()
	res.Write("{\"shown\":" + strconv.Itoa(shown) + ",\"notShown\":" + strconv.Itoa(notShown) + ",\"needsMore\":" + strconv.Itoa(nmr) +
		",\"ratings\":" + strconv.Itoa(ratings) + ",\"flips\":" + strconv.Itoa(flips) + ",\"raters\":" + strconv.Itoa(len(raters)) +
		",\"placeAfter\":" + strconv.Itoa(PlaceAfter) + ",\"heldOut\":" + strconv.Itoa(statHeldOut) +
		",\"mu\":" + jnum(model.Mu) + ",\"helpfulMin\":" + jnum(model.HelpfulMin) + ",\"maxFactor\":" + jnum(model.MaxFactor) +
		",\"realmBal\":" + jstr(statRealmBal) + ",\"baseBal\":" + jstr(statBaseBal) + ",\"liked\":" + strconv.Itoa(statLiked) +
		",\"realmHeld\":" + strconv.Itoa(statRealmHeld) + ",\"baseHeld\":" + strconv.Itoa(statBaseHeld) +
		",\"realmShown\":" + strconv.Itoa(statRealmShown) + ",\"realmShownX\":" + strconv.Itoa(statRealmShownX) +
		",\"baseShown\":" + strconv.Itoa(statBaseShown) + ",\"baseShownX\":" + strconv.Itoa(statBaseShownX) +
		",\"realmPrec\":" + jstr(statRealmPrec) + ",\"basePrec\":" + jstr(statBasePrec) + ",\"precCI\":" + jstr(statPrecCI) + ",\"balCI\":" + jstr(statBalCI) +
		",\"source\":" + jstr(statSource) + "}")
}

// apiNotes returns one page of notes: {"notes":[...],"next":true|false}.
func apiNotes(res *mux.ResponseWriter, req *mux.Request) {
	const size = 80
	page, _ := strconv.Atoi(req.GetVar("page"))
	ids := allIDs()
	start := page * size
	if page < 0 || start > len(ids) {
		start = len(ids)
	}
	end := start + size
	if end > len(ids) {
		end = len(ids)
	}
	var b strings.Builder
	b.WriteString("{\"notes\":[")
	for i, id := range ids[start:end] {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(noteJSON(mustNote(id), false))
	}
	b.WriteString("],\"next\":" + strconv.FormatBool(end < len(ids)) + "}")
	res.Write(b.String())
}

func apiNote(res *mux.ResponseWriter, req *mux.Request) {
	n := getNote(req.GetVar("id"))
	if n == nil {
		res.Write("null")
		return
	}
	res.Write(noteJSON(n, true))
}

func apiRater(res *mux.ResponseWriter, req *mux.Request) {
	r := GetRater(address(req.GetVar("addr")))
	var b strings.Builder
	b.WriteString("{\"placed\":" + strconv.FormatBool(r.Placed) + ",\"factor\":" + jnum(r.Factor) + ",\"intercept\":" + jnum(r.Intercept) + ",\"ratings\":{")
	for i, id := range r.Notes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jstr(id) + ":" + jnum(r.Values[i]))
	}
	b.WriteString("}}")
	res.Write(b.String())
}
