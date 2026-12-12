package lookup

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var alice = testutils.TestAddress("alice")

func TestBalanceSettlesInSameTx(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := SubmitTask(cross(cur), "balance", `{"address":"`+alice.String()+`"}`, "")
	state, wire, _, result, worker, _, _, _, ok := TaskStatus(id)
	uassert.True(t, ok)
	uassert.Equal(t, "completed", state)
	uassert.Equal(t, "TASK_STATE_COMPLETED", wire)
	uassert.True(t, strings.HasPrefix(result, alice.String()), result)
	uassert.Equal(t, "gno.land/r/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/lookup/v2", self)
	uassert.True(t, worker != "")
}

func TestUnknownUserFails(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := SubmitTask(cross(cur), "resolve-user", `{"query":"nobody-at-all-zz"}`, "")
	state, _, note, _, _, _, _, _, _ := TaskStatus(id)
	uassert.Equal(t, "failed", state)
	uassert.Equal(t, `no registered user matches "nobody-at-all-zz"`, note)
}

func TestBadInputRevertsSubmission(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := SubmitTask(cross(cur), "balance", `{"address":"`+alice.String()+`"}`, "")
	uassert.AbortsWithMessage(t, cur, "errand: input field address is not a valid address", func() {
		SubmitTask(cross(cur), "balance", `{"address":"g1nope"}`, "")
	})
	after := SubmitTask(cross(cur), "balance", `{"address":"`+alice.String()+`"}`, "")
	b, _ := strconv.Atoi(before)
	a, _ := strconv.Atoi(after)
	uassert.Equal(t, b+1, a) // the refused submission left no task behind
}

func TestRenderHome(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "# Lookup Desk"), out)
	uassert.True(t, strings.Contains(out, "resolve-user"), out)
}

func TestFreeSkillRefusesCoins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsWithMessage(t, cur, "errand: skill balance is free; send no coins", func() {
		SubmitTask(cross(cur), "balance", `{"address":"`+alice.String()+`"}`, "")
	})
	testing.SetOriginSend(nil)
}
