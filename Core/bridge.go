//go:build darwin && amelia_network_extension

// The system extension links Xray as a static library.
package main

/*
#include <stddef.h>
*/
import "C"

import (
	"os"
	"strconv"
	"sync"
	"unsafe"

	"github.com/xtls/xray-core/core"
)

var (
	mu       sync.Mutex
	instance *core.Instance
)

//export AmeliaStart
func AmeliaStart(config *C.char, length C.int, fd C.int, assets *C.char) C.int {
	mu.Lock()
	defer mu.Unlock()
	if instance != nil || config == nil || length <= 0 || length > maxConfig || fd < 0 {
		return 1
	}
	if err := os.Setenv("XRAY_TUN_FD", strconv.Itoa(int(fd))); err != nil {
		return 2
	}
	defer os.Unsetenv("XRAY_TUN_FD")
	if err := os.Setenv("XRAY_LOCATION_ASSET", C.GoString(assets)); err != nil {
		return 2
	}
	running, err := core.StartInstance("json", C.GoBytes(unsafe.Pointer(config), length))
	if err != nil {
		return 3
	}
	instance = running
	return 0
}

//export AmeliaStop
func AmeliaStop() {
	mu.Lock()
	defer mu.Unlock()
	if instance != nil {
		_ = instance.Close()
		instance = nil
	}
}
