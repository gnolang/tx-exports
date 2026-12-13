package bountyvault

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// Read functions for clients. Each returns a JSON document as a string, so one
// vm/qeval query answers it. Amounts are strings of ugnot, because int64 does
// not fit a JavaScript number. Times are unix seconds; "now" is the block time
// of the answer.

const (
	maxPage = 50
	maxScan = 200 // entries one list call looks at
)

// GetBounty returns one bounty, or null.
func GetBounty(bountyID uint64) string {
	v := bounties.Get(key(bountyID))
	if v == nil {
		return "null"
	}
	return v.(*bounty).json(true)
}

// ListBounties returns bounties newest first. status is a status name or ""
// for all. cursor is 0 for the newest page, or the "next" of the last answer.
func ListBounties(status string, cursor uint64, limit int) string {
	limit = pageSize(limit)
	end := ""
	if cursor > 0 {
		end = key(cursor - 1) // the range end is inclusive: ids below cursor
	}
	items := []string{}
	next := uint64(0)
	seen := 0
	bounties.ReverseIterate("", end, func(_ string, v any) bool {
		b := v.(*bounty)
		seen++
		if status == "" || b.status == status {
			items = append(items, b.json(false))
		}
		if len(items) == limit || seen == maxScan {
			if b.id > 1 {
				next = b.id
			}
			return true
		}
		return false
	})
	return page(items, next)
}

// ListByAccount returns an account's bounties newest first. role is creator,
// applicant, worker or arbiter.
func ListByAccount(account, role string, cursor uint64, limit int) string {
	limit = pageSize(limit)
	switch role {
	case "creator", "applicant", "worker", "arbiter":
	default:
		panic("role must be creator, applicant, worker or arbiter")
	}
	prefix := role + "|" + strings.TrimSpace(account) + "|"
	end := prefix + "~"
	if cursor > 0 {
		end = prefix + key(cursor-1)
	}
	items := []string{}
	next := uint64(0)
	accounts.ReverseIterate(prefix, end, func(_ string, v any) bool {
		id := v.(uint64)
		items = append(items, mustBounty(id).json(false))
		if len(items) == limit {
			next = id
			return true
		}
		return false
	})
	return page(items, next)
}

// ListApplications returns candidates in the order they applied. cursor is
// the number already read.
func ListApplications(bountyID uint64, cursor, limit int) string {
	b := mustBounty(bountyID)
	limit = pageSize(limit)
	if cursor < 0 {
		cursor = 0
	}
	items := []string{}
	next := uint64(0)
	for i := cursor; i < len(b.applications); i++ {
		if len(items) == limit {
			next = uint64(i)
			break
		}
		a := b.applications[i]
		items = append(items, object(
			"bountyId", idString(b.id),
			"applicant", quote(a.applicant.String()),
			"message", quote(a.message),
			"createdAt", int64String(a.createdAt),
		))
	}
	return page(items, next)
}

// GetActivity returns the history of one bounty, oldest first.
func GetActivity(bountyID uint64, cursor, limit int) string {
	b := mustBounty(bountyID)
	limit = pageSize(limit)
	if cursor < 0 {
		cursor = 0
	}
	items := []string{}
	next := uint64(0)
	for i := cursor; i < len(b.activity); i++ {
		if len(items) == limit {
			next = uint64(i)
			break
		}
		e := b.activity[i]
		items = append(items, object(
			"bountyId", idString(b.id),
			"action", quote(e.action),
			"actor", quote(e.actor.String()),
			"at", int64String(e.at),
			"height", int64String(e.height),
			"status", quote(e.status),
		))
	}
	return page(items, next)
}

// Stats returns the totals of the board and its fixed terms.
func Stats() string {
	perStatus := []string{}
	for _, s := range []string{
		StatusOpen, StatusAssigned, StatusSubmitted, StatusDisputed,
		StatusPaid, StatusSettled, StatusRefunded, StatusCancelled,
	} {
		perStatus = append(perStatus, s, strconv.Itoa(countOf(s)))
	}
	return object(
		"address", quote(self.String()),
		"bounties", idString(lastID),
		"escrowed", amount(escrowed),
		"paidOut", amount(paidOut),
		"refunded", amount(refunded),
		"counts", object(perStatus...),
		"reviewPeriod", int64String(ReviewPeriod),
		"disputePeriod", int64String(DisputePeriod),
		"now", int64String(time.Now().Unix()),
		"height", int64String(runtime.ChainHeight()),
	)
}

// json encodes a bounty. The full form adds the whole description and the
// history of the settlement.
func (b *bounty) json(full bool) string {
	pairs := []string{
		"id", idString(b.id),
		"title", quote(b.title),
		"category", quote(b.category),
		"status", quote(b.status),
		"creator", quote(b.creator.String()),
		"worker", quote(b.worker.String()),
		"arbiter", quote(b.arbiter.String()),
		"reward", amount(b.reward),
		"escrow", amount(b.escrow),
		"createdAt", int64String(b.createdAt),
		"workDeadline", int64String(b.workDeadline),
		"submittedAt", int64String(b.submittedAt),
		"reviewDeadline", int64String(b.reviewDeadline),
		"disputeDeadline", int64String(b.disputeDeadline),
		"closedAt", int64String(b.closedAt),
		"workerPayout", amount(b.workerPayout),
		"creatorRefund", amount(b.creatorRefund),
		"applications", strconv.Itoa(len(b.applications)),
		"now", int64String(time.Now().Unix()),
	}
	if full {
		pairs = append(pairs,
			"description", quote(b.description),
			"submissionRef", quote(b.submissionRef),
			"disputeReason", quote(b.disputeReason),
			"disputedBy", quote(b.disputedBy.String()),
			"resolutionReason", quote(b.resolutionReason),
			"reviewPeriod", int64String(ReviewPeriod),
			"disputePeriod", int64String(DisputePeriod),
		)
	} else {
		pairs = append(pairs, "excerpt", quote(excerpt(b.description, 160)))
	}
	return object(pairs...)
}

func excerpt(s string, max int) string {
	s = strings.ReplaceAll(s, "\n", " ")
	if utf8.RuneCountInString(s) <= max {
		return s
	}
	n := 0
	for i := range s {
		if n == max {
			return strings.TrimSpace(s[:i]) + "…"
		}
		n++
	}
	return s
}

func pageSize(limit int) int {
	if limit <= 0 || limit > maxPage {
		return maxPage
	}
	return limit
}

func page(items []string, next uint64) string {
	return object("items", "["+strings.Join(items, ",")+"]", "next", idString(next))
}

// object joins key and encoded value pairs.
func object(pairs ...string) string {
	var out strings.Builder
	out.WriteByte('{')
	for i := 0; i+1 < len(pairs); i += 2 {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString(quote(pairs[i]))
		out.WriteByte(':')
		out.WriteString(pairs[i+1])
	}
	out.WriteByte('}')
	return out.String()
}

func int64String(v int64) string { return strconv.FormatInt(v, 10) }

func amount(v int64) string { return `"` + strconv.FormatInt(v, 10) + `"` }

// quote writes a JSON string in plain ASCII: everything else is a \u escape.
func quote(s string) string {
	var out strings.Builder
	out.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			out.WriteString(`\"`)
		case r == '\\':
			out.WriteString(`\\`)
		case r >= 0x20 && r < 0x7f:
			out.WriteRune(r)
		case r > 0xffff:
			r -= 0x10000
			escape16(&out, 0xd800+(r>>10))
			escape16(&out, 0xdc00+(r&0x3ff))
		default:
			escape16(&out, r)
		}
	}
	out.WriteByte('"')
	return out.String()
}

func escape16(out *strings.Builder, r rune) {
	const hex = "0123456789abcdef"
	out.WriteString(`\u`)
	out.WriteByte(hex[(r>>12)&0xf])
	out.WriteByte(hex[(r>>8)&0xf])
	out.WriteByte(hex[(r>>4)&0xf])
	out.WriteByte(hex[r&0xf])
}
