package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/xtls/xray-core/core"
)

func TestSpeedBudget(t *testing.T) {
	for _, limit := range []int64{2_000_000, 10_000_000} {
		now := time.Now()
		calls := 0
		result := speedSample(context.Background(), limit, func() time.Time { return now }, func(ctx context.Context, target string, left int64) int64 {
			calls++
			now = now.Add(time.Second)
			if calls == 1 {
				if !strings.Contains(target, "speed.cloudflare.com") || left != limit {
					t.Fatal("primary")
				}
				return 700_000
			}
			if left != limit-700_000 || !strings.Contains(target, "proof.ovh.net") {
				t.Fatal("shared budget")
			}
			return minimumSample
		})
		if calls != 2 || result != 8 {
			t.Fatal("fallback or rate")
		}
	}
	for _, pause := range []time.Duration{time.Second, 21 * time.Second} {
		now := time.Now()
		result := speedSample(context.Background(), 2_000_000, func() time.Time { return now }, func(context.Context, string, int64) int64 {
			now = now.Add(pause)
			if pause > time.Second {
				return 1_000_000
			}
			return 600_000
		})
		if result != 0 {
			t.Fatal("late or pooled partial response")
		}
	}
}

func TestSpeedCancelAndCap(t *testing.T) {
	start := make(chan struct{})
	stopped := make(chan struct{})
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/hang" {
			close(start)
			<-r.Context().Done()
			close(stopped)
			return
		}
		if r.Header.Get("Range") != "bytes=0-999999" {
			t.Error("wrong range")
		}
		_, _ = io.WriteString(w, strings.Repeat("x", 2_000_000))
	}))
	defer server.Close()
	if speedDownload(context.Background(), server.Client(), server.URL, 1_000_000) != 1_000_000 {
		t.Fatal("read cap")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go speedDownload(ctx, server.Client(), server.URL+"/hang", 2_000_000)
	select {
	case <-start:
	case <-time.After(3 * time.Second):
		t.Fatal("request did not start")
	}
	cancel()
	select {
	case <-stopped:
	case <-time.After(3 * time.Second):
		t.Fatal("request survived cancellation")
	}
}

func TestSpeedIsolatedXray(t *testing.T) {
	interfaces, err := net.Interfaces()
	if err != nil {
		t.Fatal(err)
	}
	var loop string
	for _, iface := range interfaces {
		if iface.Flags&net.FlagLoopback != 0 {
			loop = iface.Name
			break
		}
	}
	if loop == "" {
		t.Fatal("no loopback")
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	config, _ := json.Marshal(map[string]any{"log": map[string]string{"loglevel": "none"}, "inbounds": []any{map[string]any{"listen": "127.0.0.1", "port": port, "protocol": "socks", "settings": map[string]string{"auth": "noauth"}}}, "outbounds": []any{map[string]string{"protocol": "freedom"}}})
	peer, err := core.StartInstance("json", config)
	if err != nil {
		t.Fatal("peer startup")
	}
	defer peer.Close()
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = io.WriteString(w, "ok") }))
	defer server.Close()
	outbound := map[string]any{"protocol": "socks", "settings": map[string]any{"address": "127.0.0.1", "port": port}}
	instance, proxy, err := speedCore(speedRequest{Interface: loop, Outbound: outbound})
	if err != nil {
		t.Fatal("test core startup")
	}
	defer instance.Close()
	client := server.Client()
	client.Timeout = 3 * time.Second
	transport := client.Transport.(*http.Transport)
	transport.DisableKeepAlives = true
	transport.Proxy = http.ProxyURL(proxy)
	if speedDownload(context.Background(), client, server.URL, 100) != 2 {
		t.Fatal("tunnel")
	}
	anonymous := *proxy
	anonymous.User = nil
	denied := transport.Clone()
	denied.Proxy = http.ProxyURL(&anonymous)
	if speedDownload(context.Background(), &http.Client{Transport: denied, Timeout: 3 * time.Second}, server.URL, 100) != 0 {
		t.Fatal("anonymous client")
	}
	peer.Close()
	if speedDownload(context.Background(), client, server.URL, 100) != 0 {
		t.Fatal("direct fallback")
	}
	instance.Close()
	next, err := net.Listen("tcp4", proxy.Host)
	if err != nil {
		t.Fatal("port not released")
	}
	next.Close()
}
