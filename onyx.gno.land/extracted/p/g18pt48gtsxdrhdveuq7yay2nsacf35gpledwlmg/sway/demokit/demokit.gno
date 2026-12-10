// Package demokit is a small DAO used to demonstrate Sway: five demo members,
// a treasury of demo points (not real coins) and simple spending proposals.
//
// It shows the real consequence of concentrated voting power: once one member
// holds enough votes, a proposal to send the whole treasury to that member
// passes. With the Sway guard on, the hand-over that would allow it is refused.
package demokit

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/ledger"
	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

// Proposal asks to send treasury points to someone.
type Proposal struct {
	ID     int
	By     string
	To     string
	Amount int64
	Yes    []string // members who voted yes, in order
	Status string   // "open" or "executed"
}

// DAO holds the ledger, the treasury and the proposals.
type DAO struct {
	Name      string
	Book      *ledger.Ledger
	Treasury  int64
	Paid      map[string]int64
	Proposals []*Proposal
}

// New creates a DAO with five demo members: bob 30, ann 20, cy 20, di 15, ed 15.
// A proposal passes with more than half of all votes.
func New(name string, guard bool, treasury int64) *DAO {
	d := &DAO{
		Name:     name,
		Book:     ledger.New(power.Threshold{Num: 1, Den: 2}, 2, guard),
		Treasury: treasury,
		Paid:     map[string]int64{},
	}
	seed := []power.Holder{
		{ID: "bob", Weight: 30},
		{ID: "ann", Weight: 20},
		{ID: "cy", Weight: 20},
		{ID: "di", Weight: 15},
		{ID: "ed", Weight: 15},
	}
	for _, h := range seed {
		if err := d.Book.SetWeight(h.ID, h.Weight); err != nil {
			panic(err.Error())
		}
	}
	return d
}

// IsDemoMember reports whether id is one of the five demo members.
func IsDemoMember(id string) bool {
	return id == "bob" || id == "ann" || id == "cy" || id == "di" || id == "ed"
}

func (d *DAO) get(id int) (*Proposal, error) {
	if id < 1 || id > len(d.Proposals) {
		return nil, errors.New("no such proposal")
	}
	return d.Proposals[id-1], nil
}

// Propose opens a proposal to send amount points to "to". Returns its ID.
func (d *DAO) Propose(by, to string, amount int64) (int, error) {
	if !d.Book.IsMember(by) {
		return 0, errors.New("only members can propose")
	}
	if !ledger.ValidID(to) {
		return 0, errors.New("invalid recipient")
	}
	if amount < 1 || amount > d.Treasury {
		return 0, errors.New("amount must be between 1 and the treasury balance")
	}
	p := &Proposal{ID: len(d.Proposals) + 1, By: by, To: to, Amount: amount, Status: "open"}
	d.Proposals = append(d.Proposals, p)
	return p.ID, nil
}

// controllerWeights maps each final vote holder to its votes, after hand-overs.
func (d *DAO) controllerWeights() (map[string]int64, int64) {
	r := d.Book.Analyze()
	w := map[string]int64{}
	for _, c := range r.Controllers {
		w[c.ID] = c.Weight
	}
	return w, r.Total
}

// Vote records a yes vote. A member who handed its votes away cannot vote;
// its votes are cast by whoever holds them now.
func (d *DAO) Vote(id int, member string) error {
	p, err := d.get(id)
	if err != nil {
		return err
	}
	if p.Status != "open" {
		return errors.New("proposal is not open")
	}
	if !d.Book.IsMember(member) {
		return errors.New("not a member")
	}
	if to, ok := d.Book.Delegations()[member]; ok {
		return errors.New(member + " handed its votes to " + to + ", so " + to + " votes for them")
	}
	for _, v := range p.Yes {
		if v == member {
			return errors.New("already voted")
		}
	}
	p.Yes = append(p.Yes, member)
	return nil
}

// YesWeight counts the yes votes now, using current hand-overs.
func (d *DAO) YesWeight(id int) (yes, total int64) {
	p, err := d.get(id)
	if err != nil {
		return 0, 0
	}
	w, total := d.controllerWeights()
	for _, v := range p.Yes {
		yes += w[v] // a voter who has since handed its votes away counts 0
	}
	return yes, total
}

// Execute pays out a proposal if its yes votes pass the rule right now.
func (d *DAO) Execute(id int) error {
	p, err := d.get(id)
	if err != nil {
		return err
	}
	if p.Status != "open" {
		return errors.New("proposal is not open")
	}
	yes, total := d.YesWeight(id)
	th := d.Book.Threshold
	if !(yes*th.Den > total*th.Num) {
		return errors.New("not enough yes votes: " + strconv.FormatInt(yes, 10) + " of " + strconv.FormatInt(total, 10))
	}
	if p.Amount > d.Treasury {
		return errors.New("treasury too small")
	}
	d.Treasury -= p.Amount
	d.Paid[p.To] += p.Amount
	p.Status = "executed"
	return nil
}

// Render shows the DAO page. swayCheck is a link to this DAO's Sway check page.
func (d *DAO) Render(swayCheck, swayHistory string) string {
	var sb strings.Builder
	sb.WriteString("# " + d.Name + "\n\n")
	sb.WriteString("A demo DAO that keeps its votes in the Sway ledger. ")
	sb.WriteString("A proposal passes with " + power.RuleText(d.Book.Threshold) + ".\n\n")
	if d.Book.Guard {
		sb.WriteString("**Sway guard: on.** Any hand-over that would let one member pass proposals alone is refused.\n\n")
	} else {
		sb.WriteString("**Sway guard: off.** Sway reports power, but does not block anything.\n\n")
	}
	sb.WriteString("Treasury: **" + strconv.FormatInt(d.Treasury, 10) + " demo points** (not real coins).\n\n")

	sb.WriteString("## Members and their own votes\n\n")
	dl := d.Book.Delegations()
	for _, h := range d.Book.Holders() {
		line := "- " + h.ID + ": " + strconv.FormatInt(h.Weight, 10)
		if to, ok := dl[h.ID]; ok {
			line += " (handed to " + to + ")"
		}
		sb.WriteString(line + "\n")
	}

	sb.WriteString("\n## Proposals\n\n")
	if len(d.Proposals) == 0 {
		sb.WriteString("No proposals yet.\n")
	}
	for i := len(d.Proposals) - 1; i >= 0; i-- {
		p := d.Proposals[i]
		yes, total := d.YesWeight(p.ID)
		sb.WriteString("- #" + strconv.Itoa(p.ID) + ": send " + strconv.FormatInt(p.Amount, 10) + " points to " + p.To +
			" (by " + p.By + "). Yes: " + strconv.FormatInt(yes, 10) + " of " + strconv.FormatInt(total, 10) +
			" votes. Status: **" + p.Status + "**\n")
	}

	if len(d.Paid) > 0 {
		sb.WriteString("\n## Paid out\n\n")
		for _, h := range d.Book.Holders() {
			if amt, ok := d.Paid[h.ID]; ok {
				sb.WriteString("- " + h.ID + ": " + strconv.FormatInt(amt, 10) + " points\n")
			}
		}
	}

	sb.WriteString("\n## Sway check\n\n")
	sb.WriteString(power.Markdown(d.Book.Analyze(), d.Book.Threshold))
	sb.WriteString("\n[Full Sway report](" + swayCheck + ") · [History](" + swayHistory + ")\n")
	return sb.String()
}
