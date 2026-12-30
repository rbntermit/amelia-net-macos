package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/xtls/xray-core/core"
)

const minimumSample = 1_000_000

type speedRequest struct {
	Outbound  map[string]any
	Interface string
	Limit     int64
}

// The only outbound is the profile under test. Never inherit OS proxies or the session's routes.
func speedCore(input speedRequest) (*core.Instance, *url.URL, error) {
	outbound := input.Outbound
	protocol, _ := outbound["protocol"].(string)
	if protocol != "vless" && protocol != "hysteria" && protocol != "socks" {
		return nil, nil, fmt.Errorf("unsupported speed profile")
	}
	if _, err := net.InterfaceByName(input.Interface); err != nil {
		return nil, nil, err
	}
	transport, _ := outbound["streamSettings"].(map[string]any)
	if transport == nil {
		transport = map[string]any{}
	}
	transport["sockopt"] = map[string]any{"interface": input.Interface}
	outbound = map[string]any{"protocol": protocol, "settings": outbound["settings"], "streamSettings": transport, "tag": "speed"}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, nil, err
	}
	address := listener.Addr().(*net.TCPAddr)
	listener.Close()
	token := make([]byte, 32)
	if _, err = rand.Read(token); err != nil {
		return nil, nil, err
	}
	user, pass := hex.EncodeToString(token[:16]), hex.EncodeToString(token[16:])
	inbound := map[string]any{"protocol": "http", "listen": "127.0.0.1", "port": address.Port,
		"settings": map[string]any{"accounts": []map[string]string{{"user": user, "pass": pass}}}}
	config, err := json.Marshal(map[string]any{"log": map[string]string{"loglevel": "none"}, "inbounds": []any{inbound}, "outbounds": []any{outbound}})
	if err != nil {
		return nil, nil, err
	}
	instance, err := core.StartInstance("json", config)
	if err != nil {
		return nil, nil, err
	}
	return instance, &url.URL{Scheme: "http", Host: address.String(), User: url.UserPassword(user, pass)}, nil
}

func speedDownload(ctx context.Context, client *http.Client, target string, limit int64) int64 {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return 0
	}
	req.Header.Set("Accept-Encoding", "identity")
	req.Header.Set("Range", "bytes=0-"+strconv.FormatInt(limit-1, 10))
	response, err := client.Do(req)
	if err != nil {
		return 0
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return 0
	}
	n, _ := io.Copy(io.Discard, io.LimitReader(response.Body, limit))
	return n
}

func speedSample(ctx context.Context, limit int64, now func() time.Time, fetch func(context.Context, string, int64) int64) float64 {
	if limit != 2_000_000 && limit != 10_000_000 {
		return 0
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	start := now()
	for _, target := range []string{"https://speed.cloudflare.com/__down?bytes=" + strconv.FormatInt(limit, 10), "https://proof.ovh.net/files/10Mb.dat"} {
		before := now()
		if ctx.Err() != nil || limit < minimumSample || before.Sub(start) >= 20*time.Second {
			break
		}
		n := fetch(ctx, target, limit)
		end := now()
		if ctx.Err() != nil || n < 0 || n > limit || end.Sub(start) > 20*time.Second {
			break
		}
		limit -= n
		if elapsed := end.Sub(before); n >= minimumSample && elapsed > 0 {
			return float64(n) * 8 / elapsed.Seconds() / 1e6
		}
	}
	return 0
}

func runSpeed(config []byte, input io.Reader, output io.Writer) int {
	var request speedRequest
	if json.Unmarshal(config, &request) != nil {
		return 65
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _, _ = io.Copy(io.Discard, input); cancel() }()
	instance, proxy, err := speedCore(request)
	if err != nil {
		return 66
	}
	defer instance.Close()
	transport := &http.Transport{Proxy: http.ProxyURL(proxy), DisableCompression: true, ResponseHeaderTimeout: 8 * time.Second, TLSHandshakeTimeout: 8 * time.Second}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	result := speedSample(ctx, request.Limit, time.Now, func(ctx context.Context, source string, left int64) int64 {
		return speedDownload(ctx, client, source, left)
	})
	if result <= 0 || ctx.Err() != nil {
		return 68
	}
	fmt.Fprintln(output, result)
	return 0
}
