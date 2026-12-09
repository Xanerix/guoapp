package main

/*
#include <stdlib.h>
*/
import "C"
import (
	"duanjuapp/native/core"
	"runtime"
	"runtime/debug"
)

func init() {
	if runtime.GOOS == "android" {
		debug.SetGCPercent(150)
		debug.SetMemoryLimit(96 << 20)
		if cores := runtime.NumCPU(); cores > 4 {
			runtime.GOMAXPROCS(4)
		}
	}
}

//export DuanjuRequest
func DuanjuRequest(input *C.char) *C.char {
	if input == nil {
		return C.CString(`{"ok":false,"error":"请求为空"}`)
	}
	return C.CString(core.NativeRequest(C.GoString(input)))
}

func main() {}
