package egekey

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

// Real key pairs of the EgeKey prototype (public data): the transaction key and the test key.
const (
	devAddr   = "g14ss7whsl45zulyscd3ucjwjfs690n09030ku4e"
	devPub    = "031b556d18565c2c8f2d36dabedb9788222a11e15ef382612b82a73477309c1f35"
	dev2Addr  = "g172zpz67eyy4jcsne0psl4nlfvvntmnt55qef47"
	dev2Pub   = "025d152c4767b3b37e02b1e21cb477f0611d4a3d260857a25de479f794c4611f38"
	ownerAddr = "g1xhu76lewupu25yh2yqgfst5pdfjs6lvhngkm5w"
	evilAddr  = "g1e44qn5vw2dg7wqxny6wxfthw52zffdepxn7px7"
)

func reset() {
	devices = avl.Tree{}
	bySeq = avl.Tree{}
	nActive, nPending, nRevoked = 0, 0, 0
}

func TestPubKeyAddressDerivation(t *testing.T) {
	uassert.Equal(t, "", checkPubKey(devPub, address(devAddr)))
	uassert.Equal(t, "", checkPubKey(dev2Pub, address(dev2Addr)))
	uassert.Equal(t, "public key does not belong to the caller address", checkPubKey(dev2Pub, address(devAddr)))
	uassert.Equal(t, "public key must be lower-case hex", checkPubKey(strings.ToUpper(devPub), address(devAddr)))
	uassert.Equal(t, "public key must be 33 bytes (66 hex characters)", checkPubKey(devPub[:64], address(devAddr)))
	uassert.Equal(t, "public key must be compressed SEC1 (02/03 prefix)", checkPubKey("04"+devPub[2:], address(devAddr)))
}

func TestLifecycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	uassert.NotAborts(t, cur, func() { Register(cross(cur), devPub, ownerAddr, "ESER prototype") })
	uassert.Equal(t, StatusPending, Status(devAddr))
	uassert.Equal(t, address(ownerAddr), OwnerOf(devAddr))
	uassert.Equal(t, devPub, PubKeyOf(devAddr))

	// Duplicate registration.
	uassert.AbortsWithMessage(t, cur, "device already registered", func() {
		Register(cross(cur), devPub, ownerAddr, "again")
	})

	// Only the named owner accepts.
	testing.SetRealm(testing.NewUserRealm(address(evilAddr)))
	testing.SetOriginCaller(address(evilAddr))
	uassert.AbortsWithMessage(t, cur, "only the device owner can accept it", func() { Accept(cross(cur), devAddr) })
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	uassert.AbortsWithMessage(t, cur, "only the device owner can accept it", func() { Accept(cross(cur), devAddr) })
	testing.SetRealm(testing.NewUserRealm(address(ownerAddr)))
	testing.SetOriginCaller(address(ownerAddr))
	uassert.NotAborts(t, cur, func() { Accept(cross(cur), devAddr) })
	uassert.Equal(t, StatusActive, Status(devAddr))
	uassert.AbortsWithMessage(t, cur, "device is not pending", func() { Accept(cross(cur), devAddr) })

	// Others cannot revoke.
	testing.SetRealm(testing.NewUserRealm(address(evilAddr)))
	testing.SetOriginCaller(address(evilAddr))
	uassert.AbortsWithMessage(t, cur, "only the device or its owner can revoke it", func() { Revoke(cross(cur), devAddr) })
	uassert.Equal(t, StatusActive, Status(devAddr))

	// The device revokes itself; for good.
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	uassert.NotAborts(t, cur, func() { Revoke(cross(cur), devAddr) })
	uassert.Equal(t, StatusRevoked, Status(devAddr))
	uassert.AbortsWithMessage(t, cur, "device is already revoked", func() { Revoke(cross(cur), devAddr) })
	uassert.AbortsWithMessage(t, cur, "device already registered", func() {
		Register(cross(cur), devPub, ownerAddr, "back")
	})
	testing.SetRealm(testing.NewUserRealm(address(ownerAddr)))
	testing.SetOriginCaller(address(ownerAddr))
	uassert.AbortsWithMessage(t, cur, "device is not pending", func() { Accept(cross(cur), devAddr) })

	// Owner revokes a pending device.
	testing.SetRealm(testing.NewUserRealm(address(dev2Addr)))
	testing.SetOriginCaller(address(dev2Addr))
	uassert.NotAborts(t, cur, func() { Register(cross(cur), dev2Pub, ownerAddr, "test key") })
	testing.SetRealm(testing.NewUserRealm(address(ownerAddr)))
	testing.SetOriginCaller(address(ownerAddr))
	uassert.NotAborts(t, cur, func() { Revoke(cross(cur), dev2Addr) })
	uassert.Equal(t, StatusRevoked, Status(dev2Addr))

	total, active, pending, revoked := Counts()
	uassert.Equal(t, 2, total)
	uassert.Equal(t, 0, active)
	uassert.Equal(t, 0, pending)
	uassert.Equal(t, 2, revoked)
}

func TestRegisterRejects(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	cases := []struct{ pub, owner, label, msg string }{
		{dev2Pub, ownerAddr, "x", "public key does not belong to the caller address"},
		{devPub, "g1notanaddress", "x", "invalid owner address"},
		{devPub, devAddr, "x", "a device cannot own itself"},
		{devPub, ownerAddr, "", "label must be 1 to 32 characters"},
		{devPub, ownerAddr, strings.Repeat("a", 33), "label must be 1 to 32 characters"},
		{devPub, ownerAddr, "[x](javascript:1)", "label may only use letters, digits, space, - _ ."},
		{devPub, ownerAddr, "a|b", "label may only use letters, digits, space, - _ ."},
	}
	for _, c := range cases {
		uassert.AbortsWithMessage(t, cur, c.msg, func() { Register(cross(cur), c.pub, c.owner, c.label) })
	}
	uassert.Equal(t, "", Status(devAddr))

	// Unknown devices.
	testing.SetRealm(testing.NewUserRealm(address(ownerAddr)))
	testing.SetOriginCaller(address(ownerAddr))
	uassert.AbortsWithMessage(t, cur, "unknown device", func() { Accept(cross(cur), devAddr) })
	uassert.AbortsWithMessage(t, cur, "unknown device", func() { Revoke(cross(cur), devAddr) })
}

func TestCodeRealmsCannotAct(cur realm, t *testing.T) {
	reset()
	// A realm calling in (not a user transaction) cannot register, accept or revoke,
	// whatever address it has.
	// (MsgRun scripts run as gno.land/e/<addr>/run, also a code realm: IsUserCall is false for
	// every non-empty package path. The test API cannot build that realm, so it is not repeated.)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	uassert.AbortsWithMessage(t, cur, "must be called directly by a user transaction (MsgCall)", func() {
		Register(cross(cur), devPub, ownerAddr, "x")
	})
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	uassert.NotAborts(t, cur, func() { Register(cross(cur), devPub, ownerAddr, "ok") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	uassert.AbortsWithMessage(t, cur, "must be called directly by a user transaction (MsgCall)", func() {
		Revoke(cross(cur), devAddr)
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No devices registered yet."))
	testing.SetRealm(testing.NewUserRealm(address(devAddr)))
	testing.SetOriginCaller(address(devAddr))
	uassert.NotAborts(t, cur, func() { Register(cross(cur), devPub, ownerAddr, "ESER_proto.1") })
	home := Render("")
	uassert.True(t, strings.Contains(home, "| 1 | 0 | 1 | 0 |"))
	uassert.True(t, strings.Contains(home, "**Hardware attestation: no.**"))
	uassert.True(t, strings.Contains(home, "(:device/"+devAddr+")"))
	page := Render("device/" + devAddr)
	uassert.True(t, strings.Contains(page, devPub))
	uassert.True(t, strings.Contains(page, "| Status | pending |"))
	uassert.True(t, strings.Contains(Render("device/<script>"), "Unknown device"))
}
