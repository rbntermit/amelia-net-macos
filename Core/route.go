package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"

	routes "github.com/xtls/xray-core/app/router/session"
	"github.com/xtls/xray-core/common"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/session"
	"github.com/xtls/xray-core/core"
)

// Ask the same Xray router (including DNS and geodata), never expose a user tag
// or address, and don't create any real listeners in the diagnostic instance.
func explain(config []byte, output io.Writer) int {
	var doc map[string]any
	if json.Unmarshal(config, &doc) != nil {
		return 65
	}
	host, _ := doc["site"].(string)
	ingress, _ := doc["ingress"].(string)
	if host == "" || (ingress != "packet" && ingress != "web") {
		return 65
	}
	delete(doc, "inbounds")
	delete(doc, "site")
	delete(doc, "ingress")
	raw, err := json.Marshal(doc)
	if err != nil {
		return 65
	}
	engine, err := core.StartInstance("json", raw)
	if err != nil {
		return 66
	}
	defer engine.Close()
	dst := xnet.TCPDestination(xnet.DomainAddress(host), 443)
	ctx := session.ContextWithInbound(context.Background(), &session.Inbound{Tag: ingress})
	ctx = session.ContextWithOutbounds(ctx, []*session.Outbound{{Target: dst, OriginalTarget: dst}})
	route, err := engine.Router.PickRoute(routes.AsRoutingContext(ctx))
	if err != nil && !errors.Is(err, common.ErrNoClue) {
		return 67
	}
	rows, _ := doc["outbounds"].([]any)
	for _, row := range rows {
		ob, _ := row.(map[string]any)
		if route != nil && ob["tag"] != route.GetOutboundTag() {
			continue
		}
		switch ob["protocol"] {
		case "freedom":
			fmt.Fprint(output, "direct")
		case "blackhole":
			fmt.Fprint(output, "blocked")
		case "vless", "hysteria", "socks":
			fmt.Fprint(output, "proxy")
		default:
			return 68
		}
		return 0
	}
	return 68
}
