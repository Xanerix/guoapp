package core

import (
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"path"
	"slices"
	"strings"
	"time"
)

type nativeSystemProxy struct {
	HTTP   string   `json:"http"`
	HTTPS  string   `json:"https"`
	Bypass []string `json:"bypass"`
	PAC    bool     `json:"pac"`
	PACURL string   `json:"-"`
}

func (router *proxyRouter) resolveSystem(request *http.Request) (*url.URL, error) {
	system := router.systemSettings()
	if system.PACURL != "" {
		address, err := platformPACProxy(system.PACURL, request.URL)
		if err == nil {
			return address, nil
		}
		router.reportPACFailure(request.URL.Hostname(), err)
	}
	return system.resolve(request)
}

func (router *proxyRouter) reportPACFailure(host string, err error) {
	message := err.Error()
	router.mu.Lock()
	if router.pacFailures == nil || len(router.pacFailures) >= 64 {
		router.pacFailures = map[string]time.Time{}
	}
	last, seen := router.pacFailures[message]
	if seen && time.Since(last) < 5*time.Minute {
		router.mu.Unlock()
		return
	}
	router.pacFailures[message] = time.Now()
	record := router.record
	router.mu.Unlock()
	if record != nil {
		record(diagnosticEvent{Event: "proxy.pac_failed", Level: "warning", Host: host,
			Message: "自动代理脚本解析失败，已改用系统静态代理、环境变量或直连：" + message})
	}
}

func (proxy nativeSystemProxy) resolve(request *http.Request) (*url.URL, error) {
	host := strings.ToLower(request.URL.Hostname())
	for _, exception := range proxy.Bypass {
		exception = strings.ToLower(strings.TrimSpace(exception))
		if exception == "<local>" && !strings.Contains(host, ".") && net.ParseIP(host) == nil {
			return nil, nil
		}
		if matched, _ := path.Match(exception, host); exception != "" && matched {
			return nil, nil
		}
	}
	address := proxy.HTTP
	if request.URL.Scheme == "https" {
		address = proxy.HTTPS
	}
	if address == "" {
		if proxy.PAC && proxy.PACURL == "" {
			return nil, errors.New("系统使用自动代理脚本，请在网络设置中配置手动代理或选择直连")
		}
		return http.ProxyFromEnvironment(request)
	}
	return url.Parse(address)
}

func (router *proxyRouter) systemSettings() nativeSystemProxy {
	router.mu.Lock()
	defer router.mu.Unlock()
	if !router.systemOverride && time.Since(router.systemRead) > 30*time.Second {
		router.system = platformSystemProxy()
		router.systemRead = time.Now()
	}
	return router.system
}

func (router *proxyRouter) resetCache() {
	router.mu.Lock()
	router.systemRead = time.Time{}
	router.pacFailures = nil
	router.mu.Unlock()
}

func (engine *nativeEngine) updateSystemProxy(proxy nativeSystemProxy) (bool, error) {
	for _, address := range []string{proxy.HTTP, proxy.HTTPS} {
		if address == "" {
			continue
		}
		settings := defaultResourceSettings()
		settings.ProxyMode, settings.ProxyURL = "manual", address
		if err := settings.validate(); err != nil {
			return false, err
		}
	}
	if len(proxy.Bypass) > 1000 {
		return false, errors.New("系统代理排除列表过长")
	}
	router := engine.downloader.proxyRouter
	router.mu.Lock()
	if router.systemOverride && router.system.HTTP == proxy.HTTP && router.system.HTTPS == proxy.HTTPS &&
		router.system.PAC == proxy.PAC && slices.Equal(router.system.Bypass, proxy.Bypass) {
		router.mu.Unlock()
		return false, nil
	}
	router.system, router.systemOverride = proxy, true
	mode := router.mode
	router.mu.Unlock()
	engine.resetNetwork()
	engine.downloader.recordDiagnostic(diagnosticEvent{
		Event: "proxy.system_updated", Level: "info",
		Message: fmt.Sprintf("系统代理已同步 mode=%s static=%t pac=%t", mode, proxy.HTTP != "" || proxy.HTTPS != "", proxy.PAC),
	})
	return true, nil
}
