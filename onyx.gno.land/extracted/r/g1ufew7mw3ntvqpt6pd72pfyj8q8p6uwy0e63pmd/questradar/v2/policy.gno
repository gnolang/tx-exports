package questradar

import "time"

// Receipt is a by-value preflight, not a reservation. It describes eligibility
// for a direct call with valid arguments, not wallet fees or future block state.
type Receipt struct {
	ID        int64
	Actor     address
	Poster    address
	Worker    address
	Status    string
	Code      string
	Next      string
	Alternate string
	Reward    int64
	Locked    int64
	AsOf      int64
	Due       int64
	ReviewEnd int64
	Revisions int64
}

const reviewSeconds = int64(86400)

// ClaimCheck is a read-only API for other realms and off-chain clients.
// No pointers to stored quest data leave the board.
func ClaimCheck(id int64, who address) Receipt {
	now := time.Now().Unix()
	if !who.IsValid() {
		return Receipt{ID: id, AsOf: now, Code: "BAD_ADDRESS"}
	}
	q := getQuest(id)
	if q == nil {
		return Receipt{ID: id, AsOf: now, Actor: who, Code: "NOT_FOUND"}
	}
	return assess(*q, who, now)
}

// One source of truth. The posting deadline is exclusive. Timely proof
// gets a full extra day before a refund becomes possible. A review is
// still discretionary: the contract never asserts the work is correct.
func assess(q Quest, who address, now int64) Receipt {
	due := q.Deadline.Unix()
	r := Receipt{ID: q.ID, Actor: who, Poster: q.Poster, Worker: q.Claimer,
		Status: q.Status.String(), AsOf: now, Due: due, ReviewEnd: due + reviewSeconds,
		Reward: q.RewardUgnot, Revisions: q.Rejections}
	switch q.Status {
	case StatusPaid:
		r.Code = "PAID"
	case StatusExpired, StatusCancelled:
		r.Code = "REFUNDED"
	case StatusOpen, StatusClaimed, StatusSubmitted:
		r.Locked = q.RewardUgnot
	default:
		r.Code = "UNAVAILABLE"
	}
	if r.Code != "" {
		return r
	}
	cut := due
	if q.Status == StatusSubmitted {
		cut = r.ReviewEnd
	}
	if now >= cut {
		r.Code, r.Next = "REFUND_DUE", "ExpireRefund"
		return r
	}
	isPoster := who == q.Poster
	switch q.Status {
	case StatusOpen:
		if isPoster {
			r.Code, r.Next = "OWN_POST", "CancelQuest"
		} else {
			r.Code, r.Next = "READY", "ClaimQuest"
		}
	case StatusClaimed:
		r.Code = "TAKEN"
		if who == q.Claimer {
			r.Code, r.Next = "YOURS", "SubmitProof"
		}
	case StatusSubmitted:
		r.Code = "IN_REVIEW"
		if isPoster {
			r.Next = "ApproveAndPay"
			if now < due {
				r.Alternate = "RejectProof"
			}
		}
	}
	return r
}

func reason(code string) string {
	switch code {
	case "READY":
		return "Unclaimed. The poster decides on payment. Claim before starting."
	case "OWN_POST":
		return "You posted this quest. You cannot claim it."
	case "TAKEN":
		return "Another address holds the exclusive claim."
	case "YOURS":
		return "You already own the claim. Submit proof before the cutoff."
	case "IN_REVIEW":
		return "Timely proof is waiting for the poster. No automatic payout."
	case "REFUND_DUE":
		return "Window closed. Anyone can trigger a refund to the poster only."
	case "PAID":
		return "Released to the worker. No reward remains."
	case "REFUNDED":
		return "Returned to the poster. No reward remains."
	case "BAD_ADDRESS":
		return "Use a valid Gno address."
	case "NOT_FOUND":
		return "No such quest."
	default:
		return "Unavailable."
	}
}

// The transaction re-runs the same rule on the actual caller and block,
// never accepts an identity or policy result supplied by a client.
func requireAction(id int64, caller address, action string) *Quest {
	mustNoAttached()
	q := mustGetQuest(id)
	r := assess(*q, caller, time.Now().Unix())
	if action == "" || (action != r.Next && action != r.Alternate) {
		panic(action + ": " + r.Code)
	}
	return q
}
