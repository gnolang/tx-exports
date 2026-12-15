package bouncervault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
)

// BalanceJSON returns one owner's vault ledger balance as JSON.
func BalanceJSON(owner address) string {
	available := availableBalances[owner]
	locked := lockedBalances[owner]
	return "{" +
		"\"owner\":" + jsonString(owner.String()) + "," +
		"\"availableUgnot\":" + jsonInt(available) + "," +
		"\"lockedUgnot\":" + jsonInt(locked) + "," +
		"\"totalUgnot\":" + jsonInt(available+locked) + "," +
		"\"vaultAddress\":" + jsonString(chain.PackageAddress(vaultPath).String()) + "," +
		"\"vaultCoinBalanceUgnot\":" + jsonInt(vaultCoinBalance()) +
		"}"
}

// PendingJSON returns pending transfers for one owner as JSON.
func PendingJSON(owner address) string {
	parts := []string{}
	for _, key := range pendingOrder {
		p, ok := pending[key]
		if !ok || p.owner != owner {
			continue
		}
		parts = append(parts, pendingJSON(p))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// HistoryJSON returns newest vault history records for one owner as JSON.
func HistoryJSON(owner address, limit int64) string {
	limit = clampLimit(limit)
	parts := []string{}
	for i := len(history) - 1; i >= 0 && int64(len(parts)) < limit; i-- {
		record := history[i]
		if record.owner != owner {
			continue
		}
		parts = append(parts, historyJSON(record))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// StatsJSON returns aggregate vault counters as JSON.
func StatsJSON() string {
	return "{" +
		"\"vaultAddress\":" + jsonString(chain.PackageAddress(vaultPath).String()) + "," +
		"\"vaultCoinBalanceUgnot\":" + jsonInt(vaultCoinBalance()) + "," +
		"\"accounts\":" + jsonInt(int64(len(availableBalances))) + "," +
		"\"pendingTransfers\":" + jsonInt(int64(len(pending))) + "," +
		"\"deposits\":" + jsonInt(statDeposits) + "," +
		"\"depositedUgnot\":" + jsonInt(statDepositedUgnot) + "," +
		"\"executedTransfers\":" + jsonInt(statExecuted) + "," +
		"\"executedUgnot\":" + jsonInt(statExecutedUgnot) + "," +
		"\"blockedAttempts\":" + jsonInt(statBlocked) + "," +
		"\"cancelledPending\":" + jsonInt(statCancelled) +
		"}"
}

func vaultCoinBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(vaultPath), "ugnot")
}

func pendingJSON(p *pendingTransfer) string {
	return "{" +
		"\"requestId\":" + jsonString(p.requestID) + "," +
		"\"owner\":" + jsonString(p.owner.String()) + "," +
		"\"recipient\":" + jsonString(p.recipient.String()) + "," +
		"\"amountUgnot\":" + jsonInt(p.amountUgnot) + "," +
		"\"createdHeight\":" + jsonInt(p.createdHeight) + "," +
		"\"createdUnix\":" + jsonInt(p.createdUnix) +
		"}"
}

func historyJSON(record *historyRecord) string {
	return "{" +
		"\"requestId\":" + jsonString(record.requestID) + "," +
		"\"owner\":" + jsonString(record.owner.String()) + "," +
		"\"recipient\":" + jsonString(record.recipient.String()) + "," +
		"\"amountUgnot\":" + jsonInt(record.amountUgnot) + "," +
		"\"decision\":" + jsonString(record.decision) + "," +
		"\"status\":" + jsonString(record.status) + "," +
		"\"reason\":" + jsonString(record.reason) + "," +
		"\"height\":" + jsonInt(record.height) + "," +
		"\"unix\":" + jsonInt(record.unix) +
		"}"
}

func clampLimit(limit int64) int64 {
	if limit <= 0 {
		return 25
	}
	if limit > 100 {
		return 100
	}
	return limit
}

func jsonInt(value int64) string {
	return strconv.Itoa(int(value))
}

func jsonString(value string) string {
	var b strings.Builder
	b.WriteString("\"")
	for i := 0; i < len(value); i++ {
		c := value[i]
		switch c {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if c < 0x20 {
				b.WriteString("\\u00")
				b.WriteString(hexDigit(c >> 4))
				b.WriteString(hexDigit(c & 0x0f))
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteString("\"")
	return b.String()
}

func hexDigit(value byte) string {
	if value < 10 {
		return string(rune('0' + value))
	}
	return string(rune('a' + value - 10))
}
