package riftreplay2

// 휴대폰 대리 서명 (폰 전용 열쇠).
// 지갑 주인이 Link(폰 주소)를 한 번 서명해 두면, 그 폰 열쇠가 보낸 호출은 주인의 계정으로 처리됩니다.
// 폰 열쇠는 출금(Withdraw)을 할 수 없고, 주인은 언제든 Unlink로 끊을 수 있습니다.

import (
	"chain/runtime"
	"errors"
)

var (
	ErrBadPhone   = errors.New("phone address must be a g1 address")
	ErrPhoneTaken = errors.New("this phone key is already linked to another wallet")
	ErrLinkSelf   = errors.New("a wallet cannot link itself")
	ErrLinkChain  = errors.New("a phone key cannot link, and an owner wallet cannot be a phone key")
	ErrPhoneOnly  = errors.New("phone keys cannot do this: use the owner wallet")
)

var (
	delegates = map[string]string{} // 폰 주소 → 주인 주소
	phones    = map[string]string{} // 주인 주소 → 폰 주소 (주인당 1개)
)

func validAddr(a string) bool {
	if len(a) != 40 || a[0] != 'g' || a[1] != '1' {
		return false
	}
	for _, c := range a[2:] {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

func link(owner, phone string) error {
	if !validAddr(phone) {
		return ErrBadPhone
	}
	if owner == phone {
		return ErrLinkSelf
	}
	if _, ok := delegates[owner]; ok {
		return ErrLinkChain
	}
	if _, ok := phones[phone]; ok {
		return ErrLinkChain
	}
	if o, ok := delegates[phone]; ok && o != owner {
		return ErrPhoneTaken
	}
	if old, ok := phones[owner]; ok {
		delete(delegates, old)
	}
	delegates[phone] = owner
	phones[owner] = phone
	return nil
}

func unlink(owner string) {
	if old, ok := phones[owner]; ok {
		delete(delegates, old)
		delete(phones, owner)
	}
}

// resolve: 폰 열쇠면 주인 주소, 아니면 그대로.
func resolve(a string) string {
	if o, ok := delegates[a]; ok {
		return o
	}
	return a
}

func isPhone(a string) bool {
	_, ok := delegates[a]
	return ok
}

// direct: 실제로 서명한 주소 (대리 해석 없음).
func direct(cur realm) string { return cur.Previous().Address().String() }

// Link: 지갑 주인이 폰 열쇠 주소를 대리로 등록 (주인당 1개, 다시 부르면 교체).
func Link(cur realm, phone string) {
	runtime.AssertOriginCall()
	if err := link(direct(cur), phone); err != nil {
		panic(err.Error())
	}
}

// Unlink: 지갑 주인이 폰 대리를 끊음.
func Unlink(cur realm) {
	runtime.AssertOriginCall()
	unlink(direct(cur))
}

// OwnerOf: 폰 주소의 주인 (없으면 빈 문자열)
func OwnerOf(phone string) string { return delegates[phone] }

// PhoneOf: 주인의 폰 주소 (없으면 빈 문자열)
func PhoneOf(owner string) string { return phones[owner] }
