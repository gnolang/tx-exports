package multisig

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Tx struct {
	ID         uint64
	ActionType string
	Target     string
	Amount     string
	Memo       string
	Proposer   address
	Approvals  *avl.Tree // addr -> bool
	Executed   bool
	CreatedAt  int64
}

type Wallet struct {
	ID        uint64
	Name      string
	Signers   []address
	SignerSet *avl.Tree // addr -> bool
	Threshold uint64
	NextTxID  uint64
	Txs       *avl.Tree // key -> *Tx
}

var (
	wallets *avl.Tree
	nextID  uint64
)

func init() {
	wallets = avl.NewTree()
	nextID = 1
}

func keyOf(id uint64) string { return ufmt.Sprintf("%010d", id) }

func CreateMultisig(cur realm, name, signersCSV string, threshold uint64) uint64 {
	name = strings.TrimSpace(name)
	if name == "" {
		panic("multisig name required")
	}
	set := avl.NewTree()
	var list []address
	for _, raw := range strings.Split(signersCSV, ",") {
		s := strings.TrimSpace(raw)
		if s == "" || set.Has(s) {
			continue
		}
		a := address(s)
		set.Set(a.String(), true)
		list = append(list, a)
	}
	if len(list) == 0 || threshold == 0 || threshold > uint64(len(list)) {
		panic("invalid signers or threshold")
	}
	id := nextID
	nextID++
	wallets.Set(keyOf(id), &Wallet{
		ID: id, Name: name, Signers: list, SignerSet: set,
		Threshold: threshold, NextTxID: 1, Txs: avl.NewTree(),
	})
	return id
}

func mustWallet(id uint64) *Wallet {
	v := wallets.Get(keyOf(id))
	if v == nil {
		panic("multisig not found")
	}
	return v.(*Wallet)
}

func Propose(cur realm, msID uint64, actionType, target, amount, memo string) uint64 {
	caller := cur.Previous().Address()
	w := mustWallet(msID)
	if !w.SignerSet.Has(caller.String()) {
		panic("caller is not a signer")
	}
	txID := w.NextTxID
	w.NextTxID++
	ap := avl.NewTree()
	ap.Set(caller.String(), true)
	w.Txs.Set(keyOf(txID), &Tx{
		ID: txID, ActionType: actionType, Target: target, Amount: amount,
		Memo: memo, Proposer: caller, Approvals: ap, CreatedAt: runtime.ChainHeight(),
	})
	return txID
}

func Approve(cur realm, msID, txID uint64) {
	caller := cur.Previous().Address()
	w := mustWallet(msID)
	if !w.SignerSet.Has(caller.String()) {
		panic("caller is not a signer")
	}
	v := w.Txs.Get(keyOf(txID))
	if v == nil {
		panic("tx not found")
	}
	tx := v.(*Tx)
	if tx.Executed {
		panic("tx already executed")
	}
	tx.Approvals.Set(caller.String(), true)
}

func Execute(cur realm, msID, txID uint64) string {
	caller := cur.Previous().Address()
	w := mustWallet(msID)
	if !w.SignerSet.Has(caller.String()) {
		panic("caller is not a signer")
	}
	v := w.Txs.Get(keyOf(txID))
	if v == nil {
		panic("tx not found")
	}
	tx := v.(*Tx)
	if tx.Executed {
		panic("tx already executed")
	}
	if uint64(tx.Approvals.Size()) < w.Threshold {
		panic("threshold not met")
	}
	tx.Executed = true
	return ufmt.Sprintf("executed:%s:%s:%s", tx.ActionType, tx.Target, tx.Amount)
}

func Render(path string) string {
	if path == "json/multisigs" {
		var sb strings.Builder
		sb.WriteString("[")
		first := true
		wallets.Iterate("", "", func(_ string, v any) bool {
			w := v.(*Wallet)
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(ufmt.Sprintf(
				`{"id":%d,"name":%q,"threshold":%d,"signers":%d,"tx_count":%d}`,
				w.ID, w.Name, w.Threshold, len(w.Signers), w.Txs.Size(),
			))
			return false
		})
		sb.WriteString("]")
		return sb.String()
	}
	if strings.HasPrefix(path, "json/multisig/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "json/multisig/"), 10, 64)
		if err != nil {
			return `{"error":"invalid id"}`
		}
		v := wallets.Get(keyOf(id))
		if v == nil {
			return `{"error":"not found"}`
		}
		w := v.(*Wallet)
		var txs strings.Builder
		txs.WriteString("[")
		first := true
		w.Txs.Iterate("", "", func(_ string, tv any) bool {
			t := tv.(*Tx)
			if !first {
				txs.WriteString(",")
			}
			first = false
			txs.WriteString(ufmt.Sprintf(
				`{"id":%d,"action_type":%q,"target":%q,"amount":%q,"memo":%q,"approvals":%d,"executed":%v}`,
				t.ID, t.ActionType, t.Target, t.Amount, t.Memo, t.Approvals.Size(), t.Executed,
			))
			return false
		})
		txs.WriteString("]")
		return ufmt.Sprintf(
			`{"id":%d,"name":%q,"threshold":%d,"signers":%d,"txs":%s}`,
			w.ID, w.Name, w.Threshold, len(w.Signers), txs.String(),
		)
	}
	return ufmt.Sprintf("# iDOX Multisig Factory\n\nTotal Multisigs: %d\n", wallets.Size())
}
