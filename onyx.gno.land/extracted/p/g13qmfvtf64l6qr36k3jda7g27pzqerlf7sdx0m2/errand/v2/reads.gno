package errand

import "strings"

// The readers below return only primitive values, so a client can read them
// with vm/qeval_json without resolving struct types. A realm forwards them
// as plain (non-crossing) functions under the same names; the errand bridge
// relies on those names.

// Status returns the moving part of a task, with its payment: the amount
// in ugnot and PayHeld, PayPaid, PayRefunded or "" for a free task.
func (in *Inbox) Status(id string) (state, wire, note, result, worker string, updated, paid int64, payment string, ok bool) {
	t := in.task(id)
	if t == nil {
		return "", "", "", "", "", 0, 0, "", false
	}
	return string(t.State), t.State.Wire(), t.Note, t.Result, t.Worker.String(), t.Updated, t.Pay.Amount, t.Pay.Status, true
}

// Input returns the fixed part of a task.
func (in *Inbox) Input(id string) (skill, input, requester, ref string, created int64, ok bool) {
	t := in.task(id)
	if t == nil {
		return "", "", "", "", 0, false
	}
	return t.Skill, t.Input, t.Requester.String(), t.Ref, t.Created, true
}

// QueueIDs returns the ids of up to limit submitted async tasks, oldest
// first, comma-separated.
func (in *Inbox) QueueIDs(skill string, limit int) string {
	ids := []string{}
	for _, t := range in.Queue(skill, limit) {
		ids = append(ids, t.ID)
	}
	return strings.Join(ids, ",")
}

// TaskByRef returns the id of the task requester submitted with ref.
func (in *Inbox) TaskByRef(requester, ref string) (id string, ok bool) {
	return in.ByRef(address(requester), ref)
}

// HeldIDs returns the ids of up to limit tasks worker holds, oldest first,
// comma-separated.
func (in *Inbox) HeldIDs(worker string, limit int) string {
	ids := []string{}
	for _, t := range in.Held(address(worker), limit) {
		ids = append(ids, t.ID)
	}
	return strings.Join(ids, ",")
}

// CardInfo returns the card header and the number of skills.
func (in *Inbox) CardInfo() (name, description, version string, skills int) {
	c := in.card
	return c.Name, c.Description, c.Version, len(c.Skills)
}

// SkillInfo returns skill i. Tags and examples are newline-separated.
func (in *Inbox) SkillInfo(i int) (id, name, description, tags, examples string, sync bool, fields int) {
	if i < 0 || i >= len(in.card.Skills) {
		return "", "", "", "", "", false, 0
	}
	s := in.card.Skills[i]
	return s.ID, s.Name, s.Description, strings.Join(s.Tags, "\n"), strings.Join(s.Examples, "\n"), s.Sync, len(s.Input)
}

// FieldInfo returns input field j of skill i. Enum values are
// newline-separated.
func (in *Inbox) FieldInfo(i, j int) (name, typ string, required bool, description string, maxLength int, enum string, hasRange bool, min, max int64) {
	if i < 0 || i >= len(in.card.Skills) || j < 0 || j >= len(in.card.Skills[i].Input) {
		return "", "", false, "", 0, "", false, 0, 0
	}
	f := in.card.Skills[i].Input[j]
	return f.Name, f.Type, f.Required, f.Description, f.MaxLength, strings.Join(f.Enum, "\n"), f.HasRange, f.Min, f.Max
}

// SkillPrice returns the ugnot a task of skill i costs; 0 means free.
func (in *Inbox) SkillPrice(i int) int64 {
	if i < 0 || i >= len(in.card.Skills) {
		return 0
	}
	return in.card.Skills[i].Price
}

// PaymentOf returns the payment of a task: the amount in ugnot, the escrow
// address, PayHeld, PayPaid, PayRefunded or "" for a free task, who
// received it and at which block.
func (in *Inbox) PaymentOf(id string) (amount int64, escrow, status, to string, height int64, ok bool) {
	t := in.task(id)
	if t == nil {
		return 0, "", "", "", 0, false
	}
	p := t.Pay
	return p.Amount, p.Escrow.String(), p.Status, p.To.String(), p.Height, true
}
