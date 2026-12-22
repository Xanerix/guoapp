package core

import (
	"context"
	"testing"
)

func TestModuleTracerRecordsFetchExchanges(t *testing.T) {
	directory := writeTestModule(t, `{"id":"tracetest","name":"抓包测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ method: "POST", url: "https://api.example.invalid/echo", headers: { "X-Sign": "abc" }, body: "ping" });
    return [{ id: "echo", name: response.body }];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	var exchanges []ModuleExchange
	SetModuleTracer(func(exchange ModuleExchange) { exchanges = append(exchanges, exchange) })
	defer SetModuleTracer(nil)
	if _, err := module.provider(&moduleTestHost{}).Categories(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	if len(exchanges) != 1 {
		t.Fatalf("exchanges = %+v", exchanges)
	}
	exchange := exchanges[0]
	if exchange.Module != "tracetest" || exchange.Method != "POST" || exchange.URL != "https://api.example.invalid/echo" ||
		exchange.Header["X-Sign"] != "abc" || string(exchange.Body) != "ping" ||
		exchange.Status != 200 || string(exchange.ResponseBody) != "pong ping" || exchange.ResponseHeader["X-Test"][0] != "yes" {
		t.Fatalf("exchange = %+v", exchange)
	}
}
