package main

import (
	"bytes"
	"testing"
)

func TestRoute(t *testing.T) {
	for host, want := range map[string]string{"a.example.invalid": "direct", "b.example.invalid": "blocked", "c.example.invalid": "direct"} {
		config := []byte(`{"site":"` + host + `","ingress":"web","inbounds":[{"protocol":"invalid"}],"log":{"loglevel":"none"},"outbounds":[{"protocol":"freedom","tag":"pass"},{"protocol":"blackhole","tag":"drop"}],"routing":{"rules":[{"domain":["domain:a.example.invalid"],"outboundTag":"pass"},{"domain":["domain:b.example.invalid"],"outboundTag":"drop"}]}}`)
		var out bytes.Buffer
		if code := explain(config, &out); code != 0 || out.String() != want {
			t.Fatalf("route %d: %s", code, out.String())
		}
	}
}
