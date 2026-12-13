// Package members is the on-chain member registry of Realm Square,
// an unofficial Korean fan community for gno.land.
//
// A wallet registers itself once with a nickname and a one-time phrase
// issued by the Realm Square website. Because only the owner of the
// address can sign the transaction, this proves wallet ownership, and it
// is the newcomer's first on-chain transaction.
package members

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Member struct {
	Number   int
	Addr     address
	Nickname string
	Telegram string
	Nonce    string
	JoinedAt time.Time
}

var (
	members  = avl.NewTree() // address -> *Member
	byNick   = avl.NewTree() // lower-case nickname -> address
	byNumber = avl.NewTree() // zero-padded number -> address
	nonces   = avl.NewTree() // nonce -> address (each phrase can be used once)
	admins   = avl.NewTree() // address -> true
)

func init() {
	admins.Set(unsafe.OriginCaller().String(), true)
}

// Register adds the calling wallet as a member and returns its member number.
func Register(cur realm, nickname, nonce string) int {
	caller := cur.Previous().Address()
	if members.Has(caller.String()) {
		panic("already registered / 이미 가입한 주소입니다")
	}
	nickname = strings.TrimSpace(nickname)
	assertNickname(nickname)
	assertNonce(nonce)
	if byNick.Has(strings.ToLower(nickname)) {
		panic("nickname taken / 이미 사용 중인 닉네임입니다")
	}
	if nonces.Has(nonce) {
		panic("phrase already used / 이미 사용된 인증 문구입니다")
	}
	m := &Member{
		Number:   members.Size() + 1,
		Addr:     caller,
		Nickname: nickname,
		Nonce:    nonce,
		JoinedAt: time.Now(),
	}
	members.Set(caller.String(), m)
	byNick.Set(strings.ToLower(nickname), caller)
	byNumber.Set(pad(m.Number), caller)
	nonces.Set(nonce, caller)
	chain.Emit("MemberRegistered", "addr", caller.String(), "number", strconv.Itoa(m.Number))
	return m.Number
}

// UpdateProfile changes the caller's nickname and optional Telegram handle.
func UpdateProfile(cur realm, nickname, telegram string) {
	caller := cur.Previous().Address()
	m := mustGet(caller)
	nickname = strings.TrimSpace(nickname)
	telegram = strings.TrimPrefix(strings.TrimSpace(telegram), "@")
	assertNickname(nickname)
	if telegram != "" {
		assertHandle(telegram)
	}
	lower := strings.ToLower(nickname)
	if lower != strings.ToLower(m.Nickname) {
		if byNick.Has(lower) {
			panic("nickname taken / 이미 사용 중인 닉네임입니다")
		}
		byNick.Remove(strings.ToLower(m.Nickname))
		byNick.Set(lower, caller)
	}
	m.Nickname = nickname
	m.Telegram = telegram
	chain.Emit("ProfileUpdated", "addr", caller.String())
}

// IsMember is used by the other Realm Square realms.
func IsMember(addr address) bool { return members.Has(addr.String()) }

// Nickname returns the member nickname, or "" for non-members.
func Nickname(addr address) string {
	m := find(addr)
	if m == nil {
		return ""
	}
	return m.Nickname
}

// NonceOf lets the website check that the wallet used the phrase it issued.
func NonceOf(addr address) string {
	m := find(addr)
	if m == nil {
		return ""
	}
	return m.Nonce
}

func Count() int { return members.Size() }

// --- admin ---

func IsAdmin(addr address) bool { return admins.Has(addr.String()) }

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

// --- render ---

func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		return renderMember(address(strings.TrimPrefix(path, "u/")))
	}
	out := header("회원 / Members")
	out += ufmt.Sprintf("**회원 수 / Members:** %d\n\n", members.Size())
	out += "### 최근 가입 / Newest members\n\n"
	if members.Size() == 0 {
		out += "아직 회원이 없습니다. / No members yet.\n"
		return out
	}
	shown := 0
	byNumber.ReverseIterate("", "", func(_ string, v any) bool {
		m := mustGet(v.(address))
		out += ufmt.Sprintf("- #%d [%s](:u/%s) · %s\n", m.Number, m.Nickname, m.Addr.String(), m.JoinedAt.UTC().Format("2006-01-02"))
		shown++
		return shown >= 20
	})
	return out
}

func renderMember(addr address) string {
	m := find(addr)
	if m == nil {
		return header("회원 / Member") + "등록되지 않은 주소입니다. / Not a member.\n"
	}
	out := header("회원 / Member")
	out += ufmt.Sprintf("## #%d %s\n\n", m.Number, m.Nickname)
	out += ufmt.Sprintf("- 주소 / Address: `%s`\n", m.Addr.String())
	out += ufmt.Sprintf("- 가입 / Joined: %s (UTC)\n", m.JoinedAt.UTC().Format("2006-01-02 15:04"))
	if m.Telegram != "" {
		out += ufmt.Sprintf("- Telegram: @%s\n", m.Telegram)
	}
	return out
}

func header(title string) string {
	return "# Realm Square (렐름 스퀘어) · " + title + "\n\n> 비공식 팬 커뮤니티 · 투자 조언이 아니며 모든 판단은 본인 책임입니다.\n> Unofficial fan community · Not investment advice.\n\n"
}

// --- helpers ---

func find(addr address) *Member {
	v := members.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Member)
}

func mustGet(addr address) *Member {
	m := find(addr)
	if m == nil {
		panic("not a member / 회원이 아닙니다")
	}
	return m
}

func assertAdmin(addr address) {
	if !admins.Has(addr.String()) {
		panic("admin only / 관리자만 할 수 있습니다")
	}
}

func assertNickname(s string) {
	n := len([]rune(s))
	if n < 2 || n > 20 {
		panic("nickname must be 2-20 characters / 닉네임은 2~20자")
	}
	if strings.ContainsAny(s, "[]()<>`*#|\\!_~\n\r\t ") {
		panic("nickname has forbidden characters / 닉네임에 쓸 수 없는 문자가 있습니다")
	}
}

func assertNonce(s string) {
	if len(s) < 6 || len(s) > 64 {
		panic("invalid phrase / 인증 문구가 올바르지 않습니다")
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-') {
			panic("invalid phrase / 인증 문구가 올바르지 않습니다")
		}
	}
}

func assertHandle(s string) {
	if len(s) < 3 || len(s) > 32 {
		panic("invalid telegram handle")
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_') {
			panic("invalid telegram handle")
		}
	}
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}
