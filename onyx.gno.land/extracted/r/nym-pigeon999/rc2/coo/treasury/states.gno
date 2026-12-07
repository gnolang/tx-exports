package treasury

import "gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"

// Denom is the native coin (one definition, in the campaign package).
const Denom = campaign.NativeDenom

// self is this realm's address, read from its own frame at init.
var self address

// maxMemoLen is the longest memo, in bytes, of a deposit or withdrawal.
const maxMemoLen = 128
