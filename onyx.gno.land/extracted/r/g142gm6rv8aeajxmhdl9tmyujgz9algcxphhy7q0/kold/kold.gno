package kold

import (
    "chain"
    "chain/banker"
    "chain/runtime"
    "chain/runtime/unsafe"
    "strconv"
    "strings"

    "gno.land/p/g142gm6rv8aeajxmhdl9tmyujgz9algcxphhy7q0/escrow"
)

const (
    denom     = "ugnot"
    realmPath = "/r/g142gm6rv8aeajxmhdl9tmyujgz9algcxphhy7q0/kold"
)

// Submission is a builder's attempt at a bounty.
type Submission struct {
    Builder  address
    Link     string
    Rejected bool
}

// Bounty is a task with a locked reward.
type Bounty struct {
    ID          uint64
    Title       string
    Description string
    Escrow      *escrow.Escrow
    Submissions []*Submission
}

var bounties []*Bounty

func get(id uint64) *Bounty {
    if id == 0 || id > uint64(len(bounties)) {
        panic("bounty not found")
    }
    return bounties[id-1]
}

// send pays coins out of this realm's own balance.
func send(cur realm, to address, amount int64) {
    bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
    bk.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

// PostBounty creates a bounty. The ugnot sent with the call is
// locked as the reward until the work is approved or the bounty is cancelled.
func PostBounty(cur realm, title, description string) uint64 {
    runtime.AssertOriginCall()
    if title == "" {
        panic("title is required")
    }
    sent := int64(unsafe.OriginSend().AmountOf(denom))
    id := uint64(len(bounties)) + 1
    e, err := escrow.New(id, cur.Previous().Address(), denom, sent)
    if err != nil {
        panic(err)
    }
    bounties = append(bounties, &Bounty{
        ID:          id,
        Title:       title,
        Description: description,
        Escrow:      e,
    })
    return id
}

// SubmitWork lets a builder submit a link to their finished work.
func SubmitWork(cur realm, id uint64, link string) {
    b := get(id)
    caller := cur.Previous().Address()
    if b.Escrow.Status != escrow.StatusOpen {
        panic("bounty is not open")
    }
    if caller == b.Escrow.Payer {
        panic("the poster cannot submit to their own bounty")
    }
    if link == "" {
        panic("link is required")
    }
    b.Submissions = append(b.Submissions, &Submission{Builder: caller, Link: link})
}

// Approve pays the reward to the builder of the chosen submission. Poster only.
func Approve(cur realm, id uint64, index int) {
    b := get(id)
    caller := cur.Previous().Address()
    if index < 0 || index >= len(b.Submissions) {
        panic("submission not found")
    }
    sub := b.Submissions[index]
    if sub.Rejected {
        panic("that submission was rejected")
    }
    if err := b.Escrow.Assign(caller, sub.Builder); err != nil {
        panic(err)
    }
    payee, err := b.Escrow.Release(caller)
    if err != nil {
        panic(err)
    }
    send(cur, payee, b.Escrow.Amount)
}

// RejectSubmission turns down one submission; the bounty stays open. Poster only.
func RejectSubmission(cur realm, id uint64, index int) {
    b := get(id)
    caller := cur.Previous().Address()
    if caller != b.Escrow.Payer {
        panic(escrow.ErrNotPayer)
    }
    if b.Escrow.Status != escrow.StatusOpen {
        panic(escrow.ErrBadStatus)
    }
    if index < 0 || index >= len(b.Submissions) {
        panic("submission not found")
    }
    b.Submissions[index].Rejected = true
}

// Cancel returns the locked reward to the poster. Poster only.
func Cancel(cur realm, id uint64) {
    b := get(id)
    caller := cur.Previous().Address()
    if err := b.Escrow.Refund(caller); err != nil {
        panic(err)
    }
    send(cur, b.Escrow.Payer, b.Escrow.Amount)
}

// Render draws the pages shown in gnoweb.
func Render(path string) string {
    if path == "" {
        return renderList()
    }
    parts := strings.Split(path, "/")
    if len(parts) == 2 && parts[0] == "bounty" {
        n, err := strconv.Atoi(parts[1])
        if err != nil || n < 1 || n > len(bounties) {
            return "# Bounty not found\n"
        }
        return renderBounty(bounties[n-1])
    }
    return "# Not found\n"
}

func renderList() string {
    out := "# KOLD\n\nKold keeps every bounty safe until the work is approved.\n\n"
    if len(bounties) == 0 {
        return out + "_No bounties yet._\n"
    }
    out += "## Bounties\n\n"
    for i := len(bounties) - 1; i >= 0; i-- {
        b := bounties[i]
        id := strconv.Itoa(int(b.ID))
        out += "- [#" + id + " " + b.Title + "](" + realmPath + ":bounty/" + id + ")"
        out += " - " + strconv.FormatInt(b.Escrow.Amount, 10) + " " + denom
        out += " - " + b.Escrow.Status.String() + "\n"
    }
    return out
}

func renderBounty(b *Bounty) string {
    out := "# #" + strconv.Itoa(int(b.ID)) + " " + b.Title + "\n\n"
    out += "**Status:** " + b.Escrow.Status.String() + "\n\n"
    out += "**Reward:** " + strconv.FormatInt(b.Escrow.Amount, 10) + " " + denom + "\n\n"
    out += "**Posted by:** " + string(b.Escrow.Payer) + "\n\n"
    out += b.Description + "\n\n"
    out += "## Submissions\n\n"
    if len(b.Submissions) == 0 {
        return out + "_No submissions yet._\n"
    }
    for i, s := range b.Submissions {
        out += strconv.Itoa(i) + ". " + string(s.Builder) + " - " + s.Link
        if s.Rejected {
            out += " (rejected)"
        }
        out += "\n"
    }
    return out
}
