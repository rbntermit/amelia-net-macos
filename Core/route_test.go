package main

import (
	"bytes"
	"fmt"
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

func TestRouteDestinationAndDNS(t *testing.T) {
	const config = `{
		"site":"%s", "ingress":"%s", "log":{"loglevel":"none"},
		"dns":{"hosts":{"edge.test.invalid":"192.0.2.10","other.test.invalid":"203.0.113.9"},"servers":["127.0.0.1"]},
		"outbounds":[{"protocol":"freedom","tag":"pass"},{"protocol":"socks","tag":"edge","settings":{"address":"127.0.0.1","port":1080}}],
		"routing":{"domainStrategy":"IPOnDemand","rules":[
			{"inboundTag":["packet"],"network":"tcp","port":443,"domain":["full:other.test.invalid"],"outboundTag":"edge"},
			{"ip":["192.0.2.0/24"],"outboundTag":"edge"}
		]}}`
	for _, tc := range []struct{ host, ingress, want string }{
		{"edge.test.invalid", "web", "proxy"},
		{"other.test.invalid", "web", "direct"},
		{"other.test.invalid", "packet", "proxy"},
	} {
		var out bytes.Buffer
		if code := explain([]byte(fmt.Sprintf(config, tc.host, tc.ingress)), &out); code != 0 || out.String() != tc.want {
			t.Fatalf("%s/%s route %d: %q, want %q", tc.host, tc.ingress, code, out.String(), tc.want)
		}
	}
}
