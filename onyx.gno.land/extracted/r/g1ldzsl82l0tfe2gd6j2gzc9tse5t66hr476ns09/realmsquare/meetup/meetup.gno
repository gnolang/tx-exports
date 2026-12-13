// Package meetup issues Realm Square meetup attendance badges.
//
// An admin creates an event with the SHA-256 hashes of one-time codes
// (printed as QR codes at the venue). Only the hashes are stored on chain.
// A member proves attendance by calling Attend with one code; the code is
// consumed immediately and cannot be reused.
package meetup

import (
	"chain"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g1ldzsl82l0tfe2gd6j2gzc9tse5t66hr476ns09/realmsquare/members"
)

const maxCodesPerCall = 200

type Attendance struct {
	Addr   address
	Badge  int // badge number within the event (1, 2, 3...)
	Joined int64
}

type Event struct {
	ID        int
	Title     string
	Place     string
	Date      string // shown as given, e.g. "2026-12-20 19:00 KST"
	Open      bool
	Codes     *avl.Tree // sha256 hex -> "" (unused) or address (used)
	Attendees *avl.Tree // address -> *Attendance
	ByBadge   *avl.Tree // padded badge -> address
}

var (
	events = avl.NewTree() // padded id -> *Event
	badges = avl.NewTree() // address -> comma-separated event ids
	admins = avl.NewTree()
)

func init() {
	admins.Set(unsafe.OriginCaller().String(), true)
}

// HashCode returns the hash the admin must register for a code.
// The website uses the same rule: trim spaces, upper-case, SHA-256, hex.
func HashCode(code string) string {
	sum := sha256.Sum256([]byte(strings.ToUpper(strings.TrimSpace(code))))
	return hex.EncodeToString(sum[:])
}

// --- admin ---

// CreateEvent (admin) creates an open event. codeHashes is a comma-separated
// list of SHA-256 hex hashes of the one-time codes (can be empty and added later).
func CreateEvent(cur realm, title, place, date, codeHashes string) int {
	assertAdmin(cur.Previous().Address())
	title = clean(title, 60)
	if title == "" {
		panic("title required")
	}
	e := &Event{
		ID:        events.Size() + 1,
		Title:     title,
		Place:     clean(place, 60),
		Date:      clean(date, 40),
		Open:      true,
		Codes:     avl.NewTree(),
		Attendees: avl.NewTree(),
		ByBadge:   avl.NewTree(),
	}
	events.Set(pad(e.ID), e)
	addCodes(e, codeHashes)
	chain.Emit("MeetupCreated", "id", strconv.Itoa(e.ID))
	return e.ID
}

// AddCodes (admin) adds more one-time code hashes to an event.
func AddCodes(cur realm, id int, codeHashes string) {
	assertAdmin(cur.Previous().Address())
	addCodes(mustGet(id), codeHashes)
}

// SetOpen (admin) opens or closes check-in for an event.
func SetOpen(cur realm, id int, open bool) {
	assertAdmin(cur.Previous().Address())
	mustGet(id).Open = open
}

func AddAdmin(cur realm, addr address) {
	assertAdmin(cur.Previous().Address())
	admins.Set(addr.String(), true)
}

func RemoveAdmin(cur realm, addr address) {
	caller := cur.Previous().Address()
	assertAdmin(caller)
	if addr == caller {
		panic("cannot remove yourself")
	}
	admins.Remove(addr.String())
}

// --- members ---

// Attend consumes a one-time venue code and gives the caller a badge.
func Attend(cur realm, id int, code string) int {
	caller := cur.Previous().Address()
	if !members.IsMember(caller) {
		panic("register first / 먼저 회원 등록을 해 주세요")
	}
	e := mustGet(id)
	if !e.Open {
		panic("check-in closed / 체크인이 마감되었습니다")
	}
	if e.Attendees.Has(caller.String()) {
		panic("already attended / 이미 참석 확인되었습니다")
	}
	h := HashCode(code)
	v := e.Codes.Get(h)
	if v == nil {
		panic("wrong code / 코드가 올바르지 않습니다")
	}
	if v.(string) != "" {
		panic("code already used / 이미 사용된 코드입니다")
	}
	e.Codes.Set(h, caller.String())
	a := &Attendance{Addr: caller, Badge: e.Attendees.Size() + 1, Joined: time.Now().Unix()}
	e.Attendees.Set(caller.String(), a)
	e.ByBadge.Set(pad(a.Badge), caller)
	list := ""
	if b := badges.Get(caller.String()); b != nil {
		list = b.(string) + ","
	}
	badges.Set(caller.String(), list+strconv.Itoa(id))
	chain.Emit("MeetupAttended", "id", strconv.Itoa(id), "addr", caller.String(), "badge", strconv.Itoa(a.Badge))
	return a.Badge
}

// BadgesOf returns the comma-separated meetup ids attended by addr.
func BadgesOf(addr address) string {
	if b := badges.Get(addr.String()); b != nil {
		return b.(string)
	}
	return ""
}

func Attended(id int, addr address) bool { return mustGet(id).Attendees.Has(addr.String()) }

// CodesLeft returns how many unused codes an event still has.
func CodesLeft(id int) int {
	n := 0
	mustGet(id).Codes.Iterate("", "", func(_ string, v any) bool {
		if v.(string) == "" {
			n++
		}
		return false
	})
	return n
}

// --- render ---

func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "e/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "e/"))
		if err != nil || events.Get(pad(id)) == nil {
			return header("밋업 / Meetup") + "없는 밋업입니다. / Meetup not found.\n"
		}
		return renderEvent(mustGet(id))
	case strings.HasPrefix(path, "u/"):
		addr := address(strings.TrimPrefix(path, "u/"))
		out := header("배지 / Badges") + "`" + addr.String() + "`\n\n"
		ids := BadgesOf(addr)
		if ids == "" {
			return out + "아직 배지가 없습니다. / No badges yet.\n"
		}
		for _, s := range strings.Split(ids, ",") {
			id, _ := strconv.Atoi(s)
			e := mustGet(id)
			a := e.Attendees.Get(addr.String()).(*Attendance)
			out += ufmt.Sprintf("- 🎫 [%s](:e/%d) · 배지 / badge #%d\n", e.Title, e.ID, a.Badge)
		}
		return out
	}
	out := header("밋업 / Meetups")
	out += "> 공식 행사가 아닌 팬 모임입니다. / Fan meetups, not official events.\n\n"
	if events.Size() == 0 {
		return out + "아직 밋업이 없습니다. / No meetups yet.\n"
	}
	events.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*Event)
		state := "체크인 가능 / open"
		if !e.Open {
			state = "마감 / closed"
		}
		out += ufmt.Sprintf("- [%s](:e/%d) · %s · %s · 참석 %d명 / %d attended · %s\n", e.Title, e.ID, e.Date, e.Place, e.Attendees.Size(), e.Attendees.Size(), state)
		return false
	})
	return out
}

func renderEvent(e *Event) string {
	out := header("밋업 / Meetup")
	out += ufmt.Sprintf("## %s\n\n- 일시 / When: %s\n- 장소 / Where: %s\n- 참석 / Attended: %d\n\n### 참석 배지 / Attendance badges\n\n", e.Title, e.Date, e.Place, e.Attendees.Size())
	if e.Attendees.Size() == 0 {
		return out + "아직 참석자가 없습니다. / No attendees yet.\n"
	}
	e.ByBadge.Iterate("", "", func(k string, v any) bool {
		a := v.(address)
		n := members.Nickname(a)
		b, _ := strconv.Atoi(k)
		out += ufmt.Sprintf("- 🎫 #%d %s\n", b, n)
		return false
	})
	return out
}

func header(title string) string {
	return "# Realm Square (렐름 스퀘어) · " + title + "\n\n> 비공식 팬 커뮤니티 · 투자 조언이 아니며 모든 판단은 본인 책임입니다.\n> Unofficial fan community · Not investment advice.\n\n"
}

// --- helpers ---

func addCodes(e *Event, codeHashes string) {
	codeHashes = strings.TrimSpace(codeHashes)
	if codeHashes == "" {
		return
	}
	list := strings.Split(codeHashes, ",")
	if len(list) > maxCodesPerCall {
		panic("too many codes in one call (max 200)")
	}
	for _, h := range list {
		h = strings.ToLower(strings.TrimSpace(h))
		if len(h) != 64 {
			panic("code hash must be 64 hex characters")
		}
		if _, err := hex.DecodeString(h); err != nil {
			panic("code hash must be hex")
		}
		if !e.Codes.Has(h) {
			e.Codes.Set(h, "")
		}
	}
}

func mustGet(id int) *Event {
	v := events.Get(pad(id))
	if v == nil {
		panic("unknown meetup / 없는 밋업입니다")
	}
	return v.(*Event)
}

func assertAdmin(addr address) {
	if !admins.Has(addr.String()) {
		panic("admin only / 관리자만 할 수 있습니다")
	}
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	for _, c := range []string{"\n", "\r", "[", "]", "(", ")", "<", ">", "`", "|"} {
		s = strings.ReplaceAll(s, c, " ")
	}
	if len([]rune(s)) > max {
		s = string([]rune(s)[:max])
	}
	return s
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}
