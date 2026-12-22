package handshake

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const maxList = 50

// latest returns an app's newest agreements, newest first.
// here is this realm's own page, so links work wherever it is deployed
func here() string { return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land") }

func latest(app string, limit int) []*Record {
	if limit < 1 || limit > maxList {
		limit = maxList
	}
	out := []*Record{}
	byApp.ReverseIterate(app+"/", app+"0", func(_ string, v any) bool { // '0' comes right after '/'
		out = append(out, records.Get(v.(string)).(*Record))
		return len(out) >= limit
	})
	return out
}

// ListJSON returns an app's newest agreements (at most 50) for a web page or a game.
func ListJSON(app string, limit int) string {
	items := []string{}
	for _, r := range latest(app, limit) {
		items = append(items, recordJSON(r))
	}
	return "[" + strings.Join(items, ",") + "]"
}

// GetJSON returns one agreement, or "null".
func GetJSON(id string) string {
	v := records.Get(id)
	if v == nil {
		return "null"
	}
	return recordJSON(v.(*Record))
}

func recordJSON(r *Record) string {
	q := strconv.Quote
	return `{"id":` + q(r.ID) + `,"app":` + q(r.App) + `,"topic":` + q(r.Topic) + `,"seq":` + strconv.Itoa(r.Seq) +
		`,"body":` + q(r.Body) + `,"keys":` + q(r.Keys) + `,"height":` + strconv.FormatInt(r.Height, 10) + `,"by":` + q(r.By.String()) + `}`
}

// Render shows the front page, one app's list (?app/<name>) or one agreement (?<id>).
func Render(path string) string {
	path = strings.Trim(path, "/ ")
	if path == "" {
		return "# Handshake\n\nProof that people agreed. Everyone signs the same statement for free, one person seals it, and any realm can check it.\n\n" +
			"1. Each party signs `Message(app, topic, seq, body, keys)` with an ed25519 key.\n2. Anyone calls `Seal` with the signatures.\n3. Any realm asks `Verified(id)` or `Get(id)`.\n\n" +
			"A record proves the holders of those keys agreed. It does not prove the statement is true.\n\n**Agreements sealed: " + strconv.Itoa(records.Size()) + "**\n\nFirst app using it: [Emerge](" + here() + ":app/emerge)\n"
	}
	if strings.HasPrefix(path, "app/") {
		app := strings.TrimPrefix(path, "app/")
		if !isApp(app) {
			return "# Not found\n"
		}
		s := "# " + app + "\n\n" + strconv.Itoa(Count(app)) + " sealed. Newest first:\n\n"
		for _, r := range latest(app, maxList) {
			s += "- `" + r.Body + "` [proof](" + here() + ":" + r.ID + ")\n"
		}
		return s
	}
	r, ok := Get(path)
	if !ok {
		return "# Not found\n"
	}
	s := "# Verified\n\n`" + r.Body + "`\n\n- App: " + r.App + "\n- Topic: `" + r.Topic + "`\n- Sealed at block " + strconv.FormatInt(r.Height, 10) + "\n\nSigned by:\n\n"
	for _, k := range strings.Split(r.Keys, ",") {
		s += "- `" + k + "`"
		if a := OwnerOf(k); a != "" {
			s += " (" + a.String() + ")"
		}
		s += "\n"
	}
	return s
}
