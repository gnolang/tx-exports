package imara

import "gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/council/v1"

// Closed set of error codes (PRD §8). Every panic in this realm uses one of these.
const (
	ErrTCRBelowMCR        = "ERR_TCR_BELOW_MCR"
	ErrNotUserCall        = "ERR_NOT_USER_CALL"
	ErrBadSend            = "ERR_BAD_SEND"
	ErrTroveExists        = "ERR_TROVE_EXISTS"
	ErrNoTrove            = "ERR_NO_TROVE"
	ErrBelowMCR           = "ERR_BELOW_MCR"
	ErrBelowMinDebt       = "ERR_BELOW_MIN_DEBT"
	ErrOracleUnavailable  = "ERR_ORACLE_UNAVAILABLE"
	ErrNotLiquidatable    = "ERR_NOT_LIQUIDATABLE"
	ErrSPInsufficient     = "ERR_SP_INSUFFICIENT"
	ErrInsufficientIMD    = "ERR_INSUFFICIENT_IMD"
	ErrFeeTooHigh         = "ERR_FEE_TOO_HIGH"
	ErrNothingToRedeem    = "ERR_NOTHING_TO_REDEEM"
	ErrAmountZero         = "ERR_AMOUNT_ZERO"
	ErrMath               = "ERR_MATH"
	ErrNotDeployer        = "ERR_NOT_DEPLOYER"
	ErrDemoOnly           = "ERR_DEMO_ONLY"
	ErrPendingLiquidation = "ERR_PENDING_LIQUIDATION"
	ErrPaused             = "ERR_PAUSED"
	ErrBadSetting         = "ERR_BAD_SETTING"
	ErrDebtCap            = "ERR_DEBT_CAP"
	ErrBrake              = "ERR_BRAKE"
	ErrNotTreasury        = "ERR_NOT_TREASURY"
	ErrTCRTooLow          = "ERR_TCR_TOO_LOW"
	ErrPriceStale         = "ERR_PRICE_STALE"
	ErrPauseCooldown      = "ERR_PAUSE_COOLDOWN"
	ErrTooLittleGNOT      = "ERR_TOO_LITTLE_GNOT"
	ErrBadPath            = "ERR_BAD_PATH"
	ErrMCRStep            = "ERR_MCR_STEP"
	ErrNotSigner          = council.ErrNotSigner
	ErrNoProposal         = council.ErrNoProposal
	ErrBadCouncil         = council.ErrBadCouncil
	ErrAlreadyVoted       = council.ErrAlreadyVoted
	ErrProposalClosed     = council.ErrProposalClosed
	ErrNotReady           = council.ErrNotReady
)
