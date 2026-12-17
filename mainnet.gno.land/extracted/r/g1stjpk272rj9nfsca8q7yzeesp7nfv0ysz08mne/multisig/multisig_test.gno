package multisig

import (
	"strings"
	"testing"
)

func TestMultisigLifecycle(cur realm, t *testing.T) {
	a := address("g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne")
	b := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	testing.SetRealm(testing.NewUserRealm(a))
	msID := CreateMultisig(cross(cur), "Treasury 2-of-2", a.String()+","+b.String(), 2)
	txID := Propose(cross(cur), msID, "TRANSFER", b.String(), "500000ugnot", "Ops grant")

	testing.SetRealm(testing.NewUserRealm(b))
	Approve(cross(cur), msID, txID)
	res := Execute(cross(cur), msID, txID)
	if !strings.HasPrefix(res, "executed:TRANSFER:") {
		t.Fatalf("unexpected execute result: %s", res)
	}
	if got := Render("json/multisig/1"); !strings.Contains(got, `"executed":true`) {
		t.Fatalf("unexpected render: %s", got)
	}
}
