package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"net/url"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	moduleIndexFormat  = 1
	moduleIndexBytes   = 1 << 20
	moduleFetchTimeout = 10 * time.Second
	moduleIndexTTL     = 30 * time.Minute
	moduleIndexLimit   = 16
)

var (
	moduleCDNAddresses = []string{
		"https://cdn.jsdelivr.net/gh/%s@%s/%s",
		"https://fastly.jsdelivr.net/gh/%s@%s/%s",
		"https://testingcf.jsdelivr.net/gh/%s@%s/%s",
	}
	moduleProxyPrefixes = []string{
		"https://gh-proxy.org/",
		"https://gh-proxy.com/",
		"https://edgeone.gh-proxy.org/",
		"https://ghfast.top/",
	}
	moduleIndexRepo       = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	moduleIndexPath       = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)
	moduleIndexTag        = regexp.MustCompile(`^v\d+\.\d+\.\d+$`)
	moduleIndexHash       = regexp.MustCompile(`^[0-9a-f]{64}$`)
	errModuleIndexExpired = errors.New("模块索引已变化或过期，请刷新仓库")
)

type moduleIndexEntry struct {
	ID           string            `json:"id"`
	Name         string            `json:"name"`
	Version      string            `json:"version"`
	Description  string            `json:"description"`
	API          int               `json:"api"`
	Kind         string            `json:"kind,omitempty"`
	Capabilities []string          `json:"capabilities,omitempty"`
	Adult        bool              `json:"adult"`
	Repo         string            `json:"repo"`
	Tag          string            `json:"tag"`
	Path         string            `json:"path,omitempty"`
	SHA256       map[string]string `json:"sha256"`
	Bundled      bool              `json:"bundled"`
	IndexURL     string            `json:"indexUrl"`
	Revision     string            `json:"revision"`
	unsupported  bool
}

func (entry moduleIndexEntry) usable() bool {
	if entry.Kind != "" && entry.Kind != "video" {
		return false
	}
	for _, capability := range entry.Capabilities {
		if _, known := moduleCapabilityTypes[capability]; !known {
			return false
		}
	}
	if entry.Bundled || !moduleIDPattern.MatchString(entry.ID) || !filepath.IsLocal(entry.ID) || reservedModuleID(entry.ID) {
		return false
	}
	if entry.Path != "" && (!moduleIndexPath.MatchString(entry.Path) || hasDotPathSegment(entry.Path)) {
		return false
	}
	return entry.API >= moduleMinAPIVersion && entry.API <= moduleAPIVersion && strings.TrimSpace(entry.Name) != "" &&
		moduleIndexRepo.MatchString(entry.Repo) && !hasDotPathSegment(entry.Repo) && moduleIndexTag.MatchString(entry.Tag) &&
		moduleIndexHash.MatchString(entry.SHA256[moduleManifest]) && moduleIndexHash.MatchString(entry.SHA256[moduleEntry])
}

func prefersIndexEntry(candidate, existing moduleIndexEntry) bool {
	if candidate.API != existing.API {
		return candidate.API > existing.API
	}
	return newerModuleVersion(candidate.Version, existing.Version)
}

func parseModuleIndex(raw []byte) ([]moduleIndexEntry, error) {
	var index struct {
		Format  int                `json:"format"`
		Modules []moduleIndexEntry `json:"modules"`
	}
	if err := json.Unmarshal(raw, &index); err != nil || index.Format < moduleIndexFormat || index.Modules == nil {
		return nil, errors.New("模块仓库索引格式无效，请检查订阅地址")
	}
	if index.Format > moduleIndexFormat {
		return nil, fmt.Errorf("索引格式为第 %d 版，请更新应用", index.Format)
	}
	entries := []moduleIndexEntry{}
	positions := map[string]int{}
	for _, entry := range index.Modules {
		if !entry.usable() {
			continue
		}
		entry.IndexURL, entry.Revision = "", ""
		entry.SHA256 = map[string]string{moduleManifest: entry.SHA256[moduleManifest], moduleEntry: entry.SHA256[moduleEntry]}
		if pos, exists := positions[entry.ID]; exists {
			if prefersIndexEntry(entry, entries[pos]) {
				entries[pos] = entry
			}
			continue
		}
		positions[entry.ID] = len(entries)
		entries = append(entries, entry)
	}
	return entries, nil
}

type moduleIndexSnapshot struct {
	fetched time.Time
	entries map[string]moduleIndexEntry
}

type moduleIndexCache struct {
	byURL map[string]moduleIndexSnapshot
}

func (cache *moduleIndexCache) saveLocked(address string, started time.Time, entries []moduleIndexEntry) error {
	snapshot := moduleIndexSnapshot{fetched: started, entries: make(map[string]moduleIndexEntry, len(entries))}
	for i := range entries {
		entry := &entries[i]
		entry.IndexURL = address
		data, err := json.Marshal(entry)
		if err != nil {
			return err
		}
		entry.Revision = fmt.Sprintf("%x", sha256.Sum256(data))
		previous := cache.byURL[address].entries[entry.ID]
		entry.unsupported = previous.unsupported && previous.SHA256[moduleManifest] == entry.SHA256[moduleManifest]
		snapshot.entries[entry.ID] = *entry
	}
	if cache.byURL == nil {
		cache.byURL = make(map[string]moduleIndexSnapshot)
	}
	if previous, ok := cache.byURL[address]; ok {
		if previous.fetched.After(started) {
			return errModuleIndexExpired
		}
	} else if len(cache.byURL) >= moduleIndexLimit {
		var oldest string
		for key, item := range cache.byURL {
			if oldest == "" || item.fetched.Before(cache.byURL[oldest].fetched) {
				oldest = key
			}
		}
		delete(cache.byURL, oldest)
	}
	cache.byURL[address] = snapshot
	return nil
}

func (cache *moduleIndexCache) skipUnsupportedLocked(entry moduleIndexEntry) {
	items := cache.byURL[entry.IndexURL].entries
	if current, ok := items[entry.ID]; ok && current.Revision == entry.Revision {
		current.unsupported = true
		items[entry.ID] = current
	}
}

func (cache *moduleIndexCache) lookupLocked(address, id, revision string) (moduleIndexEntry, error) {
	snapshot := cache.byURL[address]
	entry, ok := snapshot.entries[id]
	if !ok || entry.Revision != revision || time.Since(snapshot.fetched) >= moduleIndexTTL {
		return moduleIndexEntry{}, errModuleIndexExpired
	}
	if entry.unsupported {
		return moduleIndexEntry{}, errUnknownModuleCapability
	}
	return entry, nil
}

func moduleIndexMirrors(address string) []string {
	u, err := url.Parse(address)
	if err != nil || !strings.EqualFold(u.Host, "raw.githubusercontent.com") || u.RawQuery != "" || u.ForceQuery || u.RawPath != "" || !validModuleResourceURL(address) {
		return nil
	}
	parts := strings.Split(strings.TrimPrefix(u.Path, "/"), "/")
	if len(parts) < 4 || !moduleIndexRepo.MatchString(parts[0]+"/"+parts[1]) {
		return nil
	}
	repo := parts[0] + "/" + parts[1]
	parts = parts[2:]
	if parts[0] == "refs" {
		if len(parts) < 4 || (parts[1] != "heads" && parts[1] != "tags") {
			return nil
		}
		parts = parts[2:]
	}
	for _, part := range parts {
		if !moduleIndexPath.MatchString(part) {
			return nil
		}
	}
	return moduleMirrors(address, repo, parts[0], strings.Join(parts[1:], "/"))
}

func moduleMirrors(raw, repo, ref, file string) []string {
	mirrors := make([]string, 0, len(moduleCDNAddresses)+len(moduleProxyPrefixes))
	for _, pattern := range moduleCDNAddresses {
		mirrors = append(mirrors, fmt.Sprintf(pattern, repo, ref, file))
	}
	for _, prefix := range moduleProxyPrefixes {
		mirrors = append(mirrors, prefix+raw)
	}
	return mirrors
}

func moduleFileAddresses(repo, tag, file string) []string {
	raw := "https://raw.githubusercontent.com/" + repo + "/" + tag + "/" + file
	return append([]string{raw}, moduleMirrors(raw, repo, tag, file)...)
}

func (engine *nativeEngine) fetchModuleIndex(ctx context.Context, address string) ([]moduleIndexEntry, error) {
	raw, err := engine.fetchModuleResource(ctx, address, moduleIndexBytes)
	if err == nil {
		return parseModuleIndex(raw)
	}
	var status moduleHTTPStatus
	if errors.As(err, &status) && status < 500 && status != http.StatusTooManyRequests && status != http.StatusRequestTimeout {
		return nil, fmt.Errorf("读取模块索引失败：%w", err)
	}
	for _, mirror := range moduleIndexMirrors(address) {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		attempt, cancel := context.WithTimeout(ctx, 6*time.Second)
		data, fetchErr := engine.fetchModuleResource(attempt, mirror, moduleIndexBytes)
		cancel()
		if fetchErr == nil {
			if entries, parseErr := parseModuleIndex(data); parseErr == nil {
				return entries, nil
			}
		}
	}
	return nil, fmt.Errorf("读取模块索引失败：%w", err)
}

func (engine *nativeEngine) moduleStore(ctx context.Context, address string) (map[string]any, error) {
	if address == "" {
		entries := bundledIndexEntries()
		for i := range entries {
			entries[i].Revision = entries[i].Version
		}
		return map[string]any{"items": entries}, nil
	}
	started := time.Now()
	entries, err := engine.fetchModuleIndex(ctx, address)
	if err != nil {
		return nil, err
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := engine.moduleIndexes.saveLocked(address, started, entries); err != nil {
		return nil, err
	}
	entries = slices.DeleteFunc(entries, func(entry moduleIndexEntry) bool { return entry.unsupported })
	return map[string]any{"items": entries}, nil
}

func (engine *nativeEngine) indexedModulePackage(ctx context.Context, entry moduleIndexEntry) ([]byte, error) {
	manifest, err := engine.fetchIndexedFile(ctx, entry, moduleManifest, moduleManifestBytes)
	if err != nil {
		return nil, err
	}
	if _, _, err := parseModuleManifest(manifest); err != nil {
		return nil, err
	}
	code, err := engine.fetchIndexedFile(ctx, entry, moduleEntry, moduleEntryBytes)
	if err != nil {
		return nil, err
	}
	return zipModuleFiles(manifest, code)
}

func (engine *nativeEngine) fetchIndexedFile(ctx context.Context, entry moduleIndexEntry, name string, limit int) ([]byte, error) {
	file := name
	if entry.Path != "" {
		file = entry.Path + "/" + name
	}
	var failures []string
	for _, address := range moduleFileAddresses(entry.Repo, entry.Tag, file) {
		data, err := engine.fetchModuleResource(ctx, address, limit)
		if err == nil {
			sum := sha256.Sum256(data)
			if hex.EncodeToString(sum[:]) == entry.SHA256[name] {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return nil, fmt.Errorf("下载 %s 的 %s 失败：%s", entry.Name, name, strings.Join(failures, "；"))
}

func validModuleResourceURL(raw string) bool {
	address, err := url.Parse(raw)
	if err != nil || len(raw) > 2048 || address.Scheme != "https" || address.User != nil ||
		strings.ContainsAny(raw, "# \\\t\r\n") || strings.ContainsAny(address.Path, "\\%\x00") ||
		hasDotPathSegment(address.Path) || strings.HasSuffix(address.Host, ":") {
		return false
	}
	if port := address.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return false
		}
	}
	if ip, err := netip.ParseAddr(address.Hostname()); err == nil {
		return validatePublicAddr(ip) == nil
	}
	_, err = normalizeDynamicHost(address.Hostname())
	return err == nil
}

func (engine *nativeEngine) fetchModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	if !validModuleResourceURL(address) {
		return nil, errors.New("模块仓库仅支持不含凭据、片段或路径穿越的公网 HTTPS 地址")
	}
	ctx, cancel := context.WithTimeout(withPublicNetworkOnly(ctx), moduleFetchTimeout)
	defer cancel()
	client := &http.Client{Transport: engine.moduleTransport, CheckRedirect: func(next *http.Request, via []*http.Request) error {
		location := next.Response.Header.Get("Location")
		target, err := url.Parse(location)
		if err != nil || len(via) >= 10 || strings.Contains(location, "#") || hasDotPathSegment(target.Path) || !validModuleResourceURL(next.URL.String()) {
			return errors.New("模块仓库重定向地址无效")
		}
		next.Header.Del("Referer")
		return nil
	}}
	return fetchLimited(ctx, client, address, limit)
}

func zipModuleFiles(manifest, code []byte) ([]byte, error) {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for _, file := range []struct {
		name string
		data []byte
	}{{moduleManifest, manifest}, {moduleEntry, code}} {
		writer, err := archive.Create(file.name)
		if err != nil {
			return nil, err
		}
		if _, err := writer.Write(file.data); err != nil {
			return nil, err
		}
	}
	if err := archive.Close(); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}
