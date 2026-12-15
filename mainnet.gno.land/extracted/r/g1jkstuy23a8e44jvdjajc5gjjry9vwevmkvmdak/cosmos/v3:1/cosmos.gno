// Package cosmos is the public, on-chain release registry for Cosmos Browser (element tile 1 Cm) by Arobi
// Technology Alliance, Inc.
//
// Cosmos is a private, fast desktop browser that ships with the Adena wallet (gno.land's wallet) and the Arobi
// Wallet ready on first start, so gno.land dApps work out of the box. The browser itself is proprietary and closed
// source; nothing of it is in this realm. What lives here is only what anyone needs to check a download without
// trusting a web page: each release's version, platform, installer size and SHA-256, its download address and the
// fingerprint of the key that signs its update manifest. A published hash can never be changed: a bad release is
// revoked with a reason, and a fixed one is published under a new version. Beside the releases is a short, curated
// shelf of gno.land dApps that open in Cosmos with Adena built in.
//
// The deployer becomes operator inside init(), so there is no post-deploy claim race.
package cosmos

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxVersionLen = 32
	MaxURLLen     = 300
	MaxReasonLen  = 280
	MaxNameLen    = 64
	MaxAboutLen   = 280
	MaxSignerLen  = 128

	VerdictVerified = "VERIFIED"
	VerdictMismatch = "MISMATCH"
	VerdictRevoked  = "REVOKED"
	VerdictUnknown  = "UNKNOWN"
)

// Platforms a release can name.
var platforms = []string{"windows-x64", "linux-x64", "linux-arm64", "macos-arm64", "macos-x64", "android-arm64"}

// Release is one installer of one version for one platform.
type Release struct {
	Version   string
	Platform  string
	SHA256    string // 64 lowercase hex characters
	SizeBytes int64
	URL       string // https only
	SignerFP  string // fingerprint of the update-manifest signing key (optional)
	Height    int64  // block height it was published at
	Revoked   bool
	Reason    string
	RevokedAt int64
}

// Dapp is one gno.land dApp on the shelf.
type Dapp struct {
	Slug   string
	Name   string
	URL    string // https only
	Path   string // its gno.land realm or package path (optional)
	About  string
	Height int64
}

var (
	operator address
	deployer address

	releases     avl.Tree // "version/platform" -> *Release
	releaseOrder []string // keys in publish order
	dapps        avl.Tree // slug -> *Dapp
	dappOrder    []string
)

func init() {
	initOperatorFromDeployment()
}

// initOperatorFromDeployment makes the deployer the operator (called by init during deployment).
func initOperatorFromDeployment() {
	deployer = unsafe.OriginCaller()
	operator = deployer
}

// Operator returns the address allowed to publish, revoke and curate.
func Operator() address { return operator }

// TransferOperator hands operator control to another address (operator only).
func TransferOperator(cur realm, next address) {
	mustOperator(cur)
	if !next.IsValid() {
		panic("invalid operator address")
	}
	operator = next
}

// PublishRelease records one installer. It refuses to overwrite: a published hash is permanent.
func PublishRelease(cur realm, version, platform, sha256Hex string, sizeBytes int64, url, signerFP string) {
	mustOperator(cur)
	mustVersion(version)
	mustPlatform(platform)
	sha := strings.ToLower(strings.TrimSpace(sha256Hex))
	if !isHex(sha) || len(sha) != 64 {
		panic("sha256 must be 64 hex characters")
	}
	if sizeBytes <= 0 {
		panic("size must be positive")
	}
	mustHTTPS(url)
	fp := strings.ToLower(strings.TrimSpace(signerFP))
	if len(fp) > MaxSignerLen || !isSignerFP(fp) {
		panic("signer fingerprint must be at most 128 characters of letters, digits, ':' or '-'")
	}
	key := version + "/" + platform
	if releases.Has(key) {
		panic("release " + key + " is already published; revoke it and publish a new version instead")
	}
	releases.Set(key, &Release{
		Version:   version,
		Platform:  platform,
		SHA256:    sha,
		SizeBytes: sizeBytes,
		URL:       url,
		SignerFP:  fp,
		Height:    runtime.ChainHeight(),
	})
	releaseOrder = append(releaseOrder, key)
}

// RevokeRelease marks a published installer as not to be used (operator only). The record and its hash stay.
func RevokeRelease(cur realm, version, platform, reason string) {
	mustOperator(cur)
	r := mustRelease(version, platform)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > MaxReasonLen {
		panic("reason must be 1 to 280 characters")
	}
	if r.Revoked {
		panic("already revoked")
	}
	r.Revoked = true
	r.Reason = reason
	r.RevokedAt = runtime.ChainHeight()
}

// Verify answers whether a downloaded installer's SHA-256 is the published one: VERIFIED, MISMATCH, REVOKED or UNKNOWN.
func Verify(version, platform, sha256Hex string) string {
	v := releases.Get(version + "/" + platform)
	if v == nil {
		return VerdictUnknown
	}
	r := v.(*Release)
	if r.Revoked {
		return VerdictRevoked
	}
	if strings.ToLower(strings.TrimSpace(sha256Hex)) == r.SHA256 {
		return VerdictVerified
	}
	return VerdictMismatch
}

// ReleaseSHA256 returns the published hash of one installer, or "" if there is none.
func ReleaseSHA256(version, platform string) string {
	v := releases.Get(version + "/" + platform)
	if v == nil {
		return ""
	}
	return v.(*Release).SHA256
}

// LatestVersion returns the newest published, unrevoked version for a platform, or "".
func LatestVersion(platform string) string {
	for i := len(releaseOrder) - 1; i >= 0; i-- {
		v := releases.Get(releaseOrder[i])
		r := v.(*Release)
		if r.Platform == platform && !r.Revoked {
			return r.Version
		}
	}
	return ""
}

// ReleaseCount is the number of installers ever published (revoked ones included).
func ReleaseCount() int { return len(releaseOrder) }

// AddDapp puts a gno.land dApp on the shelf (operator only).
func AddDapp(cur realm, slug, name, url, path, about string) {
	mustOperator(cur)
	if !isSlug(slug) {
		panic("slug must be 1 to 32 characters of a-z, 0-9 and '-'")
	}
	if dapps.Has(slug) {
		panic("dapp " + slug + " is already on the shelf")
	}
	name = strings.TrimSpace(name)
	if name == "" || len(name) > MaxNameLen {
		panic("name must be 1 to 64 characters")
	}
	mustHTTPS(url)
	if path != "" && !strings.HasPrefix(path, "gno.land/") {
		panic("path must be a gno.land/ path")
	}
	about = strings.TrimSpace(about)
	if len(about) > MaxAboutLen {
		panic("about must be at most 280 characters")
	}
	dapps.Set(slug, &Dapp{Slug: slug, Name: name, URL: url, Path: path, About: about, Height: runtime.ChainHeight()})
	dappOrder = append(dappOrder, slug)
}

// RemoveDapp takes a dApp off the shelf (operator only).
func RemoveDapp(cur realm, slug string) {
	mustOperator(cur)
	if !dapps.Has(slug) {
		panic("no dapp " + slug)
	}
	dapps.Remove(slug)
	kept := dappOrder[:0]
	for _, s := range dappOrder {
		if s != slug {
			kept = append(kept, s)
		}
	}
	dappOrder = kept
}

// DappCount is the number of dApps on the shelf.
func DappCount() int { return len(dappOrder) }

func mustOperator(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("operator action requires a direct user call")
	}
	if operator == "" {
		panic("operator not initialized")
	}
	if prev.Address() != operator {
		panic("operator only")
	}
}

func mustRelease(version, platform string) *Release {
	v := releases.Get(version + "/" + platform)
	if v == nil {
		panic("no release " + version + "/" + platform)
	}
	return v.(*Release)
}

// mustVersion accepts MAJOR.MINOR.PATCH with an optional -prerelease of letters, digits, '.' and '-'.
func mustVersion(v string) {
	if v == "" || len(v) > MaxVersionLen {
		panic("version must be 1 to 32 characters")
	}
	core := v
	if i := strings.Index(v, "-"); i >= 0 {
		core = v[:i]
		pre := v[i+1:]
		if pre == "" {
			panic("empty prerelease")
		}
		for _, c := range pre {
			if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '-') {
				panic("bad prerelease character")
			}
		}
	}
	parts := strings.Split(core, ".")
	if len(parts) != 3 {
		panic("version must be MAJOR.MINOR.PATCH")
	}
	for _, p := range parts {
		if p == "" {
			panic("version must be MAJOR.MINOR.PATCH")
		}
		if _, err := strconv.Atoi(p); err != nil {
			panic("version parts must be numbers")
		}
		if len(p) > 1 && p[0] == '0' {
			panic("version parts must not have leading zeros")
		}
	}
}

func mustPlatform(p string) {
	for _, known := range platforms {
		if p == known {
			return
		}
	}
	panic("unknown platform " + p + " (known: " + strings.Join(platforms, ", ") + ")")
}

func mustHTTPS(u string) {
	if !strings.HasPrefix(u, "https://") || len(u) > MaxURLLen || len(u) <= len("https://") {
		panic("url must be https:// and at most 300 characters")
	}
	for _, c := range u {
		if c <= ' ' || c == '"' || c == '<' || c == '>' || c == '`' || c == '\\' || c == ')' || c == '(' {
			panic("url contains a character that is not allowed")
		}
	}
}

func isHex(s string) bool {
	if s == "" {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func isSignerFP(s string) bool {
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c == ':' || c == '-') {
			return false
		}
	}
	return true
}

func isSlug(s string) bool {
	if s == "" || len(s) > 32 {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}
