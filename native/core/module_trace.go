package core

import (
	"sync/atomic"
	"time"
)

type ModuleExchange struct {
	Module         string
	Method         string
	URL            string
	Header         map[string]string
	Body           []byte
	Status         int
	FinalURL       string
	ResponseHeader map[string][]string
	ResponseBody   []byte
	Elapsed        time.Duration
	Err            error
}

var moduleTracer atomic.Pointer[func(ModuleExchange)]

func SetModuleTracer(trace func(ModuleExchange)) {
	if trace == nil {
		moduleTracer.Store(nil)
		return
	}
	moduleTracer.Store(&trace)
}

func traceModuleExchange(exchange ModuleExchange) {
	if trace := moduleTracer.Load(); trace != nil {
		(*trace)(exchange)
	}
}
