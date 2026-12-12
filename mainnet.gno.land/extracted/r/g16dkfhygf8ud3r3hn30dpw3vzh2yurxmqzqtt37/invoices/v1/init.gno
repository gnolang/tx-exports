package invoices


import (
	storage "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"
)

// impl is what gets registered. It embeds the writer and the reader, so their
// methods become impl's own and impl satisfies InvoiceRegistry (which is
// InvoiceWriter + InvoiceReader).
type impl struct {
	writer
	reader
}

// Ensure impl implements InvoiceRegistry
var _ storage.InvoiceRegistry = impl{}

func init(cur realm) { storage.Register(cross(cur), impl{}) }
