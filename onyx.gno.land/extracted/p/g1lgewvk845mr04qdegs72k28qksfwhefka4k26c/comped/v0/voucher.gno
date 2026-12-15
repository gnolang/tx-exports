package comped

import (
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
)

// Voucher binds one hashed identity (a login, GitHub, Discord or email check
// done by the project) to one address, signed by the project's voucher key.
// Caps count per identity, so one person with many addresses shares one
// allowance.
type Voucher struct {
	Identity string  // e.g. sha256 hex of "github:12345" with a project salt
	User     address // the address the voucher was issued to
	Expires  int64   // unix seconds
	Sig      []byte  // ed25519 signature over VoucherMessage
}

// VoucherMessage is the exact byte string the voucher key signs. realmPath
// stops a voucher for one project from being used at another.
func VoucherMessage(realmPath, identity string, user address, expires int64) []byte {
	return []byte("comped/v0|" + realmPath + "|" + identity + "|" + user.String() + "|" + strconv.FormatInt(expires, 10))
}

// ParseVoucher builds a voucher from call arguments. sigHex is the signature
// in hex. An empty identity means no voucher was given.
func ParseVoucher(identity string, user address, expires int64, sigHex string) (*Voucher, error) {
	if identity == "" {
		return nil, nil
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		return nil, err
	}
	return &Voucher{Identity: identity, User: user, Expires: expires, Sig: sig}, nil
}

// verifyVoucher checks a voucher for one request. pubKey is the raw 32-byte
// ed25519 key of the project's voucher signer.
func verifyVoucher(v *Voucher, pubKey []byte, realmPath string, user address, nowUnix int64) *Refusal {
	if len(pubKey) != 32 {
		return refuse(CodeVoucherInvalid, "voucher", "no voucher key set")
	}
	if v.User != user {
		return refuse(CodeVoucherMismatch, "voucher", "issued to another address")
	}
	if v.Expires <= nowUnix {
		return refuse(CodeVoucherExpired, "voucher", "")
	}
	if len(v.Identity) == 0 || len(v.Identity) > 128 {
		return refuse(CodeVoucherInvalid, "voucher", "bad identity")
	}
	if !ed25519.Verify(pubKey, VoucherMessage(realmPath, v.Identity, user, v.Expires), v.Sig) {
		return refuse(CodeVoucherInvalid, "voucher", "bad signature")
	}
	return nil
}
