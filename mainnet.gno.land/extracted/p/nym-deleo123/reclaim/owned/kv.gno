package owned

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/terms"
)

// KV is an owned key-value map: each (owner, key) pair is one record that only
// its owner can overwrite or delete. Use it for profile fields, settings, etc.
type KV struct {
	store *OwnedStore
	index *avl.Tree // owner + "/" + key -> record id
}

// NewKV creates an owned key-value map.
func NewKV(t terms.Terms) *KV {
	return &KV{store: New(t), index: avl.NewTree()}
}

// Store exposes the underlying OwnedStore (terms, introspection, sweep).
func (kv *KV) Store() *OwnedStore { return kv.store }

func kvKey(owner address, key string) string { return owner.String() + "/" + key }

// Set writes owner's value for key (creating or updating the record).
func (kv *KV) Set(owner address, key string, value any) {
	k := kvKey(owner, key)
	if v := kv.index.Get(k); v != nil {
		id := v.(string)
		if _, exists := kv.store.Get(id); exists {
			kv.store.Update(owner, id, value)
			return
		}
	}
	kv.index.Set(k, kv.store.Put(owner, key, value))
}

// Get reads owner's value for key.
func (kv *KV) Get(owner address, key string) (any, bool) {
	v := kv.index.Get(kvKey(owner, key))
	ok := v != nil
	if !ok {
		return nil, false
	}
	r, ok := kv.store.Get(v.(string))
	if !ok {
		return nil, false
	}
	return r.Value, true
}

// Delete releases the caller's own key. The caller signs, so the caller is refunded.
func (kv *KV) Delete(caller address, key string) {
	k := kvKey(caller, key)
	v := kv.index.Get(k)
	ok := v != nil
	if !ok {
		panic(ErrNotFound)
	}
	kv.store.Release(caller, v.(string))
	kv.index.Remove(k)
}

// ReleaseN releases up to max of the caller's keys.
func (kv *KV) ReleaseN(caller address, max int) (int, int64) {
	infos := kv.store.OwnedBy(caller, 0, max)
	var bytes int64
	for _, info := range infos {
		bytes += info.EstBytes
		kv.store.Release(caller, info.ID)
		kv.index.Remove(kvKey(caller, info.Key))
	}
	return len(infos), bytes
}
