// The proxy process receives one private configuration through stdin and stops on EOF.
package main

import (
	"bufio"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/xtls/xray-core/core"
	_ "github.com/xtls/xray-core/main/distro/all"
)

const maxConfig = 1024 * 1024

func run() int {
	if len(os.Args) != 2 || (os.Args[1] != "session" && os.Args[1] != "check" && os.Args[1] != "speed" && os.Args[1] != "route") {
		return 64
	}
	input := bufio.NewReaderSize(os.Stdin, maxConfig)
	config, err := input.ReadSlice('\n')
	if err != nil {
		return 65
	}
	if os.Args[1] == "route" {
		return explain(config, os.Stdout)
	}
	if os.Args[1] == "speed" {
		return runSpeed(config, input, os.Stdout)
	}
	running, err := core.StartInstance("json", config)
	if err != nil {
		return 66
	}
	defer running.Close()
	if os.Args[1] == "check" {
		return 0
	}
	halt := make(chan os.Signal, 1)
	signal.Notify(halt, syscall.SIGTERM, syscall.SIGINT)
	defer signal.Stop(halt)
	if _, err = os.Stdout.Write([]byte{1}); err != nil {
		return 67
	}
	eof := make(chan struct{})
	go func() {
		_, _ = io.Copy(io.Discard, input)
		close(eof)
	}()
	select {
	case <-halt:
	case <-eof:
	}
	return 0
}

func main() {
	os.Exit(run())
}
