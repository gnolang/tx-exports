// Package vouchpool8 is a social escrow realm.
//
//   - A person posts a need, with a proof link.
//   - One donor at a time locks ugnot on that post and picks a vouch
//     threshold. The next deposit is accepted only after the current one has
//     been released or has expired. Because each new threshold must be above
//     the current vouch count, no two deposits ever share a threshold.
//   - A post takes at most 2 released deposits. After the second release the
//     post closes by itself.
//   - Only addresses marked eligible by the verifier (Telegram account of at
//     least 4 years, checked off-chain) can vouch.
//   - When a post's vouch count reaches the deposit's threshold, that deposit
//     is released to the author and the donor earns points.
//   - When a deposit is released, 2% of it goes to the app's treasury address
//     and the author receives the rest. Reclaimed deposits pay no fee.
//   - A deposit is locked for 7 days. After that it can no longer be released
//     and the donor can reclaim it. A reclaimed deposit does not use up one of
//     the post's 2 slots.
//   - A post must commit to the SHA-256 hash of its proof document. The hash
//     never changes, and the proof link can only be edited until the post
//     gets its first vouch or deposit.
//   - Donors on a post and eligible vouchers can flag it. Two flags freeze the
//     post: nothing is released, and donors can reclaim their deposits early.
package vouchpool8

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	Denom               = "ugnot"
	MinDeposit          = int64(1000000) // 1 GNOT
	FeeBps              = int64(200)     // the app's share of a released deposit: 200 of 10000 = 2%
	ExpirySeconds       = int64(7 * 24 * 60 * 60)
	MaxThreshold        = 100
	MaxReleasedDeposits = 2 // a post closes after its second released deposit
	MaxTitleLen         = 120
	MaxBodyLen          = 2000
	MaxAppealLen        = 300 // characters in an appeal reason
	MaxNameLen          = 80
	MaxContactLen       = 120
	MaxGoal             = int64(1000000) * MinDeposit // 1,000,000 GNOT
	MaxProofLen         = 500
	FlagsToFreeze       = 2 // flags that freeze a post
	statusActive        = 0
	statusReleased      = 1
	statusReclaimed     = 2
)

type DepositRecord struct {
	ID        int
	Donor     address
	Amount    int64
	Threshold int
	CreatedAt int64
	Status    int
	Fee       int64 // the app's share, set when the deposit is released
}

type Post struct {
	ID        int
	Author    address
	Title     string
	Body      string
	Name      string // the author's name, shown to vouchers and donors
	Contact   string // an email address or phone number, shown to vouchers and donors
	Goal      int64  // ugnot the author needs in total
	Proof     string // link or description; editable only until the post is locked
	ProofHash string // SHA-256 of the proof document, 64 lowercase hex, never changes
	CreatedAt int64
	Vouches   int
	Vouchers  map[string]bool
	Deposits  []*DepositRecord
	Closed    bool
	Flaggers  map[string]bool
	Flags     int
	Frozen    bool

	AppealState    int    // appealNone, appealPending, appealUpheld or appealDenied
	AppealReason   string // the author's reason, up to MaxAppealLen characters
	ClosedByFreeze bool   // closed because every deposit was reclaimed from a frozen post
}

const (
	appealNone = iota
	appealPending
	appealUpheld
	appealDenied
)

var (
	verifier address
	treasury address // receives the app's fee on every release
	feesPaid int64   // total fees sent to the treasury so far
	posts    []*Post
	eligible = map[string]bool{}
	holderOf = map[string]string{} // keyed hash of a Telegram ID -> voucher address
	hashOf   = map[string]string{} // voucher address -> keyed hash of a Telegram ID
	points   = map[string]int64{}
	openPost = map[string]int{} // author -> id of their open post
)

func init() {
	// The deployer is the first verifier. Change it with SetVerifier.
	verifier = unsafe.OriginCaller()
	// The deployer is also the first treasury. Change it with SetTreasury.
	treasury = unsafe.OriginCaller()
}

// SetTreasury changes where the app's fee is sent. Only the current treasury
// address can do this.
func SetTreasury(cur realm, newTreasury address) {
	if cur.Previous().Address() != treasury {
		panic("only the treasury address can do this")
	}
	if !newTreasury.IsValid() {
		panic("invalid address")
	}
	treasury = newTreasury
	chain.Emit("TreasuryChanged", "treasury", newTreasury.String())
}

// ---------------------------------------------------------------- verifier

// SetVerifier hands the verifier role to another address.
func SetVerifier(cur realm, newVerifier address) {
	if cur.Previous().Address() != verifier {
		panic("only the verifier can do this")
	}
	if !newVerifier.IsValid() {
		panic("invalid address")
	}
	verifier = newVerifier
	chain.Emit("VerifierChanged", "verifier", newVerifier.String())
}

// MarkEligible records that the off-chain check passed for this address.
//
// idHash identifies the person behind the address: a keyed hash (HMAC-SHA256,
// 64 lowercase hex characters) of their Telegram ID, made by the verifier with
// a secret. The realm never sees the Telegram ID. One idHash can be linked to
// one address, and one address to one idHash, so a person cannot collect
// several voucher addresses. Calling it again with the same pair does nothing.
func MarkEligible(cur realm, voucher address, idHash string) {
	if cur.Previous().Address() != verifier {
		panic("only the verifier can do this")
	}
	if !voucher.IsValid() {
		panic("invalid address")
	}
	if !validHash(idHash) {
		panic("idHash must be 64 lowercase hex characters")
	}
	key := voucher.String()
	if msg := link(holderOf, hashOf, key, idHash); msg != "" {
		panic(msg)
	}
	eligible[key] = true
	chain.Emit("VoucherEligible", "voucher", key)
}

// RevokeEligible removes an address from the eligible set and frees its
// Telegram link, so the same person can be linked to a new address, for
// example after losing a key.
func RevokeEligible(cur realm, voucher address) {
	if cur.Previous().Address() != verifier {
		panic("only the verifier can do this")
	}
	key := voucher.String()
	unlink(holderOf, hashOf, key)
	delete(eligible, key)
	chain.Emit("VoucherRevoked", "voucher", key)
}

// ------------------------------------------------------------------- posts

// CreatePost publishes a need. proof is a link or short description. proofHash
// is the SHA-256 of the proof document (64 lowercase hex characters), made by
// the website in the author's browser. It is stored for good, so a voucher can
// check the document they were shown against it. An author can have one open
// post at a time.
func CreatePost(cur realm, title, body, proof, proofHash, name, contact string, goal int64) int {
	author := cur.Previous().Address()
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("title must be 1-" + strconv.Itoa(MaxTitleLen) + " characters")
	}
	if len(body) == 0 || len(body) > MaxBodyLen {
		panic("body must be 1-" + strconv.Itoa(MaxBodyLen) + " characters")
	}
	if len(proof) == 0 || len(proof) > MaxProofLen {
		panic("proof is required (1-" + strconv.Itoa(MaxProofLen) + " characters)")
	}
	if !validHash(proofHash) {
		panic("proofHash must be the SHA-256 of the proof document: 64 lowercase hex characters")
	}
	if len(name) == 0 || len(name) > MaxNameLen {
		panic("name is required (1-" + strconv.Itoa(MaxNameLen) + " characters)")
	}
	if len(contact) > MaxContactLen || !validContact(contact) {
		panic("contact must be an email address or a phone number (up to " + strconv.Itoa(MaxContactLen) + " characters)")
	}
	if goal < MinDeposit || goal > MaxGoal {
		panic("goal must be between 1 GNOT and 1000000 GNOT, in ugnot")
	}
	if _, ok := openPost[author.String()]; ok {
		panic("you already have an open post")
	}
	id := len(posts)
	posts = append(posts, &Post{
		ID:        id,
		Author:    author,
		Title:     title,
		Body:      body,
		Proof:     proof,
		ProofHash: proofHash,
		Name:      name,
		Contact:   contact,
		Goal:      goal,
		CreatedAt: time.Now().Unix(),
		Vouchers:  map[string]bool{},
		Flaggers:  map[string]bool{},
	})
	openPost[author.String()] = id
	chain.Emit("PostCreated", "id", strconv.Itoa(id), "author", author.String())
	return id
}

// UpdateProof lets the author fix the proof link, for example a broken URL.
// It only works until the post gets its first vouch or deposit. The proof hash
// can never be changed.
func UpdateProof(cur realm, postID int, proof string) {
	p := mustPost(postID)
	if cur.Previous().Address() != p.Author {
		panic("only the author can edit the proof")
	}
	if p.Closed {
		panic("post is closed")
	}
	if proofLocked(p) {
		panic("the proof is locked: this post already has a vouch or a deposit")
	}
	if len(proof) == 0 || len(proof) > MaxProofLen {
		panic("proof is required (1-" + strconv.Itoa(MaxProofLen) + " characters)")
	}
	p.Proof = proof
	chain.Emit("ProofUpdated", "id", strconv.Itoa(postID))
}

// ClosePost lets the author close their post once no deposit is still active.
func ClosePost(cur realm, postID int) {
	p := mustPost(postID)
	if cur.Previous().Address() != p.Author {
		panic("only the author can close this post")
	}
	if p.Closed {
		panic("already closed")
	}
	if activeCount(p) > 0 {
		panic("active deposits remain: wait for release or let donors reclaim")
	}
	p.Closed = true
	delete(openPost, p.Author.String())
	chain.Emit("PostClosed", "id", strconv.Itoa(postID))
}

// ---------------------------------------------------------------- deposits

// Deposit locks the ugnot sent with this call on a post. The deposit is
// released to the author when the post reaches `threshold` vouches. Only one
// deposit can wait on a post at a time, and a post takes at most 2 released
// deposits. Send coins with the transaction, for example -send "2000000ugnot".
func Deposit(cur realm, postID int, threshold int) int {
	runtime.AssertOriginCall()
	donor := cur.Previous().Address()
	p := mustPost(postID)

	now := time.Now().Unix()
	if msg := fundingBlock(p, now); msg != "" {
		panic(msg)
	}
	if donor == p.Author {
		panic("authors cannot fund their own post")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send exactly one coin type: " + Denom)
	}
	amount := sent[0].Amount
	if msg := amountBlock(p, amount); msg != "" {
		panic(msg)
	}
	if threshold <= p.Vouches {
		panic("threshold must be above the current vouch count (" + strconv.Itoa(p.Vouches) + ")")
	}
	if threshold > MaxThreshold {
		panic("threshold cannot exceed " + strconv.Itoa(MaxThreshold))
	}

	d := &DepositRecord{
		ID:        len(p.Deposits),
		Donor:     donor,
		Amount:    amount,
		Threshold: threshold,
		CreatedAt: now,
		Status:    statusActive,
	}
	p.Deposits = append(p.Deposits, d)
	chain.Emit("Deposited",
		"post", strconv.Itoa(postID),
		"deposit", strconv.Itoa(d.ID),
		"donor", donor.String(),
		"threshold", strconv.Itoa(threshold))
	return d.ID
}

// Reclaim returns an unreleased deposit to its donor once it has expired, or
// at any time once the post is frozen by flags.
func Reclaim(cur realm, postID int, depositID int) {
	p := mustPost(postID)
	if depositID < 0 || depositID >= len(p.Deposits) {
		panic("unknown deposit")
	}
	d := p.Deposits[depositID]
	if cur.Previous().Address() != d.Donor {
		panic("only the donor can reclaim")
	}
	if d.Status != statusActive {
		panic("deposit is not active")
	}
	if !canReclaimNow(p, d, time.Now().Unix()) {
		panic("deposit is locked until it expires, or until the post is frozen by flags")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	d.Status = statusReclaimed // state first, then pay
	pay(b, d.Donor, d.Amount)
	chain.Emit("Reclaimed", "post", strconv.Itoa(postID), "deposit", strconv.Itoa(depositID))
	// A frozen post whose deposits are all back is finished: close it.
	if p.Frozen && !p.Closed && activeCount(p) == 0 {
		p.Closed = true
		p.ClosedByFreeze = true
		delete(openPost, p.Author.String())
		chain.Emit("PostClosed", "id", strconv.Itoa(postID))
	}
}

// ------------------------------------------------------------------- flags

// Flag reports a post. Only a donor on the post or an eligible voucher can
// flag, once each, and never the author. FlagsToFreeze flags freeze the post
// for good: no release, no new deposit, no new vouch, and donors can reclaim.
func Flag(cur realm, postID int) {
	caller := cur.Previous().Address()
	key := caller.String()
	p := mustPost(postID)
	if msg := flagBlock(p, key, eligible[key]); msg != "" {
		panic(msg)
	}
	p.Flaggers[key] = true
	p.Flags++
	chain.Emit("Flagged", "post", strconv.Itoa(postID), "count", strconv.Itoa(p.Flags))
	if p.Flags >= FlagsToFreeze {
		p.Frozen = true
		chain.Emit("PostFrozen", "post", strconv.Itoa(postID))
	}
}

// ------------------------------------------------------------------ appeals

// Appeal lets the author ask for a frozen post to be reviewed. It can be filed
// once per post. While it is pending, donors can still reclaim their deposits.
func Appeal(cur realm, postID int, reason string) {
	p := mustPost(postID)
	if msg := appealBlock(p, cur.Previous().Address().String(), reason); msg != "" {
		panic(msg)
	}
	p.AppealState = appealPending
	p.AppealReason = reason
	chain.Emit("Appealed", "post", strconv.Itoa(postID))
}

// ResolveAppeal is the reviewer's decision on a pending appeal. The reviewer is
// the verifier address, and it can never decide an appeal on its own post.
// Upholding it unfreezes the post and clears the flag count. The people who
// already flagged it cannot flag it again, so two new flags are needed to
// freeze it a second time, and that second freeze cannot be appealed.
func ResolveAppeal(cur realm, postID int, uphold bool) {
	caller := cur.Previous().Address()
	if caller != verifier {
		panic("only the reviewer (the verifier address) can decide an appeal")
	}
	p := mustPost(postID)
	if caller == p.Author {
		panic("the reviewer cannot decide an appeal on their own post")
	}
	if p.AppealState != appealPending {
		panic("there is no pending appeal on this post")
	}
	if !uphold {
		p.AppealState = appealDenied
		chain.Emit("AppealDenied", "post", strconv.Itoa(postID))
		return
	}
	p.AppealState = appealUpheld
	p.Frozen = false
	p.Flags = 0
	// A post that was closed only because the freeze sent every deposit back
	// opens again, unless its author has started another post since.
	if p.Closed && p.ClosedByFreeze {
		if _, busy := openPost[p.Author.String()]; !busy {
			p.Closed = false
			p.ClosedByFreeze = false
			openPost[p.Author.String()] = p.ID
		}
	}
	chain.Emit("AppealUpheld", "post", strconv.Itoa(postID))
}

// appealBlock returns why caller cannot appeal the post, or an empty string.
func appealBlock(p *Post, key string, reason string) string {
	if key != p.Author.String() {
		return "only the author can appeal"
	}
	if !p.Frozen {
		return "only a frozen post can be appealed"
	}
	if p.AppealState != appealNone {
		return "this post has already been appealed"
	}
	if len(reason) == 0 || len(reason) > MaxAppealLen {
		return "give a reason of 1-" + strconv.Itoa(MaxAppealLen) + " characters"
	}
	return ""
}

func appealName(state int) string {
	switch state {
	case appealPending:
		return "pending"
	case appealUpheld:
		return "upheld"
	case appealDenied:
		return "denied"
	}
	return "none"
}

// ------------------------------------------------------------------ vouches

// Vouch adds one vouch from an eligible address and releases any deposit whose
// threshold has now been reached.
func Vouch(cur realm, postID int) {
	voucher := cur.Previous().Address()
	key := voucher.String()
	if !eligible[key] {
		panic("not eligible: complete the Telegram check with the verifier first")
	}
	p := mustPost(postID)
	if p.Closed {
		panic("post is closed")
	}
	if p.Frozen {
		panic("this post is frozen after reports")
	}
	if voucher == p.Author {
		panic("authors cannot vouch for themselves")
	}
	if p.Vouchers[key] {
		panic("you already vouched for this post")
	}
	p.Vouchers[key] = true
	p.Vouches++
	chain.Emit("Vouched", "post", strconv.Itoa(postID), "count", strconv.Itoa(p.Vouches))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	releaseDue(b, p)
}

func releaseDue(b banker.Banker, p *Post) {
	if p.Frozen {
		return // frozen posts release nothing
	}
	now := time.Now().Unix()
	for _, d := range p.Deposits {
		if d.Status != statusActive || d.Threshold > p.Vouches {
			continue
		}
		if isExpired(d, now) {
			continue // too late: the donor can reclaim it
		}
		fee := feeFor(d.Amount)
		d.Status = statusReleased // state first, then pay
		d.Fee = fee
		feesPaid += fee
		points[d.Donor.String()] += pointsFor(d.Amount)
		pay(b, p.Author, d.Amount-fee)
		if fee > 0 {
			pay(b, treasury, fee)
		}
		chain.Emit("Released",
			"post", strconv.Itoa(p.ID),
			"deposit", strconv.Itoa(d.ID),
			"donor", d.Donor.String(),
			"fee", strconv.FormatInt(fee, 10))
	}
	// The post has taken all the deposits it is allowed, or reached its goal:
	// close it so the author can post again.
	if !p.Closed && (releasedCount(p) >= MaxReleasedDeposits || goalReached(p)) {
		p.Closed = true
		delete(openPost, p.Author.String())
		chain.Emit("PostClosed", "id", strconv.Itoa(p.ID))
	}
}

// ------------------------------------------------------------------ helpers

// feeFor is the app's share of a released deposit: 2%, rounded down.
// The author always receives amount minus this.
func feeFor(amount int64) int64 {
	return amount * FeeBps / 10000
}

func pay(b banker.Banker, to address, amount int64) {
	from := unsafe.CurrentRealm().Address()
	b.SendCoins(from, to, chain.Coins{{Denom: Denom, Amount: amount}})
}

func mustPost(id int) *Post {
	if id < 0 || id >= len(posts) {
		panic("unknown post")
	}
	return posts[id]
}

// pointsFor gives one point per whole GNOT donated. Deposits are at least
// MinDeposit, so a release always earns at least one point.
func pointsFor(amount int64) int64 {
	return amount / MinDeposit
}

// validHash accepts exactly 64 lowercase hex characters.
func validHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// link ties idHash and addr together in both maps. It returns an empty string
// on success, or the reason it refused. Repeating an existing pair is fine.
func link(holder, owner map[string]string, addr, idHash string) string {
	if a, ok := holder[idHash]; ok && a != addr {
		return "this Telegram account is already linked to another address"
	}
	if h, ok := owner[addr]; ok && h != idHash {
		return "this address is already linked to another Telegram account"
	}
	holder[idHash] = addr
	owner[addr] = idHash
	return ""
}

// unlink removes the pair that contains addr from both maps, if there is one.
func unlink(holder, owner map[string]string, addr string) {
	if h, ok := owner[addr]; ok {
		delete(holder, h)
		delete(owner, addr)
	}
}

func isExpired(d *DepositRecord, now int64) bool {
	return now > d.CreatedAt+ExpirySeconds
}

// releasedCount counts deposits that were released to the author.
func releasedCount(p *Post) int {
	n := 0
	for _, d := range p.Deposits {
		if d.Status == statusReleased {
			n++
		}
	}
	return n
}

// fundingBlock returns why a post cannot take a new deposit right now, or an
// empty string if it can. One deposit waits at a time, and a post takes at most
// MaxReleasedDeposits released deposits. An expired deposit no longer blocks
// the next donor, and a reclaimed one does not use up a slot.
func fundingBlock(p *Post, now int64) string {
	if p.Closed {
		return "post is closed"
	}
	if p.Frozen {
		return "this post is frozen after reports"
	}
	if releasedCount(p) >= MaxReleasedDeposits {
		return "this post has already received its " + strconv.Itoa(MaxReleasedDeposits) + " deposits"
	}
	if goalReached(p) {
		return "this post has reached its goal"
	}
	if liveCount(p, now) > 0 {
		return "this post already has a deposit waiting: once it is released or expires, the next donor can fund it"
	}
	return ""
}

// releasedTotal is the ugnot already released to the author, before the fee.
func releasedTotal(p *Post) int64 {
	var total int64
	for _, d := range p.Deposits {
		if d.Status == statusReleased {
			total += d.Amount
		}
	}
	return total
}

// remainingFor is how much of the goal is still unfunded. If the first donor
// gives less than the goal, this is what stays reserved for the second donor.
func remainingFor(p *Post) int64 {
	left := p.Goal - releasedTotal(p)
	if left < 0 {
		return 0
	}
	return left
}

func goalReached(p *Post) bool {
	return p.Goal > 0 && remainingFor(p) == 0
}

// amountBlock returns why a deposit of amount ugnot is not allowed, or an
// empty string. A deposit can never be more than what the post still needs.
// It must be at least 1 GNOT, unless less than 1 GNOT is left to fund.
func amountBlock(p *Post, amount int64) string {
	left := remainingFor(p)
	if p.Goal > 0 && amount > left {
		return "this post still needs only " + strconv.FormatInt(left, 10) + Denom + ": deposit that or less"
	}
	// Once a first deposit has been released, the second donor gives exactly
	// what is left: not less, not more.
	if p.Goal > 0 && releasedTotal(p) > 0 && amount != left {
		return "this post needs exactly " + strconv.FormatInt(left, 10) + Denom + " from the second donor"
	}
	least := MinDeposit
	if p.Goal > 0 && left < least {
		least = left
	}
	if amount < least {
		return "minimum deposit is " + strconv.FormatInt(least, 10) + Denom
	}
	return ""
}

// validContact accepts an email address or a phone number.
func validContact(c string) bool {
	if len(c) < 5 {
		return false
	}
	at, dot := -1, false
	for i := 0; i < len(c); i++ {
		ch := c[i]
		switch {
		case ch == '@':
			if at >= 0 {
				return validPhone(c)
			}
			at = i
		case ch == '.' && at >= 0 && i > at+1 && i < len(c)-1:
			dot = true
		}
	}
	if at > 0 && at < len(c)-1 && dot {
		for i := 0; i < len(c); i++ {
			if c[i] == ' ' {
				return false
			}
		}
		return true
	}
	return validPhone(c)
}

// validPhone accepts digits with spaces, dashes, dots and brackets, and one
// leading plus, holding 7 to 15 digits.
func validPhone(c string) bool {
	digits := 0
	for i := 0; i < len(c); i++ {
		ch := c[i]
		switch {
		case ch >= '0' && ch <= '9':
			digits++
		case ch == '+':
			if i != 0 {
				return false
			}
		case ch == ' ' || ch == '-' || ch == '.' || ch == '(' || ch == ')':
		default:
			return false
		}
	}
	return digits >= 7 && digits <= 15
}

// proofLocked reports whether the proof link can no longer be edited: the post
// has had a vouch or a deposit.
func proofLocked(p *Post) bool {
	return p.Vouches > 0 || len(p.Deposits) > 0
}

// canReclaimNow reports whether a donor can take a deposit back: it is still
// unresolved and either expired or the post is frozen.
func canReclaimNow(p *Post, d *DepositRecord, now int64) bool {
	return d.Status == statusActive && (p.Frozen || isExpired(d, now))
}

// isDonor reports whether addr has a deposit on the post that was not
// reclaimed.
func isDonor(p *Post, key string) bool {
	for _, d := range p.Deposits {
		if d.Donor.String() == key && d.Status != statusReclaimed {
			return true
		}
	}
	return false
}

// flagBlock returns why caller cannot flag the post, or an empty string.
func flagBlock(p *Post, key string, isEligible bool) string {
	if p.Closed {
		return "post is closed"
	}
	if p.Frozen {
		return "this post is already frozen"
	}
	if key == p.Author.String() {
		return "authors cannot flag their own post"
	}
	if !isEligible && !isDonor(p, key) {
		return "only donors on this post and verified vouchers can flag it"
	}
	if p.Flaggers[key] {
		return "you already flagged this post"
	}
	return ""
}

// liveCount counts deposits that can still be released.
func liveCount(p *Post, now int64) int {
	n := 0
	for _, d := range p.Deposits {
		if d.Status == statusActive && !isExpired(d, now) {
			n++
		}
	}
	return n
}

// activeCount counts every unresolved deposit, expired ones included.
func activeCount(p *Post) int {
	n := 0
	for _, d := range p.Deposits {
		if d.Status == statusActive {
			n++
		}
	}
	return n
}

// -------------------------------------------------------------- read-only API

func PointsOf(addr address) int64 { return points[addr.String()] }

func IsEligible(addr address) bool { return eligible[addr.String()] }

func Verifier() address { return verifier }

func Treasury() address { return treasury }

func FeesPaid() int64 { return feesPaid }

// ------------------------------------------------------------------- Render

func Render(path string) string {
	if path == "" {
		return renderFeed()
	}
	if strings.HasPrefix(path, "api/") {
		return renderAPI(path) // JSON for the website, see api.gno
	}
	if strings.HasPrefix(path, "post/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "post/"))
		if err != nil || id < 0 || id >= len(posts) {
			return "# Post not found"
		}
		return renderPost(posts[id])
	}
	return "# Not found"
}

func renderFeed() string {
	out := "# Vouch Pool\n\n"
	out += "Post a need with proof. Donors lock GNOT and pick a vouch threshold. "
	out += "When enough eligible members vouch, the funds go to the author.\n\n"
	out += "Posts: " + strconv.Itoa(len(posts)) + " | Eligible vouchers: " + strconv.Itoa(len(eligible)) + "\n\n"
	if len(posts) == 0 {
		return out + "_No posts yet._\n"
	}
	for i := len(posts) - 1; i >= 0; i-- {
		p := posts[i]
		status := "open"
		if p.Closed {
			status = "closed"
		}
		out += "- [" + p.Title + "](:post/" + strconv.Itoa(p.ID) + ") - " +
			strconv.Itoa(p.Vouches) + " vouches, " +
			strconv.Itoa(activeCount(p)) + " active deposits (" + status + ")\n"
	}
	return out
}

func renderPost(p *Post) string {
	out := "# " + p.Title + "\n\n"
	out += "Author: " + p.Author.String() + "\n\n"
	out += p.Body + "\n\n"
	out += "Name: " + p.Name + " | Contact: " + p.Contact + "\n\n"
	out += "Goal: " + strconv.FormatInt(p.Goal, 10) + Denom + " | Released: " + strconv.FormatInt(releasedTotal(p), 10) + Denom + " | Still needed: " + strconv.FormatInt(remainingFor(p), 10) + Denom + "\n\n"
	out += "Proof: " + p.Proof + "\n\n"
	out += "Proof hash (SHA-256): " + p.ProofHash + "\n\n"
	if p.Frozen {
		out += "FROZEN: this post was flagged " + strconv.Itoa(p.Flags) + " times. Nothing is released and donors can reclaim.\n\n"
		if p.AppealState != appealNone {
			out += "Appeal: " + appealName(p.AppealState) + "\n\n"
		}
	} else if p.AppealState == appealUpheld {
		out += "Appeal upheld: this post was unfrozen after review.\n\n"
	} else if p.Flags > 0 {
		out += "Flags: " + strconv.Itoa(p.Flags) + " of " + strconv.Itoa(FlagsToFreeze) + " needed to freeze\n\n"
	}
	out += "Vouches: " + strconv.Itoa(p.Vouches) + "\n\n"
	out += "Released deposits: " + strconv.Itoa(releasedCount(p)) + " of " + strconv.Itoa(MaxReleasedDeposits) + "\n\n"
	out += "## Deposits\n\n"
	if len(p.Deposits) == 0 {
		return out + "_No deposits yet._\n"
	}
	for _, d := range p.Deposits {
		state := "active"
		if d.Status == statusReleased {
			state = "released"
		} else if d.Status == statusReclaimed {
			state = "reclaimed"
		}
		expires := time.Unix(d.CreatedAt+ExpirySeconds, 0).UTC().Format("2006-01-02 15:04")
		out += "- " + strconv.FormatInt(d.Amount, 10) + Denom + " from " + d.Donor.String() +
			" releases at " + strconv.Itoa(d.Threshold) + " vouches, expires " + expires +
			" UTC (" + state + ")\n"
	}
	return out
}
