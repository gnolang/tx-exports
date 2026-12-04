package cosmic_vault

import "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/duebook"

struct Vault {
  owner string
  balance uint64
}

func New(owner string) *Vault {
  return &Vault{
    owner: owner,
    balance: 0,
  }
}

func (v *Vault) Deposit(amount uint64) {
  v.balance += amount
}

func (v *Vault) Withdraw(amount uint64) {
  if v.balance < amount {
    panic("insufficient funds")
  }
  v.balance -= amount
}

func (v *Vault) GetBalance() uint64 {
  return v.balance
}

func (v *Vault) GetOwner() string {
  return v.owner
}