// Package agenttab 是 Agent Tab：给 AI agent 的链上消费限额 realm。
//
// 概念移植自 Stellar 上的 Leash：owner（人）把 ugnot 存进 realm 并设规则，
// agent（bot）只能调用 Pay，且每一笔都被合约检查：
//   - 收款方必须在 owner 管理的白名单里；
//   - 单笔不超过 per-tx 上限；
//   - 每 UTC 日累计不超过 daily 上限（按区块时间自动日切，无 keeper）；
//   - 每个收款方可有自己的日额度子上限；
//   - owner 可随时 pause 熔断、轮换 agent key。
//
// agent key 泄露的最坏情况被限额和白名单封顶；owner 提款不受 agent 限额
// 和 pause 影响，永远不会被锁在自己的钱外面。
package agenttab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// denom 是原生币单位：1 GNOT = 1,000,000 ugnot。
const denom = "ugnot"

// 默认限额（ugnot）：日限额 10 GNOT，单笔 1 GNOT。owner 部署后可改。
const (
	defaultDailyLimit = 10_000_000
	defaultPerTxLimit = 1_000_000
	maxMemoLen        = 64
	maxLogEntries     = 50
)

// payment 是一条付款记录，供 Render 展示最近流水。
type payment struct {
	To     string
	Amount int64
	Memo   string
	At     int64 // unix 秒
}

// realm 状态（顶层变量自动持久化到链上）。
var (
	owner       address
	agent       address
	dailyLimit  int64
	perTxLimit  int64
	paused      bool
	spentDay    int64 // spentToday 对应的 UTC 日编号（unix/86400）
	spentToday  int64
	payeeCap    map[string]int64 // 白名单：地址 -> 日额度子上限（0 = 无子上限）
	payeeOrder  []string         // 白名单插入顺序，供 Render 稳定展示
	payeeSpent  map[string]int64 // 键 "地址|日编号" -> 当日已付
	totalFunded int64
	totalPaid   int64
	payCount    int64
	log         []payment
)

// ownerAddress 是 owner 的地址字面量。不能用 unsafe.OriginCaller()：
// Onyx 的 inert 代码提交策略下，init() 在审批 oracle 的交易里运行，
// OriginCaller 会是审批守护进程而不是部署者，realm 会被锁死。
const ownerAddress = address("g108dlflyehgntu895lm3fwdlpeqa23dqujjxdme")

// init 在部署时运行：owner 取字面量（见上），限额取默认值，agent 待 owner 设置。
func init() {
	owner = ownerAddress
	dailyLimit = defaultDailyLimit
	perTxLimit = defaultPerTxLimit
	payeeCap = make(map[string]int64)
	payeeSpent = make(map[string]int64)
}

// ---------- 内部核心（可测：调用者、时间、banker 均由参数传入） ----------

// dayOf 把 unix 秒换算成 UTC 日编号。
func dayOf(unix int64) int64 { return unix / 86400 }

// rollover 若跨日则重置当日计数（单调：时钟回拨不重置）。
func rollover(now int64) {
	if d := dayOf(now); d > spentDay {
		spentDay = d
		spentToday = 0
	}
}

// mustOwner 校验调用者是 owner。
func mustOwner(caller address) {
	if caller != owner {
		panic("agenttab: only owner")
	}
}

// setAgent 轮换 agent key（旧 key 立即失效）。
func setAgent(caller, newAgent address) {
	mustOwner(caller)
	if newAgent == "" {
		panic("agenttab: agent address empty")
	}
	agent = newAgent
}

// setLimits 设置日限额与单笔上限（均为 ugnot，必须为正）。
func setLimits(caller address, daily, perTx int64) {
	mustOwner(caller)
	if daily <= 0 || perTx <= 0 {
		panic("agenttab: limits must be positive")
	}
	dailyLimit = daily
	perTxLimit = perTx
}

// addPayee 把地址加入白名单并设日额度子上限（cap=0 表示无子上限）。
func addPayee(caller, payee address, cap int64) {
	mustOwner(caller)
	if payee == "" {
		panic("agenttab: payee address empty")
	}
	if cap < 0 {
		panic("agenttab: cap cannot be negative")
	}
	key := payee.String()
	if _, ok := payeeCap[key]; !ok {
		payeeOrder = append(payeeOrder, key)
	}
	payeeCap[key] = cap
}

// removePayee 把地址移出白名单。
func removePayee(caller, payee address) {
	mustOwner(caller)
	key := payee.String()
	if _, ok := payeeCap[key]; !ok {
		panic("agenttab: payee not whitelisted")
	}
	delete(payeeCap, key)
	for i, k := range payeeOrder {
		if k == key {
			payeeOrder = append(payeeOrder[:i], payeeOrder[i+1:]...)
			break
		}
	}
}

// setPaused 熔断开关：pause 后 agent 一分钱也付不出去。
func setPaused(caller address, p bool) {
	mustOwner(caller)
	paused = p
}

// payeeSpentKey 拼当日某收款方的已付计数键。
func payeeSpentKey(payee string, day int64) string {
	return payee + "|" + strconv.FormatInt(day, 10)
}

// pay 是付款核心：全部检查通过后先记账、再转账（checks-effects-interactions）。
func pay(caller, to address, amount int64, memo string, now int64, b banker.Banker, realmAddr address) {
	if agent == "" || caller != agent {
		panic("agenttab: only agent can pay")
	}
	if paused {
		panic("agenttab: paused by owner")
	}
	if amount <= 0 {
		panic("agenttab: amount must be positive")
	}
	if len(memo) > maxMemoLen || strings.ContainsAny(memo, "|\n\r") {
		panic("agenttab: memo too long or contains |/newline")
	}
	capLimit, ok := payeeCap[to.String()]
	if !ok {
		panic("agenttab: payee not whitelisted")
	}
	if amount > perTxLimit {
		panic("agenttab: exceeds per-transaction limit")
	}
	rollover(now)
	if spentToday+amount > dailyLimit {
		panic("agenttab: exceeds daily limit")
	}
	spentKey := payeeSpentKey(to.String(), spentDay)
	if capLimit > 0 && payeeSpent[spentKey]+amount > capLimit {
		panic("agenttab: exceeds per-payee daily cap")
	}
	if b.GetCoin(realmAddr, denom) < amount {
		panic("agenttab: insufficient realm balance")
	}
	// 记账在前，转账在后。
	spentToday += amount
	payeeSpent[spentKey] += amount
	totalPaid += amount
	payCount++
	log = append(log, payment{To: to.String(), Amount: amount, Memo: memo, At: now})
	if len(log) > maxLogEntries {
		log = log[len(log)-maxLogEntries:]
	}
	b.SendCoins(realmAddr, to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// withdraw owner 提款：不受 agent 限额与 pause 影响。
func withdraw(caller address, amount int64, b banker.Banker, realmAddr address) {
	mustOwner(caller)
	if amount <= 0 {
		panic("agenttab: amount must be positive")
	}
	if b.GetCoin(realmAddr, denom) < amount {
		panic("agenttab: insufficient realm balance")
	}
	b.SendCoins(realmAddr, owner, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// ---------- 导出 crossing 函数（gnokey / gnoweb 调用入口） ----------

// SetAgent 轮换 agent key。
func SetAgent(cur realm, newAgent address) { setAgent(cur.Previous().Address(), newAgent) }

// SetLimits 设置日限额与单笔上限（ugnot）。
func SetLimits(cur realm, daily, perTx int64) { setLimits(cur.Previous().Address(), daily, perTx) }

// AddPayee 加入白名单并设日额度子上限（ugnot，0 = 无子上限）。
func AddPayee(cur realm, payee address, cap int64) {
	addPayee(cur.Previous().Address(), payee, cap)
}

// RemovePayee 移出白名单。
func RemovePayee(cur realm, payee address) { removePayee(cur.Previous().Address(), payee) }

// Pause 立即熔断 agent 付款。
func Pause(cur realm) { setPaused(cur.Previous().Address(), true) }

// Unpause 解除熔断。
func Unpause(cur realm) { setPaused(cur.Previous().Address(), false) }

// Fund 给 realm 充值：调用时用 -send 附带 ugnot，仅 owner 可充。
// 返回本次充值额（ugnot）。
func Fund(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("agenttab: Fund requires direct user call")
	}
	mustOwner(cur.Previous().Address())
	amt := unsafe.OriginSend().AmountOf(denom)
	if amt <= 0 {
		panic("agenttab: Fund requires -send ugnot")
	}
	totalFunded += amt
	return amt
}

// Pay agent 付款：to 必须在白名单内，amount 为 ugnot。
func Pay(cur realm, to address, amount int64, memo string) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pay(cur.Previous().Address(), to, amount, memo, time.Now().Unix(), b, cur.Address())
}

// Withdraw owner 提款 amount ugnot 回自己地址。
func Withdraw(cur realm, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	withdraw(cur.Previous().Address(), amount, b, cur.Address())
}

// ---------- 只读视图 ----------

// Owner 返回 owner 地址。
func Owner() address { return owner }

// Agent 返回当前 agent 地址（未设置时为空）。
func Agent() address { return agent }

// Limits 返回 (日限额, 单笔上限)，单位 ugnot。
func Limits() (int64, int64) { return dailyLimit, perTxLimit }

// IsPaused 返回是否熔断中。
func IsPaused() bool { return paused }

// SpentToday 返回今日已付（ugnot，跨日自动归零视角）。
func SpentToday() int64 {
	if dayOf(time.Now().Unix()) > spentDay {
		return 0
	}
	return spentToday
}

// RemainingToday 返回今日剩余额度（ugnot）。
func RemainingToday() int64 {
	r := dailyLimit - SpentToday()
	if r < 0 {
		return 0
	}
	return r
}

// IsPayee 返回地址是否在白名单。
func IsPayee(payee address) bool {
	_, ok := payeeCap[payee.String()]
	return ok
}

// PayeeCap 返回收款方日额度子上限（0 = 无子上限，未白名单也返回 0）。
func PayeeCap(payee address) int64 { return payeeCap[payee.String()] }

// PayeeSpentToday 返回某收款方今日已收（ugnot）。
func PayeeSpentToday(payee address) int64 {
	return payeeSpent[payeeSpentKey(payee.String(), dayOf(time.Now().Unix()))]
}

// fmtGNOT 把 ugnot 格式化成 GNOT 小数串（6 位小数，去尾零）。
func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}

// Render 输出状态页 Markdown（gnoweb 直接渲染）。
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Agent Tab — give your AI agent a tab, not your keys\n\n")
	if paused {
		sb.WriteString("**Status: PAUSED by owner**\n\n")
	} else {
		sb.WriteString("**Status: Active**\n\n")
	}
	sb.WriteString("- Owner: `" + owner.String() + "`\n")
	if agent == "" {
		sb.WriteString("- Agent: _not set yet (owner: call SetAgent)_\n")
	} else {
		sb.WriteString("- Agent: `" + agent.String() + "`\n")
	}
	sb.WriteString("- Daily limit: " + fmtGNOT(dailyLimit) + " GNOT, spent today " +
		fmtGNOT(SpentToday()) + ", remaining " + fmtGNOT(RemainingToday()) + "\n")
	sb.WriteString("- Per-transaction limit: " + fmtGNOT(perTxLimit) + " GNOT\n")
	sb.WriteString("- Total funded: " + fmtGNOT(totalFunded) + " GNOT, total paid: " +
		fmtGNOT(totalPaid) + " GNOT in " + strconv.FormatInt(payCount, 10) + " payments\n\n")

	sb.WriteString("## Whitelisted payees\n\n")
	if len(payeeOrder) == 0 {
		sb.WriteString("_None yet. The agent cannot pay anyone._\n\n")
	} else {
		sb.WriteString("| Payee | Daily cap (GNOT) | Spent today (GNOT) |\n|---|---|---|\n")
		for _, k := range payeeOrder {
			capStr := "—"
			if c := payeeCap[k]; c > 0 {
				capStr = fmtGNOT(c)
			}
			spent := payeeSpent[payeeSpentKey(k, dayOf(time.Now().Unix()))]
			sb.WriteString("| `" + k + "` | " + capStr + " | " + fmtGNOT(spent) + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Recent payments\n\n")
	if len(log) == 0 {
		sb.WriteString("_No payments yet._\n")
	} else {
		sb.WriteString("| Time (unix) | To | Amount (GNOT) | Memo |\n|---|---|---|---|\n")
		for i := len(log) - 1; i >= 0; i-- {
			p := log[i]
			sb.WriteString("| " + strconv.FormatInt(p.At, 10) + " | `" + p.To + "` | " +
				fmtGNOT(p.Amount) + " | " + p.Memo + " |\n")
		}
	}
	sb.WriteString("\n_Every payment above was checked on-chain: whitelist, per-transaction limit, daily limit, per-payee cap. The owner can pause or rotate the agent key at any time._\n")
	return sb.String()
}
