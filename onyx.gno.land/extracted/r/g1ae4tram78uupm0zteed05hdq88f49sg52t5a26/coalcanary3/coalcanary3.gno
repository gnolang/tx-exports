// Package coalcanary3 (v3 path; same recipe as v2) holds a challenge key nobody is expected to own.
//
// S1 is a secp256k1 public key with no known private key ("nothing up my
// sleeve", NUMS): its x coordinate is sha256("coalmine/canary/S1/"+ctr) for
// the first counter that lands on the curve, with even y (prefix 0x02). The
// realm re-derives it in init() and on demand (VerifyRecipe), so anyone can
// check that nobody chose the point.
//
// Anyone may Fund the escrow. Only a transaction signed by S1's own address
// can Sing: that requires the S1 private key, i.e. solving a discrete log on
// secp256k1. Sing pays the whole escrow to the singer and records the trip
// height, which the production vault reads (TripHeight).
package coalcanary3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/bip32proof"
)

// RecipePrefix is hashed with the decimal counter to get the x coordinate.
const RecipePrefix = "coalmine/canary/S1/"

// secp256k1 field prime p, big-endian.
var fieldP = []byte{
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe, 0xff, 0xff, 0xfc, 0x2f,
}

type fundRec struct {
	from   address
	amount int64
	height int64
}

var (
	s1Ctr  int
	s1Pub  []byte
	s1Addr address

	escrow      int64
	totalFunded int64
	funds       []fundRec

	tripHeight int64
	singer     address
	paidOut    int64
)

func init() {
	ctr, pub, addr := derive()
	s1Ctr, s1Pub, s1Addr = ctr, pub, addr
}

// derive runs the NUMS recipe: the first ctr >= 0 such that
// x = sha256(RecipePrefix + decimal(ctr)) is < p and 0x02||x is a valid
// compressed point (bip32proof decompresses it and derives the address).
func derive() (int, []byte, address) {
	for ctr := 0; ctr < 256; ctr++ {
		x := sha256.Sum256([]byte(RecipePrefix + strconv.Itoa(ctr)))
		if !lessThan(x[:], fieldP) {
			continue
		}
		pub := append([]byte{0x02}, x[:]...)
		if a := bip32proof.AddressFromPub(pub); a != "" {
			return ctr, pub, a
		}
	}
	panic("canary: no NUMS point in 256 tries") // probability ~2^-256
}

func lessThan(a, b []byte) bool {
	for i := range a {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// VerifyRecipe re-runs the NUMS derivation and checks it matches the stored key.
func VerifyRecipe() bool {
	ctr, pub, addr := derive()
	return ctr == s1Ctr && hex.EncodeToString(pub) == hex.EncodeToString(s1Pub) && addr == s1Addr
}

// S1 returns the challenge key: counter, compressed public key (hex), address.
func S1() (int, string, address) { return s1Ctr, hex.EncodeToString(s1Pub), s1Addr }

// TripHeight is 0 until S1 sings; then the block height of the song. Never panics.
func TripHeight() int64 { return tripHeight }

// Demonstrated reports whether S1 has sung (a secp256k1 key with no known
// private key has signed a transaction).
func Demonstrated() bool { return tripHeight > 0 }

// Escrow returns the current bounty in ugnot.
func Escrow() int64 { return escrow }

// Fund adds the attached ugnot to the bounty. Direct user calls only
// (maketx call with -send), so the attached coins really reached this realm.
func Fund(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("Fund: direct user call (maketx call -send) only")
	}
	if tripHeight > 0 {
		panic("Fund: the canary has already sung; the bounty is closed")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("Fund: send a positive amount of ugnot only")
	}
	amt := sent[0].Amount
	escrow += amt
	totalFunded += amt
	funds = append(funds, fundRec{from: cur.Previous().Address(), amount: amt, height: runtime.ChainHeight()})
	chain.Emit("CanaryFund", "from", string(cur.Previous().Address()), "amount", strconv.FormatInt(amt, 10))
}

// Sing can only succeed from S1's own address. It records the trip height and
// pays the whole escrow to the singer.
func Sing(cur realm) {
	caller := cur.Previous().Address()
	if caller != s1Addr {
		panic("Sing: only " + string(s1Addr) + " can sing (that needs the S1 private key)")
	}
	if tripHeight > 0 {
		panic("Sing: already sung at block " + strconv.FormatInt(tripHeight, 10))
	}
	tripHeight = runtime.ChainHeight()
	singer = caller
	amt := escrow
	escrow = 0
	paidOut = amt
	if amt > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.Coins{chain.Coin{Denom: "ugnot", Amount: amt}})
	}
	chain.Emit("CanarySang", "height", strconv.FormatInt(tripHeight, 10), "paid", strconv.FormatInt(amt, 10))
}

func network() string {
	id := runtime.ChainID()
	switch id {
	case "gnoland-1":
		return "MAINNET (" + id + ")"
	case "onyx-1":
		return "TESTNET (" + id + ")"
	}
	return "LOCAL/TEST (" + id + ")"
}

func gnot(u int64) string {
	s := strconv.FormatInt(u%1000000, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	s = strings.TrimRight(s, "0")
	out := strconv.FormatInt(u/1000000, 10)
	if s != "" {
		out += "." + s
	}
	return out + " GNOT"
}

// Render: "" (status page), "ai" (JSON).
func Render(path string) string {
	h := runtime.ChainHeight()
	bank := banker.NewReadonlyBanker().GetCoin(chain.PackageAddress("gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3"), "ugnot")
	if strings.Trim(path, "/") == "ai" {
		return "{\"realm\":\"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3\",\"network\":\"" + network() + "\",\"chain_id\":\"" + runtime.ChainID() +
			"\",\"height\":" + strconv.FormatInt(h, 10) + ",\"s1\":{\"ctr\":" + strconv.Itoa(s1Ctr) + ",\"pub\":\"" + hex.EncodeToString(s1Pub) +
			"\",\"addr\":\"" + string(s1Addr) + "\",\"recipe\":\"x = sha256(\\\"" + RecipePrefix + "\\\" + decimal(ctr)), first ctr with x < p on the curve, pub = 0x02 || x\"}" +
			",\"escrow_ugnot\":" + strconv.FormatInt(escrow, 10) + ",\"total_funded_ugnot\":" + strconv.FormatInt(totalFunded, 10) +
			",\"bank_ugnot\":" + strconv.FormatInt(bank, 10) + ",\"funders\":" + strconv.Itoa(len(funds)) +
			",\"demonstrated\":" + strconv.FormatBool(tripHeight > 0) + ",\"trip_height\":" + strconv.FormatInt(tripHeight, 10) +
			",\"singer\":\"" + string(singer) + "\",\"paid_out_ugnot\":" + strconv.FormatInt(paidOut, 10) + "}"
	}
	if strings.Trim(path, "/") != "" {
		return "# Not found\n\nPaths: `\"\"` and `ai`.\n"
	}
	var b strings.Builder
	b.WriteString("# Coalmine canary\n\nNetwork **" + network() + "** · block " + strconv.FormatInt(h, 10) + " (LIVE)\n\n")
	if tripHeight > 0 {
		b.WriteString("> SUNG at block " + strconv.FormatInt(tripHeight, 10) + " by " + string(singer) + ", paid " + gnot(paidOut) +
			". A secp256k1 key with no known private key has signed. The Coalmine vault treats this as a trip.\n\n")
	} else {
		b.WriteString("Silent. Nobody has signed with S1 (LIVE).\n\n")
	}
	b.WriteString("## S1: a key nobody owns\n\n")
	b.WriteString("- address: `" + string(s1Addr) + "`\n- public key: `" + hex.EncodeToString(s1Pub) + "`\n")
	b.WriteString("- recipe: `x = sha256(\"" + RecipePrefix + "\" + decimal(ctr))`, first ctr whose x is below the field prime and on the curve; key = `02 || x`. Here ctr = " +
		strconv.Itoa(s1Ctr) + ". The realm re-derives this at deploy and in `VerifyRecipe()`.\n\n")
	b.WriteString("## Bounty (LIVE)\n\n- escrow: " + gnot(escrow) + "\n- realm bank balance: " + gnot(bank) + "\n- funded so far: " + gnot(totalFunded) +
		" by " + strconv.Itoa(len(funds)) + " deposits\n\n")
	b.WriteString("Whoever sends `Sing()` from the S1 address takes the escrow. Doing that means computing a private key for a point picked by a hash: a discrete-log break of secp256k1, classical or quantum. Nobody is expected to win; the bounty is a public tripwire.\n\n")
	b.WriteString("Add to the bounty: [$help](/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3$help&func=Fund) (attach ugnot). Machine-readable: [ai](/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3:ai)\n")
	return b.String()
}
