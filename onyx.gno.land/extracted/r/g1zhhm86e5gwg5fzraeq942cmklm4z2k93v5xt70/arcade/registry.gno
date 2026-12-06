package arcade

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	avl "gno.land/p/nt/avl/v0"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

var db = avl.NewTree()

func require(ok bool, code string) {
	if !ok {
		panic(code)
	}
}
func num(n int) string      { return strconv.Itoa(n) }
func number(key string) int { n, _ := db.Get(key).(int); return n }
func appendID(index, id string) {
	n := number(index) + 1
	db.Set(index, n)
	db.Set(index+"/"+num(n), id)
}
func caller(current bool, sender address) string {
	require(current && len(unsafe.OriginSend()) == 0, "INVALID_CALL")
	return string(sender)
}
func field(s string, limit int) string {
	require(len(s) <= limit && utf8.ValidString(s) && strings.TrimSpace(s) != "", "INVALID_TEXT")
	for _, r := range s {
		require(r >= 32 && r != 127, "INVALID_TEXT")
	}
	return s
}
func slug(s string) string {
	s = strings.ToLower(strings.TrimSpace(field(s, 48)))
	require(s[0] != '-' && s[len(s)-1] != '-' && !strings.Contains(s, "--"), "INVALID_SLUG")
	for _, r := range s {
		require(strings.ContainsRune("abcdefghijklmnopqrstuvwxyz0123456789-", r), "INVALID_SLUG")
	}
	return s
}

// Only DNS names on standard HTTPS. The portal applies its own origin allowlist.
func link(s string) string {
	field(s, 512)
	require(strings.HasPrefix(s, "https://") && !strings.ContainsAny(s, "\\ \t"), "INVALID_URL")
	u, err := url.Parse(s)
	require(err == nil && u.User == nil && u.Host == u.Hostname(), "INVALID_URL")
	host := strings.ToLower(u.Host)
	labels := strings.Split(host, ".")
	require(len(host) <= 253 && len(labels) > 1, "INVALID_URL")
	for _, label := range labels {
		require(len(label) > 0 && len(label) <= 63 && label[0] != '-' && label[len(label)-1] != '-', "INVALID_URL")
		for _, r := range label {
			require(strings.ContainsRune("abcdefghijklmnopqrstuvwxyz0123456789-", r), "INVALID_URL")
		}
	}
	t := labels[len(labels)-1]
	require(t != "local" && t != "localhost" && t != "internal" && len(t) >= 2 && t[0] >= 'a' && t[0] <= 'z', "INVALID_URL")
	return s
}

type game struct {
	id, slug, owner, created, title, description, url, cover, category, version, status string
	revision                                                                            int
}

func loadGame(id string) game {
	g, ok := db.Get("game/" + id).(game)
	require(ok, "GAME_NOT_FOUND")
	return g
}
func owned(id, who string) game {
	g := loadGame(id)
	require(g.owner == who, "FORBIDDEN")
	return g
}
func active(id string) { require(loadGame(id).status == "active", "INACTIVE") }
func save(g game) {
	field(g.title, 80)
	field(g.description, 800)
	link(g.url)
	link(g.cover)
	field(g.category, 32)
	field(g.version, 32)
	require(g.status == "active" || g.status == "hidden", "INVALID_STATUS")
	g.revision++
	db.Set("game/"+g.id, g)
}
func RegisterGame(cur realm, name, title, description, playURL, coverURL, category, version string) string {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	key := slug(name)
	require(!db.Has("slug/"+key), "SLUG_TAKEN")
	id := num(number("games") + 1)
	save(game{id, key, who, strconv.FormatInt(time.Now().Unix(), 10), title, description, playURL, coverURL, category, version, "active", 0})
	db.Set("slug/"+key, id)
	appendID("games", id)
	appendID("owner/"+who, id)
	return id
}
func UpdateGame(cur realm, id string, expected int, title, description, playURL, coverURL, category, version string) {
	runtime.AssertOriginCall()
	g := owned(id, caller(cur.IsCurrent(), cur.Previous().Address()))
	require(g.revision == expected, "STALE")
	g.title = title
	g.description = description
	g.url = playURL
	g.cover = coverURL
	g.category = category
	g.version = version
	save(g)
}
func SetStatus(cur realm, id string, expected int, status string) {
	runtime.AssertOriginCall()
	g := owned(id, caller(cur.IsCurrent(), cur.Previous().Address()))
	require(g.revision == expected, "STALE")
	g.status = status
	save(g)
}

type profile struct{ nickname, avatar string }

func SetProfile(cur realm, nickname, avatar string) {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	if avatar != "" {
		link(avatar)
	}
	db.Set("profile/"+who, profile{field(nickname, 32), avatar})
}
