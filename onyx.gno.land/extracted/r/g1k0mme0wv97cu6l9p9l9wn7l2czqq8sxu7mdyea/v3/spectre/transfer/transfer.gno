// Package transfer is the ICS20 realm: ibc-go v10's fungible token transfer
// v2 application on port "transfer", speaking the application/x-solidity-abi
// payload of Spectre's Solidity ICS20Transfer.
//
// gno-native ugnot is escrowed on send (per source client) and released when
// it comes back; a foreign denom received on client C is the voucher of trace
// path "transfer/C/<denom>", a GRC20 token named after ibc-go's voucher denom
// "ibc/<SHA256(path) in upper hex>", minted on receive and burned when it is
// sent back over C. A GRC20 registered in gno.land/r/nt/grc20reg/v0 travels
// under its registry key "<token realm path>.<SYMBOL>" as denom: pulled from
// the sender with the token's TransferFrom (the sender first approves this
// realm's address), escrowed per source client and released when its Ethereum
// voucher comes back. An error acknowledgement or a timeout refunds the sender.
package transfer

import (
	"bytes"
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"math"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ibc"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/router"
)

const (
	Port        = "transfer"
	Version     = "ics20-1"
	Encoding    = "application/x-solidity-abi"
	NativeDenom = "ugnot"

	// ibc-go's limits on FungibleTokenPacketData fields.
	MaximumReceiverLength = 2048
	MaximumMemoLength     = 32768

	routerPath = "gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/router"
)

// SuccessAck is ibc-go's ICS20 success acknowledgement, the exact bytes
// Spectre's Solidity ICS20Transfer writes and expects.
var SuccessAck = []byte(`{"result":"AQ=="}`)

type voucher struct {
	Path   string // full trace path, e.g. "transfer/spectre-0/0xabc…"
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
}

// App implements ibc.App.
type App struct{}

var (
	app           = &App{}
	vouchers      = map[string]*voucher{} // ibc denom -> voucher
	escrowed      = map[string]int64{}    // client id -> ugnot escrowed by packets sent on it
	nextTokenID   seqid.ID
	escrowedGRC20 = map[string]int64{} // grc20Escrow(client id, grc20reg key) -> escrowed by packets sent on it
)

func init(cur realm) {
	router.RegisterApp(cross(cur), Port, app)
}

// IBCDenom is ibc-go's voucher denom for a full trace path.
func IBCDenom(path string) string {
	h := sha256.Sum256([]byte(path))
	return "ibc/" + strings.ToUpper(hex.EncodeToString(h[:]))
}

// Transfer sends amount of denom to receiver on the counterparty of
// sourceClient (ibc-go MsgTransfer). denom is "ugnot", sent with the call
// (exactly amount ugnot and nothing else), a voucher's ibc denom, burned from
// the caller, or a GRC20's grc20reg key, pulled from the caller with
// TransferFrom (approve this realm's address first). Only a direct user call
// (MsgCall) may transfer. Returns the packet sequence.
func Transfer(cur realm, denom string, amount int64, receiver, sourceClient string, timeoutTimestamp uint64, memo string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("transfer must be a direct user call")
	}
	if amount <= 0 {
		panic("amount must be strictly positive")
	}
	if strings.TrimSpace(receiver) == "" || len(receiver) > MaximumReceiverLength {
		panic("invalid receiver")
	}
	if len(memo) > MaximumMemoLength {
		panic("memo too long")
	}
	sender := cur.Previous().Address()
	sent := unsafe.OriginSend()
	path := denom
	if denom == NativeDenom {
		if len(sent) != 1 || sent.AmountOf(NativeDenom) != amount {
			panic("send exactly the amount in ugnot with the call")
		}
		escrowed[sourceClient] += amount
	} else if len(sent) != 0 {
		panic("send no coins with a voucher or GRC20 transfer")
	} else if tok := grc20reg.Get(denom); tok != nil {
		check(tok.RealmTeller(0, cur).TransferFrom(0, cur, sender, cur.Address(), amount))
		escrowedGRC20[grc20Escrow(sourceClient, denom)] += amount
	} else {
		v, ok := vouchers[denom]
		if !ok {
			panic("unknown denom " + denom)
		}
		// shortcut: vouchers only go back to their source; forwarding them (escrow
		// on a third client) is not supported, add it with multi-hop routes.
		if _, back := trimHop(v.Path, sourceClient); !back {
			panic("voucher " + denom + " can only be sent back over its source client")
		}
		check(v.ledger.Burn(sender, amount))
		path = v.Path
	}
	data := PacketData{path, string(sender), receiver, amount, memo}
	return router.SendPacket(cross(cur), sourceClient, timeoutTimestamp,
		ibc.Payload{Port, Port, Version, Encoding, data.Encode()})
}

// BalanceOf returns owner's balance of the voucher with ibc denom denom.
func BalanceOf(denom string, owner address) int64 {
	v, ok := vouchers[denom]
	if !ok {
		return 0
	}
	return v.Token.BalanceOf(owner)
}

// DenomPath returns the full trace path of a voucher's ibc denom ("" if unknown).
func DenomPath(denom string) string {
	if v, ok := vouchers[denom]; ok {
		return v.Path
	}
	return ""
}

// Escrowed returns the ugnot escrowed for packets sent on clientID.
func Escrowed(clientID string) int64 { return escrowed[clientID] }

// EscrowedGRC20 returns the GRC20 with grc20reg key tokenKey escrowed for
// packets sent on clientID.
func EscrowedGRC20(clientID, tokenKey string) int64 {
	return escrowedGRC20[grc20Escrow(clientID, tokenKey)]
}

// Neither a client id nor a registry key holds a newline.
func grc20Escrow(clientID, tokenKey string) string { return clientID + "\n" + tokenKey }

// unescrowGRC20 pays amount of the GRC20 with grc20reg key key to `to` out of
// clientID's escrow, changing nothing on error.
func unescrowGRC20(cur realm, clientID, key string, to address, amount int64) error {
	tok := grc20reg.Get(key)
	if tok == nil {
		return errors.New("unknown denom " + key)
	}
	ek := grc20Escrow(clientID, key)
	if escrowedGRC20[ek] < amount {
		return errors.New("insufficient escrow")
	}
	if err := tok.RealmTeller(0, cur).Transfer(0, cur, to, amount); err != nil {
		return err
	}
	escrowedGRC20[ek] -= amount
	return nil
}

func assertRouter(cur realm) {
	if cur.Previous().PkgPath() != routerPath {
		panic("caller is not the router")
	}
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// trimHop strips "transfer/<clientID>/" from a denom path, reporting whether
// it was there with a non-empty rest (Solidity ICS20Lib.hasDenomPrefix).
func trimHop(path, clientID string) (string, bool) {
	prefix := Port + "/" + clientID + "/"
	if len(path) <= len(prefix) || !strings.HasPrefix(path, prefix) {
		return "", false
	}
	return path[len(prefix):], true
}

func (*App) OnRecvPacket(cur realm, src, dst string, seq uint64, payload ibc.Payload, relayer address) ibc.RecvResult {
	assertRouter(cur)
	if err := recv(cur, src, dst, payload); err != nil {
		chain.Emit("fungible_token_packet", "success", "false", "error", err.Error())
		return ibc.RecvResult{Status: ibc.RecvFailure}
	}
	return ibc.RecvResult{Status: ibc.RecvSuccess, Acknowledgement: SuccessAck}
}

// recv validates everything before it changes any state: a failed receive
// must leave the realm untouched (the router cannot roll it back).
func recv(cur realm, src, dst string, pl ibc.Payload) error {
	if pl.SourcePort != Port || pl.DestinationPort != Port {
		return errors.New("invalid port")
	}
	if pl.Version != Version || pl.Encoding != Encoding {
		return errors.New("unsupported version or encoding")
	}
	d, err := DecodePacketData(pl.Value)
	if err != nil {
		return err
	}
	if d.Amount <= 0 || strings.TrimSpace(d.Sender) == "" || strings.TrimSpace(d.Denom) == "" {
		return errors.New("invalid packet data")
	}
	receiver := address(d.Receiver)
	if !receiver.IsValid() {
		return errors.New("invalid receiver " + d.Receiver)
	}

	if base, back := trimHop(d.Denom, src); back {
		// shortcut: ugnot and GRC20s are the only tokens gno sends out unburned,
		// so only they can return; add escrowed vouchers with forwarding.
		if base != NativeDenom {
			return unescrowGRC20(cur, dst, base, receiver, d.Amount)
		}
		if escrowed[dst] < d.Amount {
			return errors.New("insufficient escrow")
		}
		escrowed[dst] -= d.Amount
		send(cur, receiver, d.Amount)
		return nil
	}

	path := Port + "/" + dst + "/" + d.Denom
	v, ok := vouchers[IBCDenom(path)]
	if ok && d.Amount > math.MaxInt64-v.Token.TotalSupply() {
		return errors.New("voucher supply overflow")
	}
	if !ok {
		v = newVoucher(cur, path)
	}
	check(v.ledger.Mint(receiver, d.Amount))
	return nil
}

func newVoucher(cur realm, path string) *voucher {
	denom := IBCDenom(path)
	tok, ledger := grc20.NewToken(denom[:grc20.MaxNameLen], "IBC", 0, nextTokenID.Next(), cur)
	v := &voucher{path, tok, ledger}
	vouchers[denom] = v
	return v
}

func send(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{NativeDenom, amount}})
}

// OnAcknowledgementPacket refunds on ibc-go's error acknowledgement (the
// router passes it for any failed receive); like ibc-go v2 it rejects any
// acknowledgement that is neither that nor the success acknowledgement.
func (*App) OnAcknowledgementPacket(cur realm, src, dst string, seq uint64, ack []byte, payload ibc.Payload, relayer address) error {
	assertRouter(cur)
	if bytes.Equal(ack, SuccessAck) {
		return nil
	}
	if !bytes.Equal(ack, ibc.ErrorAcknowledgement()) {
		return errors.New("cannot pass in a custom error acknowledgement with IBC v2")
	}
	return refund(cur, src, payload)
}

func (*App) OnTimeoutPacket(cur realm, src, dst string, seq uint64, payload ibc.Payload, relayer address) error {
	assertRouter(cur)
	return refund(cur, src, payload)
}

// refund undoes Transfer for a packet this realm sent on src.
func refund(cur realm, src string, pl ibc.Payload) error {
	d, err := DecodePacketData(pl.Value)
	if err != nil {
		return err
	}
	sender := address(d.Sender)
	if !sender.IsValid() || d.Amount <= 0 {
		return errors.New("invalid packet data")
	}
	if d.Denom == NativeDenom {
		if escrowed[src] < d.Amount {
			return errors.New("insufficient escrow")
		}
		escrowed[src] -= d.Amount
		send(cur, sender, d.Amount)
		return nil
	}
	if v, ok := vouchers[IBCDenom(d.Denom)]; ok {
		return v.ledger.Mint(sender, d.Amount)
	}
	return unescrowGRC20(cur, src, d.Denom, sender, d.Amount)
}
