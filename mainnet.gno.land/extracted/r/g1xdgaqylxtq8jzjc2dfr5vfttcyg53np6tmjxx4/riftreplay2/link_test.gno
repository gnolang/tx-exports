package riftreplay2

import "testing"

const (
	lkOwner = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	lkOther = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
	lkPhone = "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"
	lkPhon2 = "g1manfred47kzduec920z88wfr64ylksmdcedlf5"
)

func lkReset() {
	delegates = map[string]string{}
	phones = map[string]string{}
}

func TestLinkResolveUnlink(t *testing.T) {
	lkReset()
	if resolve(lkPhone) != lkPhone {
		t.Fatal("unlinked key resolves to itself")
	}
	if err := link(lkOwner, lkPhone); err != nil {
		t.Fatal(err)
	}
	if resolve(lkPhone) != lkOwner || !isPhone(lkPhone) || isPhone(lkOwner) {
		t.Fatal("phone must act as owner")
	}
	if OwnerOf(lkPhone) != lkOwner || PhoneOf(lkOwner) != lkPhone {
		t.Fatal("queries")
	}
	if err := link(lkOwner, lkPhon2); err != nil {
		t.Fatal(err)
	}
	if resolve(lkPhone) != lkPhone || resolve(lkPhon2) != lkOwner {
		t.Fatal("relinking replaces the old phone")
	}
	unlink(lkOwner)
	if resolve(lkPhon2) != lkPhon2 || PhoneOf(lkOwner) != "" {
		t.Fatal("unlink clears")
	}
}

func TestLinkRules(t *testing.T) {
	lkReset()
	if link(lkOwner, "abc") != ErrBadPhone || link(lkOwner, "G1JG8MTUTU9KHHFWC4NXMUHCPFTF0PAJDHFVSQF5") != ErrBadPhone {
		t.Fatal("bad address must fail")
	}
	if link(lkOwner, lkOwner) != ErrLinkSelf {
		t.Fatal("self link must fail")
	}
	if err := link(lkOwner, lkPhone); err != nil {
		t.Fatal(err)
	}
	if link(lkOther, lkPhone) != ErrPhoneTaken {
		t.Fatal("a linked phone cannot be taken by another wallet")
	}
	if link(lkPhone, lkPhon2) != ErrLinkChain {
		t.Fatal("a phone key cannot link another key")
	}
	if link(lkOther, lkOwner) != ErrLinkChain {
		t.Fatal("an owner wallet cannot become a phone key")
	}
	if err := link(lkOwner, lkPhone); err != nil {
		t.Fatal("linking the same phone again is fine")
	}
}
