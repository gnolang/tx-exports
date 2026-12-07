package vaultflow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	DefaultDenom       = "ugnot"
	MaxBps       int64 = 10000
)

type Milestone struct {
	Label    string
	Amount   int64
	Released bool
}

type Escrow struct {
	ID           int64
	Title        string
	TokenDenom   string
	Client       address
	Recipient    address
	Arbiter      address
	Total        int64
	Released     int64
	Refunded     int64
	DeadlineUnix int64
	Disputed     bool
	Cancelled    bool
	Milestones   []*Milestone
}

type SplitRecipient struct {
	Address address
	Bps     int64
}

type RevenueSplit struct {
	ID               int64
	Title            string
	TokenDenom       string
	Creator          address
	Recipients       []*SplitRecipient
	TotalDistributed int64
	TxCount          int64
}

var (
	escrows          = avl.NewTree()
	splits           = avl.NewTree()
	nextEscrowID     int64
	nextSplitID      int64
	totalVolumeUgnot int64
)

func CreateEscrow(cur realm, recipient address, arbiter address, title string, tokenDenom string, deadlineDays int64, milestoneLabels string, milestoneAmounts string) int64 {
	runtime.AssertOriginCall()
	if !recipient.IsValid() { panic("vaultflow: invalid recipient address") }
	if arbiter != "" && !arbiter.IsValid() { panic("vaultflow: invalid arbiter address") }
	title = strings.TrimSpace(title)
	if title == "" { panic("vaultflow: title cannot be empty") }
	if strings.TrimSpace(tokenDenom) == "" { tokenDenom = DefaultDenom }

	labels := strings.Split(milestoneLabels, ",")
	amtStrs := strings.Split(milestoneAmounts, ",")
	if len(labels) == 0 || len(labels) != len(amtStrs) { panic("vaultflow: milestone labels and amounts must match") }

	milestones := make([]*Milestone, 0, len(labels))
	var expectedTotal int64
	for i := range labels {
		lbl := strings.TrimSpace(labels[i])
		amt, err := strconv.ParseInt(strings.TrimSpace(amtStrs[i]), 10, 64)
		if lbl == "" || err != nil || amt <= 0 { panic("vaultflow: invalid milestone") }
		expectedTotal += amt
		milestones = append(milestones, &Milestone{Label: lbl, Amount: amt})
	}

	sent := banker.OriginSend()
	funded := sent.AmountOf(DefaultDenom)
	if tokenDenom == DefaultDenom && funded < expectedTotal {
		panic(ufmt.Sprintf("vaultflow: insufficient ugnot sent (got %d, need %d)", funded, expectedTotal))
	}

	var deadlineUnix int64
	if deadlineDays > 0 { deadlineUnix = time.Now().Unix() + (deadlineDays * 86400) }

	caller := runtime.PreviousRealm().Address()
	nextEscrowID++
	e := &Escrow{
		ID: nextEscrowID, Title: title, TokenDenom: tokenDenom, Client: caller,
		Recipient: recipient, Arbiter: arbiter, Total: expectedTotal,
		DeadlineUnix: deadlineUnix, Milestones: milestones,
	}
	escrows.Set(formatID(e.ID), e)
	totalVolumeUgnot += expectedTotal
	return e.ID
}

func ReleaseMilestone(cur realm, escrowID int64, milestoneIndex int) {
	runtime.AssertOriginCall()
	e := mustGetEscrow(escrowID)
	if runtime.PreviousRealm().Address() != e.Client { panic("vaultflow: only client can release") }
	if e.Cancelled || e.Disputed { panic("vaultflow: escrow closed or disputed") }
	m := e.Milestones[milestoneIndex]
	if m.Released { panic("vaultflow: already released") }
	m.Released = true
	e.Released += m.Amount
	if e.TokenDenom == DefaultDenom {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(runtime.CurrentRealm().Address(), e.Recipient, chain.Coins{{Denom: DefaultDenom, Amount: m.Amount}})
	}
}

func RaiseDispute(cur realm, escrowID int64) {
	runtime.AssertOriginCall()
	e := mustGetEscrow(escrowID)
	caller := runtime.PreviousRealm().Address()
	if caller != e.Client && caller != e.Recipient { panic("vaultflow: unauthorized") }
	if e.Arbiter == "" { panic("vaultflow: no arbiter configured") }
	e.Disputed = true
}

func ResolveDispute(cur realm, escrowID int64, recipientBps int64) {
	runtime.AssertOriginCall()
	e := mustGetEscrow(escrowID)
	if runtime.PreviousRealm().Address() != e.Arbiter || !e.Disputed { panic("vaultflow: unauthorized or not disputed") }
	remaining := e.Total - e.Released
	toRecipient := (remaining * recipientBps) / MaxBps
	toClient := remaining - toRecipient
	e.Disputed = false
	e.Cancelled = true
	e.Released += toRecipient
	e.Refunded += toClient
	if e.TokenDenom == DefaultDenom {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := runtime.CurrentRealm().Address()
		if toRecipient > 0 { b.SendCoins(realmAddr, e.Recipient, chain.Coins{{Denom: DefaultDenom, Amount: toRecipient}}) }
		if toClient > 0 { b.SendCoins(realmAddr, e.Client, chain.Coins{{Denom: DefaultDenom, Amount: toClient}}) }
	}
}

func CreateSplit(cur realm, title string, tokenDenom string, recipientsCSV string, bpsCSV string) int64 {
	runtime.AssertOriginCall()
	addrStrs := strings.Split(recipientsCSV, ",")
	bpsStrs := strings.Split(bpsCSV, ",")
	recs := make([]*SplitRecipient, 0, len(addrStrs))
	var sumBps int64
	for i := range addrStrs {
		a := address(strings.TrimSpace(addrStrs[i]))
		bps, _ := strconv.ParseInt(strings.TrimSpace(bpsStrs[i]), 10, 64)
		sumBps += bps
		recs = append(recs, &SplitRecipient{Address: a, Bps: bps})
	}
	if sumBps != MaxBps { panic("vaultflow: bps must sum to 10000") }
	nextSplitID++
	s := &RevenueSplit{ID: nextSplitID, Title: title, TokenDenom: tokenDenom, Creator: runtime.PreviousRealm().Address(), Recipients: recs}
	splits.Set(formatID(s.ID), s)
	return s.ID
}

func DistributeSplit(cur realm, splitID int64) int64 {
	runtime.AssertOriginCall()
	s := mustGetSplit(splitID)
	amount := banker.OriginSend().AmountOf(DefaultDenom)
	if amount <= 0 { panic("vaultflow: send positive ugnot") }
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := runtime.CurrentRealm().Address()
	var distributed int64
	payouts := make([]int64, len(s.Recipients))
	for i, r := range s.Recipients {
		payouts[i] = (amount * r.Bps) / MaxBps
		distributed += payouts[i]
	}
	if rem := amount - distributed; rem > 0 { payouts[0] += rem }
	for i, r := range s.Recipients {
		if payouts[i] > 0 { b.SendCoins(realmAddr, r.Address, chain.Coins{{Denom: DefaultDenom, Amount: payouts[i]}}) }
	}
	s.TotalDistributed += amount
	s.TxCount++
	totalVolumeUgnot += amount
	return amount
}

func Render(path string) string {
	return ufmt.Sprintf("# VaultFlow v3\n\n**Escrows:** %d | **Splits:** %d | **Volume:** %d ugnot", nextEscrowID, nextSplitID, totalVolumeUgnot)
}

func mustGetEscrow(id int64) *Escrow {
	v, ok := escrows.Get(formatID(id))
	if !ok { panic("vaultflow: escrow not found") }
	return v.(*Escrow)
}

func mustGetSplit(id int64) *RevenueSplit {
	v, ok := splits.Get(formatID(id))
	if !ok { panic("vaultflow: split not found") }
	return v.(*RevenueSplit)
}

func formatID(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 10 { s = "0" + s }
	return s
}
