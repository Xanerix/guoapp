package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/publicsuffix"
)

const (
	dynamicHostModeDiscovered = "discovered"
	dynamicHostModeScript     = "script"
	dynamicHostsDefaultMax    = 4
	dynamicHostsMaxLimit      = 8
	dynamicDiscoveryMaxHosts  = 128
	dynamicDiscoveryTTL       = 24 * time.Hour
	dynamicDiscoveryScanBytes = 4 << 20
	dynamicHostsDirectory     = ".dynamic-hosts"
	dynamicRedirectHopLimit   = 5
)

type ModuleDynamicHosts struct {
	Mode              string   `json:"mode"`
	Sources           []string `json:"sources,omitempty"`
	Max               int      `json:"max,omitempty"`
	HTTPSOnly         *bool    `json:"httpsOnly,omitempty"`
	IncludeSubdomains bool     `json:"includeSubdomains,omitempty"`
}

type dynamicHostRecord struct {
	StateID     string   `json:"stateId,omitempty"`
	Fingerprint string   `json:"fingerprint"`
	Hosts       []string `json:"hosts"`
	UpdatedAt   string   `json:"updatedAt,omitempty"`
}

type dynamicHostEntry struct {
	host  string
	scope string
}

type publicNetworkOnlyKey struct{}
type redirectValidatorKey struct{}

type publicNetworkGuard struct {
	mu      sync.Mutex
	proxies map[string]bool
}

func (guard *publicNetworkGuard) allowProxy(address string) {
	if address == "" {
		return
	}
	guard.mu.Lock()
	if guard.proxies == nil {
		guard.proxies = map[string]bool{}
	}
	guard.proxies[strings.ToLower(address)] = true
	guard.mu.Unlock()
}

func (guard *publicNetworkGuard) isAllowedProxy(address string) bool {
	guard.mu.Lock()
	defer guard.mu.Unlock()
	return guard.proxies[strings.ToLower(address)]
}

var (
	dynamicURLPattern      = regexp.MustCompile(`(?i)\b(https?)://([a-z0-9](?:[a-z0-9.-]*[a-z0-9])?)(?::(\d{1,5}))?(?:[/?#"'\\\s<>]|$)`)
	reservedDynamicDomains = map[string]bool{
		"localhost":   true,
		"local":       true,
		"localdomain": true,
		"internal":    true,
		"intranet":    true,
		"corp":        true,
		"home":        true,
		"lan":         true,
		"arpa":        true,
		"invalid":     true,
		"test":        true,
		"example":     true,
	}
	sensitiveRedirectHeaders = []string{
		"Authorization",
		"Cookie",
		"Proxy-Authorization",
		"X-Preview-Token",
	}
)

func (cfg *ModuleDynamicHosts) effectiveMax() int {
	if cfg == nil || cfg.Max <= 0 {
		return dynamicHostsDefaultMax
	}
	return cfg.Max
}

func (cfg *ModuleDynamicHosts) httpsOnly() bool {
	return cfg == nil || cfg.HTTPSOnly == nil || *cfg.HTTPSOnly
}

func (cfg *ModuleDynamicHosts) fingerprint() string {
	if cfg == nil {
		return ""
	}
	sources := slices.Clone(cfg.Sources)
	slices.Sort(sources)
	payload, _ := json.Marshal(struct {
		Mode              string   `json:"mode"`
		Sources           []string `json:"sources"`
		Max               int      `json:"max"`
		HTTPSOnly         bool     `json:"httpsOnly"`
		IncludeSubdomains bool     `json:"includeSubdomains"`
	}{
		Mode:              cfg.Mode,
		Sources:           sources,
		Max:               cfg.effectiveMax(),
		HTTPSOnly:         cfg.httpsOnly(),
		IncludeSubdomains: cfg.IncludeSubdomains,
	})
	sum := sha256.Sum256(payload)
	return hex.EncodeToString(sum[:])
}

func validateDynamicHosts(manifest *ModuleManifest) error {
	cfg := manifest.DynamicHosts
	if cfg == nil {
		return nil
	}
	if manifest.API < 2 {
		return errors.New("dynamicHosts 需要模块接口版本 2")
	}
	cfg.Mode = strings.ToLower(strings.TrimSpace(cfg.Mode))
	if cfg.Mode != dynamicHostModeDiscovered && cfg.Mode != dynamicHostModeScript {
		return fmt.Errorf("不支持的 dynamicHosts.mode %q", cfg.Mode)
	}
	if cfg.Max < 0 || cfg.Max > dynamicHostsMaxLimit {
		return fmt.Errorf("dynamicHosts.max 须在 1 到 %d 之间", dynamicHostsMaxLimit)
	}
	if cfg.Mode == dynamicHostModeScript {
		if len(cfg.Sources) > 0 {
			return errors.New("dynamicHosts 的 script 模式不能声明 sources")
		}
		return nil
	}
	if len(cfg.Sources) == 0 {
		return errors.New("dynamicHosts 的 discovered 模式须声明至少一个 sources")
	}
	normalized := make([]string, 0, len(cfg.Sources))
	seen := map[string]bool{}
	for _, raw := range cfg.Sources {
		entry, err := normalizeDynamicSource(raw, manifest.Hosts, cfg.httpsOnly())
		if err != nil {
			return err
		}
		if !seen[entry] {
			seen[entry] = true
			normalized = append(normalized, entry)
		}
	}
	cfg.Sources = normalized
	return nil
}

func normalizeDynamicSource(raw string, staticHosts []string, httpsOnly bool) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", errors.New("dynamicHosts.sources 包含空项")
	}
	if strings.Contains(trimmed, "://") {
		parsed, err := url.Parse(trimmed)
		if err != nil || parsed.User != nil || parsed.Hostname() == "" || parsed.RawQuery != "" || parsed.Fragment != "" {
			return "", fmt.Errorf("dynamicHosts.sources 地址无效：%s", raw)
		}
		scheme := strings.ToLower(parsed.Scheme)
		if scheme != "https" && (httpsOnly || scheme != "http") {
			return "", fmt.Errorf("dynamicHosts.sources 协议不允许：%s", raw)
		}
		host := strings.ToLower(strings.TrimSuffix(parsed.Hostname(), "."))
		if !staticHostsAllow(staticHosts, host) {
			return "", fmt.Errorf("dynamicHosts.sources 中的 %s 须同时声明在 hosts 中", host)
		}
		if port := parsed.Port(); port != "" && !isStandardPort(scheme, port) {
			return "", fmt.Errorf("dynamicHosts.sources 不支持非标准端口：%s", raw)
		}
		if hasDotPathSegment(parsed.Path) {
			return "", fmt.Errorf("dynamicHosts.sources 路径无效：%s", raw)
		}
		canonical := scheme + "://" + host
		if parsed.Path != "" {
			canonical += parsed.Path
		}
		return canonical, nil
	}
	pattern := strings.ToLower(strings.TrimSuffix(trimmed, "."))
	if strings.ContainsAny(pattern, "/:?# \t\r\n") {
		return "", fmt.Errorf("dynamicHosts.sources 格式无效：%s", raw)
	}
	if !staticHostsCoverPattern(staticHosts, pattern) {
		return "", fmt.Errorf("dynamicHosts.sources 中的 %s 须同时声明在 hosts 中", pattern)
	}
	return pattern, nil
}

func hasDotPathSegment(rawPath string) bool {
	for _, segment := range strings.Split(rawPath, "/") {
		if segment == "." || segment == ".." {
			return true
		}
	}
	return false
}

func isStandardPort(scheme, port string) bool {
	if port == "" {
		return true
	}
	return (scheme == "https" && port == "443") || (scheme == "http" && port == "80")
}

func staticHostsAllow(patterns []string, host string) bool {
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" {
		return false
	}
	for _, pattern := range patterns {
		pattern = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(pattern), "."))
		if suffix, wildcard := strings.CutPrefix(pattern, "*"); wildcard && strings.HasPrefix(suffix, ".") && strings.HasSuffix(host, suffix) && len(host) > len(suffix) {
			return true
		}
		if pattern != "" && pattern == host {
			return true
		}
	}
	return false
}

func staticHostsCoverPattern(staticHosts []string, sourcePattern string) bool {
	if suffix, wildcard := strings.CutPrefix(sourcePattern, "*"); wildcard {
		if !strings.HasPrefix(suffix, ".") || len(suffix) <= 1 || strings.Contains(suffix, "*") {
			return false
		}
		for _, hostPattern := range staticHosts {
			hostPattern = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(hostPattern), "."))
			hostSuffix, hostWildcard := strings.CutPrefix(hostPattern, "*")
			if hostWildcard && strings.HasPrefix(hostSuffix, ".") && (suffix == hostSuffix || strings.HasSuffix(suffix, hostSuffix)) {
				return true
			}
		}
		return false
	}
	return !strings.Contains(sourcePattern, "*") && staticHostsAllow(staticHosts, sourcePattern)
}

func sourceMatchesURL(sources []string, rawURL string) bool {
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || parsed.Hostname() == "" {
		return false
	}
	scheme := strings.ToLower(parsed.Scheme)
	host := strings.ToLower(strings.TrimSuffix(parsed.Hostname(), "."))
	port := parsed.Port()
	if !isStandardPort(scheme, port) {
		return false
	}
	cleanTargetPath := path.Clean("/" + parsed.Path)
	if strings.HasSuffix(parsed.Path, "/") && !strings.HasSuffix(cleanTargetPath, "/") {
		cleanTargetPath += "/"
	}
	for _, source := range sources {
		if strings.Contains(source, "://") {
			rule, err := url.Parse(source)
			if err != nil {
				continue
			}
			if !strings.EqualFold(rule.Scheme, scheme) || !strings.EqualFold(rule.Hostname(), host) {
				continue
			}
			if rule.Path == "" {
				return true
			}
			if strings.HasSuffix(rule.Path, "/") {
				if strings.HasPrefix(cleanTargetPath, rule.Path) {
					return true
				}
			} else if cleanTargetPath == rule.Path {
				return true
			}
			continue
		}
		if staticHostsAllow([]string{source}, host) {
			return true
		}
	}
	return false
}

func normalizeDynamicHost(raw string) (string, error) {
	host := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(raw), "."))
	if host == "" || len(host) > 253 {
		return "", errors.New("动态域名无效")
	}
	if strings.ContainsAny(host, " \t\r\n/:?#*@[]") {
		return "", fmt.Errorf("动态域名格式无效：%s", raw)
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return "", fmt.Errorf("动态域名不能使用 IP 地址：%s", raw)
	}
	labels := strings.Split(host, ".")
	if len(labels) < 2 {
		return "", fmt.Errorf("动态域名须包含完整域名后缀：%s", raw)
	}
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return "", fmt.Errorf("动态域名格式无效：%s", raw)
		}
		for index := 0; index < len(label); index++ {
			ch := label[index]
			if !((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-') {
				return "", fmt.Errorf("动态域名包含非法字符：%s", raw)
			}
		}
	}
	if reservedDynamicDomains[labels[len(labels)-1]] {
		return "", fmt.Errorf("动态域名不能使用保留后缀：%s", raw)
	}
	suffix, icann := publicsuffix.PublicSuffix(host)
	if !icann && !strings.Contains(suffix, ".") {
		return "", fmt.Errorf("动态域名必须使用公网顶级域名：%s", raw)
	}
	etld1, err := publicsuffix.EffectiveTLDPlusOne(host)
	if err != nil || etld1 == "" {
		return "", fmt.Errorf("动态域名不能是公共后缀：%s", raw)
	}
	return host, nil
}

func dynamicHostScope(host string, includeSubdomains bool) string {
	if !includeSubdomains {
		return host
	}
	if trimmed, ok := strings.CutPrefix(host, "www."); ok {
		if _, err := normalizeDynamicHost(trimmed); err == nil {
			return trimmed
		}
	}
	return host
}

func buildDynamicHostEntries(hosts []string, includeSubdomains bool) []dynamicHostEntry {
	entries := make([]dynamicHostEntry, 0, len(hosts))
	for _, host := range hosts {
		entries = append(entries, dynamicHostEntry{
			host:  host,
			scope: dynamicHostScope(host, includeSubdomains),
		})
	}
	return entries
}

func dynamicHostMatches(entries []dynamicHostEntry, includeSubdomains bool, host string) bool {
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" {
		return false
	}
	for _, entry := range entries {
		if host == entry.host || host == entry.scope {
			return true
		}
		if includeSubdomains && strings.HasSuffix(host, "."+entry.scope) {
			return true
		}
	}
	return false
}

func extractDiscoveredHosts(body []byte, contentType string, httpsOnly bool) []string {
	if len(body) == 0 || !isDiscoverableContentType(contentType) {
		return nil
	}
	if len(body) > dynamicDiscoveryScanBytes {
		body = body[:dynamicDiscoveryScanBytes]
	}
	normalized := strings.ReplaceAll(string(body), `\/`, `/`)
	matches := dynamicURLPattern.FindAllStringSubmatch(normalized, -1)
	if len(matches) == 0 {
		return nil
	}
	found := make([]string, 0, min(len(matches), dynamicDiscoveryMaxHosts))
	seen := map[string]bool{}
	for _, match := range matches {
		if len(match) < 4 {
			continue
		}
		scheme := strings.ToLower(match[1])
		if httpsOnly && scheme != "https" {
			continue
		}
		if !isStandardPort(scheme, match[3]) {
			continue
		}
		host, err := normalizeDynamicHost(match[2])
		if err != nil || seen[host] {
			continue
		}
		seen[host] = true
		found = append(found, host)
		if len(found) >= dynamicDiscoveryMaxHosts {
			break
		}
	}
	return found
}

func isDiscoverableContentType(contentType string) bool {
	trimmed := strings.ToLower(strings.TrimSpace(contentType))
	if trimmed == "" {
		return true
	}
	if idx := strings.IndexByte(trimmed, ';'); idx >= 0 {
		trimmed = strings.TrimSpace(trimmed[:idx])
	}
	return strings.HasPrefix(trimmed, "text/") ||
		trimmed == "application/json" ||
		trimmed == "application/javascript" ||
		trimmed == "application/x-javascript" ||
		trimmed == "application/xml" ||
		trimmed == "application/xhtml+xml" ||
		strings.HasSuffix(trimmed, "+json") ||
		strings.HasSuffix(trimmed, "+xml")
}

func extractDiscoveredHostFromURL(baseURL, rawRef string, httpsOnly bool) string {
	rawRef = strings.TrimSpace(rawRef)
	if rawRef == "" {
		return ""
	}
	ref, err := url.Parse(rawRef)
	if err != nil {
		return ""
	}
	target := ref
	if !ref.IsAbs() && baseURL != "" {
		if base, baseErr := url.Parse(baseURL); baseErr == nil {
			target = base.ResolveReference(ref)
		}
	}
	scheme := strings.ToLower(target.Scheme)
	if scheme != "https" && (httpsOnly || scheme != "http") {
		return ""
	}
	if target.User != nil || !isStandardPort(scheme, target.Port()) {
		return ""
	}
	host, err := normalizeDynamicHost(target.Hostname())
	if err != nil {
		return ""
	}
	return host
}

func (module *jsModule) dynamicHostsSnapshot() []string {
	module.dynamicMu.RLock()
	defer module.dynamicMu.RUnlock()
	if len(module.dynamicEntries) == 0 {
		return nil
	}
	out := make([]string, len(module.dynamicEntries))
	for index, entry := range module.dynamicEntries {
		out[index] = entry.host
	}
	return out
}

func (module *jsModule) discoveredHostsSnapshot() []string {
	module.dynamicMu.Lock()
	defer module.dynamicMu.Unlock()
	now := time.Now()
	out := make([]string, 0, len(module.discovered))
	for host, expires := range module.discovered {
		if !now.Before(expires) {
			delete(module.discovered, host)
			continue
		}
		out = append(out, host)
	}
	slices.Sort(out)
	return out
}

func (module *jsModule) recordDiscoveredHosts(hosts ...string) {
	cfg := module.manifest.DynamicHosts
	if cfg == nil || cfg.Mode != dynamicHostModeDiscovered || len(hosts) == 0 {
		return
	}
	now := time.Now()
	expires := now.Add(dynamicDiscoveryTTL)
	module.dynamicMu.Lock()
	defer module.dynamicMu.Unlock()
	if module.discovered == nil {
		module.discovered = map[string]time.Time{}
	}
	for host, exp := range module.discovered {
		if !now.Before(exp) {
			delete(module.discovered, host)
		}
	}
	for _, raw := range hosts {
		host, err := normalizeDynamicHost(raw)
		if err != nil {
			continue
		}
		if _, exists := module.discovered[host]; !exists && len(module.discovered) >= dynamicDiscoveryMaxHosts {
			var oldestHost string
			var oldestTime time.Time
			for candidate, exp := range module.discovered {
				if oldestHost == "" || exp.Before(oldestTime) {
					oldestHost, oldestTime = candidate, exp
				}
			}
			if oldestHost != "" {
				delete(module.discovered, oldestHost)
			}
		}
		module.discovered[host] = expires
	}
}

func (module *jsModule) setDynamicHosts(rawHosts []string, persist func([]string) error) ([]string, error) {
	cfg := module.manifest.DynamicHosts
	if cfg == nil {
		return nil, errors.New("模块清单未声明 dynamicHosts")
	}
	if len(rawHosts) > cfg.effectiveMax() {
		return nil, fmt.Errorf("动态域名数量超过上限 %d", cfg.effectiveMax())
	}
	now := time.Now()
	module.dynamicMu.Lock()
	existing := make(map[string]bool, len(module.dynamicEntries))
	for _, entry := range module.dynamicEntries {
		existing[entry.host] = true
	}
	discovered := make(map[string]bool, len(module.discovered))
	for host, exp := range module.discovered {
		if now.Before(exp) {
			discovered[host] = true
		} else {
			delete(module.discovered, host)
		}
	}
	module.dynamicMu.Unlock()

	normalized := make([]string, 0, len(rawHosts))
	seen := map[string]bool{}
	for _, raw := range rawHosts {
		host, err := normalizeDynamicHost(raw)
		if err != nil {
			return nil, err
		}
		if seen[host] {
			continue
		}
		if owner, taken := staticOwnerForHost(host, module.manifest.ID); taken {
			return nil, fmt.Errorf("动态域名 %s 已被站源 %s 静态声明", host, owner)
		}
		if cfg.Mode == dynamicHostModeDiscovered && !discovered[host] && !existing[host] && !staticHostsAllow(module.manifest.Hosts, host) {
			return nil, fmt.Errorf("动态域名 %s 未由清单声明的导航源发现", host)
		}
		seen[host] = true
		normalized = append(normalized, host)
	}
	if len(normalized) > cfg.effectiveMax() {
		return nil, fmt.Errorf("动态域名数量超过上限 %d", cfg.effectiveMax())
	}
	if persist != nil {
		if err := persist(normalized); err != nil {
			return nil, err
		}
	}
	entries := buildDynamicHostEntries(normalized, cfg.IncludeSubdomains)
	module.dynamicMu.Lock()
	module.dynamicEntries = entries
	module.dynamicMu.Unlock()
	return normalized, nil
}

func (module *jsModule) restoreDynamicHosts(hosts []string) {
	cfg := module.manifest.DynamicHosts
	if cfg == nil || len(hosts) == 0 {
		return
	}
	normalized := make([]string, 0, min(len(hosts), cfg.effectiveMax()))
	seen := map[string]bool{}
	for _, raw := range hosts {
		host, err := normalizeDynamicHost(raw)
		if err != nil || seen[host] {
			continue
		}
		if _, taken := staticOwnerForHost(host, module.manifest.ID); taken {
			continue
		}
		seen[host] = true
		normalized = append(normalized, host)
		if len(normalized) >= cfg.effectiveMax() {
			break
		}
	}
	entries := buildDynamicHostEntries(normalized, cfg.IncludeSubdomains)
	module.dynamicMu.Lock()
	module.dynamicEntries = entries
	module.dynamicMu.Unlock()
}

func (module *jsModule) allowsStaticHost(host string) bool {
	return staticHostsAllow(module.manifest.Hosts, host)
}

func (module *jsModule) allowsDynamicHost(host string) bool {
	cfg := module.manifest.DynamicHosts
	if cfg == nil {
		return false
	}
	module.dynamicMu.RLock()
	defer module.dynamicMu.RUnlock()
	return dynamicHostMatches(module.dynamicEntries, cfg.IncludeSubdomains, host)
}

func (module *jsModule) allowsURL(address *url.URL) (allowed bool, dynamic bool) {
	if address == nil {
		return false, false
	}
	scheme := strings.ToLower(address.Scheme)
	if scheme != "https" && scheme != "http" {
		return false, false
	}
	host := strings.ToLower(strings.TrimSuffix(address.Hostname(), "."))
	if host == "" {
		return false, false
	}
	if module.allowsStaticHost(host) {
		return true, false
	}
	cfg := module.manifest.DynamicHosts
	if cfg == nil {
		return false, false
	}
	if address.User != nil {
		return false, false
	}
	if cfg.httpsOnly() && scheme != "https" {
		return false, false
	}
	if !isStandardPort(scheme, address.Port()) {
		return false, false
	}
	if module.allowsDynamicHost(host) {
		return true, true
	}
	return false, false
}

func (d *Downloader) dynamicHostsPath(id string) string {
	return filepath.Join(d.moduleRoot(), dynamicHostsDirectory, id+".json")
}

func (d *Downloader) loadModuleDynamicHosts(module *jsModule) {
	if d == nil || d.cfg.dataDir == "" || module == nil {
		return
	}
	file := d.dynamicHostsPath(module.manifest.ID)
	cfg := module.manifest.DynamicHosts
	if cfg == nil {
		_ = os.Remove(file)
		return
	}
	raw, err := os.ReadFile(file)
	if err != nil {
		return
	}
	var record dynamicHostRecord
	if json.Unmarshal(raw, &record) != nil || record.StateID != module.origin.StateID || record.Fingerprint != cfg.fingerprint() {
		_ = os.Remove(file)
		return
	}
	module.restoreDynamicHosts(record.Hosts)
}

func (d *Downloader) readStoredDynamicHosts(module *jsModule) []string {
	if d == nil || d.cfg.dataDir == "" || module == nil || module.manifest.DynamicHosts == nil {
		return nil
	}
	raw, err := os.ReadFile(d.dynamicHostsPath(module.manifest.ID))
	if err != nil {
		return nil
	}
	var record dynamicHostRecord
	if json.Unmarshal(raw, &record) != nil || record.StateID != module.origin.StateID || record.Fingerprint != module.manifest.DynamicHosts.fingerprint() {
		return nil
	}
	return record.Hosts
}

func (d *Downloader) saveModuleDynamicHosts(module *jsModule, hosts []string) error {
	if d == nil || d.cfg.dataDir == "" || module == nil || module.manifest.DynamicHosts == nil {
		return nil
	}
	loadedModules.files.RLock()
	defer loadedModules.files.RUnlock()
	origin, err := readModuleOrigin(filepath.Join(d.moduleRoot(), module.manifest.ID))
	if err != nil || origin != module.origin {
		return ErrSourceUnavailable
	}
	file := d.dynamicHostsPath(module.manifest.ID)
	if len(hosts) == 0 {
		if err := os.Remove(file); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		return err
	}
	data, err := json.Marshal(dynamicHostRecord{
		StateID:     module.origin.StateID,
		Fingerprint: module.manifest.DynamicHosts.fingerprint(),
		Hosts:       hosts,
		UpdatedAt:   time.Now().UTC().Format(time.RFC3339),
	})
	if err != nil {
		return err
	}
	return nativeDownloadWrite(file, data)
}

func (d *Downloader) removeModuleDynamicHosts(id string) {
	if d == nil || d.cfg.dataDir == "" || id == "" {
		return
	}
	_ = os.Remove(d.dynamicHostsPath(id))
}

func withPublicNetworkOnly(ctx context.Context) context.Context {
	if publicNetworkState(ctx) != nil {
		return ctx
	}
	return context.WithValue(ctx, publicNetworkOnlyKey{}, &publicNetworkGuard{})
}

func publicNetworkState(ctx context.Context) *publicNetworkGuard {
	if ctx == nil {
		return nil
	}
	guard, _ := ctx.Value(publicNetworkOnlyKey{}).(*publicNetworkGuard)
	return guard
}

func requiresPublicNetworkOnly(ctx context.Context) bool {
	return publicNetworkState(ctx) != nil
}

func proxyDialAddress(proxyURL *url.URL) string {
	if proxyURL == nil || proxyURL.Hostname() == "" {
		return ""
	}
	port := proxyURL.Port()
	if port == "" {
		switch strings.ToLower(proxyURL.Scheme) {
		case "https":
			port = "443"
		case "socks5", "socks5h":
			port = "1080"
		default:
			port = "80"
		}
	}
	return net.JoinHostPort(proxyURL.Hostname(), port)
}

func withRedirectValidator(ctx context.Context, validator func(*http.Request, []*http.Request) error) context.Context {
	return context.WithValue(ctx, redirectValidatorKey{}, validator)
}

func redirectValidatorFromContext(ctx context.Context) func(*http.Request, []*http.Request) error {
	if ctx == nil {
		return nil
	}
	validator, _ := ctx.Value(redirectValidatorKey{}).(func(*http.Request, []*http.Request) error)
	return validator
}

func stripSensitiveCrossHostHeaders(next *http.Request, via []*http.Request) {
	if len(via) == 0 || next == nil || next.URL == nil || via[0].URL == nil {
		return
	}
	if strings.EqualFold(next.URL.Host, via[0].URL.Host) {
		return
	}
	for _, header := range sensitiveRedirectHeaders {
		next.Header.Del(header)
	}
}

func wrapPublicSafeProxy(proxy func(*http.Request) (*url.URL, error)) func(*http.Request) (*url.URL, error) {
	if proxy == nil {
		return nil
	}
	return func(request *http.Request) (*url.URL, error) {
		proxyURL, err := proxy(request)
		if err != nil {
			return nil, err
		}
		if guard := publicNetworkState(request.Context()); guard != nil && proxyURL != nil {
			if _, hostErr := normalizeDynamicHost(request.URL.Hostname()); hostErr != nil {
				return nil, hostErr
			}
			guard.allowProxy(proxyDialAddress(proxyURL))
		}
		return proxyURL, nil
	}
}

type dialContextFunc func(context.Context, string, string) (net.Conn, error)

func dialPublicSafeContext(base dialContextFunc) dialContextFunc {
	return dialPublicSafeWithLookup(base, net.DefaultResolver.LookupNetIP)
}

func dialPublicSafeWithLookup(base dialContextFunc, lookup func(context.Context, string, string) ([]netip.Addr, error)) dialContextFunc {
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		guard := publicNetworkState(ctx)
		if guard == nil || guard.isAllowedProxy(address) {
			return base(ctx, network, address)
		}
		host, port, err := net.SplitHostPort(address)
		if err != nil {
			return nil, errors.New("目标地址无效")
		}
		if addr, err := netip.ParseAddr(host); err == nil {
			if err := validatePublicAddr(addr); err != nil {
				return nil, fmt.Errorf("拒绝连接%w", err)
			}
			return base(ctx, network, net.JoinHostPort(addr.Unmap().String(), port))
		}
		resolved, err := lookup(ctx, "ip", host)
		if err != nil {
			return nil, err
		}
		if len(resolved) == 0 {
			return nil, fmt.Errorf("域名 %s 没有可用的公网地址", host)
		}
		valid := make([]netip.Addr, 0, len(resolved))
		for _, addr := range resolved {
			if err := validateSystemDNSAddr(addr); err != nil {
				return nil, fmt.Errorf("域名 %s 解析到%w", host, err)
			}
			valid = append(valid, addr.Unmap())
		}
		var lastErr error
		for _, addr := range valid {
			conn, dialErr := base(ctx, network, net.JoinHostPort(addr.String(), port))
			if dialErr == nil {
				return conn, nil
			}
			lastErr = dialErr
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
		}
		return nil, lastErr
	}
}
