package core

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	managedModuleFormat    = 1
	managedModuleMetaBytes = 64 << 10
	managedModuleTimeout   = 15 * time.Second
	managedModuleClient    = "guoapp"
)

var (
	nativeModuleUpdateServer    = ""
	nativeModuleUpdatePublicKey = ""
	managedModulePathPattern    = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)
)

type managedModuleManifest struct {
	Format int                             `json:"format"`
	APIs   map[string]managedModuleRelease `json:"apis"`
}

type managedModuleRelease struct {
	Version string `json:"version"`
	SHA256  string `json:"sha256"`
	Sig     string `json:"sig"`
	Path    string `json:"path"`
}

type managedModuleStatus struct {
	ID      string `json:"id"`
	Status  string `json:"status"`
	Version string `json:"version,omitempty"`
}

type managedModuleUpdateResult struct {
	Items   []managedModuleStatus `json:"items"`
	Updated bool                  `json:"updated"`
	ID      string                `json:"id,omitempty"`
	Version string                `json:"version,omitempty"`
	Sources []nativeSourceInfo    `json:"sources,omitempty"`
}

func nativeModuleUpdateServers() []string {
	raw := strings.TrimSpace(nativeModuleUpdateServer)
	if raw == "" {
		raw = nativeUpdateServer
	}
	servers := []string{}
	for _, server := range strings.Split(raw, ",") {
		if server = strings.TrimRight(strings.TrimSpace(server), "/"); server != "" {
			servers = append(servers, server)
		}
	}
	return servers
}

func managedModulePublicKey() (ed25519.PublicKey, error) {
	encoded := strings.TrimSpace(nativeModuleUpdatePublicKey)
	if encoded == "" {
		return nil, errors.New("未配置模块更新签名公钥")
	}
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		decoded, err = base64.RawStdEncoding.DecodeString(encoded)
	}
	if err != nil || len(decoded) != ed25519.PublicKeySize {
		return nil, errors.New("模块更新签名公钥无效")
	}
	return ed25519.PublicKey(decoded), nil
}

func parseManagedModuleRelease(raw []byte) (managedModuleRelease, int, bool, error) {
	var manifest managedModuleManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return managedModuleRelease{}, 0, false, errors.New("云更新清单格式无效")
	}
	if manifest.Format != managedModuleFormat {
		return managedModuleRelease{}, 0, false, fmt.Errorf("云更新清单为第 %d 版，当前应用不支持", manifest.Format)
	}
	var release managedModuleRelease
	selectedAPI := 0
	for api := moduleAPIVersion; api >= moduleMinAPIVersion; api-- {
		if candidate, ok := manifest.APIs[strconv.Itoa(api)]; ok {
			release = candidate
			selectedAPI = api
			break
		}
	}
	if selectedAPI == 0 {
		return managedModuleRelease{}, 0, false, nil
	}
	if strings.TrimSpace(release.Version) == "" ||
		!moduleIndexHash.MatchString(strings.ToLower(strings.TrimSpace(release.SHA256))) ||
		!managedModulePathPattern.MatchString(release.Path) ||
		strings.Contains(release.Path, "..") ||
		strings.TrimSpace(release.Sig) == "" {
		return managedModuleRelease{}, 0, false, errors.New("云更新条目字段无效")
	}
	release.SHA256 = strings.ToLower(strings.TrimSpace(release.SHA256))
	return release, selectedAPI, true, nil
}

func verifyManagedModulePackage(raw []byte, release managedModuleRelease, publicKey ed25519.PublicKey) error {
	sum := sha256.Sum256(raw)
	if hex.EncodeToString(sum[:]) != release.SHA256 {
		return errors.New("云更新包校验和不符")
	}
	signature, err := base64.StdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	if err != nil {
		signature, err = base64.RawStdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	}
	if err != nil || len(signature) != ed25519.SignatureSize {
		return errors.New("云更新包签名格式无效")
	}
	if !ed25519.Verify(publicKey, raw, signature) {
		return errors.New("云更新包签名校验失败")
	}
	return nil
}

func (engine *nativeEngine) fetchManagedModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, managedModuleTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("X-App-Client", managedModuleClient)
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
	}
	return readLimitedBody(response.Body, limit)
}

func (engine *nativeEngine) updateBundledModules(ctx context.Context) (managedModuleUpdateResult, error) {
	bundled, failures := readBundledModules()
	result := managedModuleUpdateResult{Items: make([]managedModuleStatus, 0, len(bundled))}
	for _, err := range failures {
		engine.recordManagedModuleUpdate("error", "", err.Error())
		result.Items = append(result.Items, managedModuleStatus{Status: "invalid"})
	}
	if len(bundled) == 0 {
		return result, nil
	}
	servers := nativeModuleUpdateServers()
	publicKey, keyErr := managedModulePublicKey()
	d := engine.downloader
	removed := d.removedBundledModules()
	for id := range bundled {
		item := managedModuleStatus{ID: id}
		switch {
		case removed[id]:
			item.Status = "removed"
		case len(servers) == 0 || keyErr != nil:
			item.Status = "unconfigured"
			if keyErr != nil {
				engine.recordManagedModuleUpdate("warn", id, keyErr.Error())
			}
		default:
			installed, err := readModuleManifest(filepath.Join(d.moduleRoot(), id))
			if err != nil {
				engine.recordManagedModuleUpdate("warn", id, err.Error())
				item.Status = "invalid"
			} else {
				item.Version, item.Status = engine.updateManagedModule(ctx, servers, publicKey, id, installed.manifest.Version)
			}
		}
		result.Items = append(result.Items, item)
		if item.Status == "updated" {
			result.Updated, result.ID, result.Version = true, id, item.Version
		}
	}
	if result.Updated {
		result.Sources = engine.sourceList()
	}
	return result, nil
}

func (engine *nativeEngine) updateManagedModule(
	ctx context.Context,
	servers []string,
	publicKey ed25519.PublicKey,
	id, installedVersion string,
) (string, string) {
	release, selectedAPI, found, mirror, err := engine.fetchManagedModuleRelease(ctx, servers, id)
	if err != nil {
		engine.recordManagedModuleUpdate("warn", id, err.Error())
		return "", "check_failed"
	}
	if !found {
		return installedVersion, "incompatible"
	}
	if !newerModuleVersion(release.Version, installedVersion) {
		return installedVersion, "current"
	}
	raw, status, err := engine.fetchManagedModulePackage(ctx, servers, mirror, id, release, publicKey)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", status
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", "invalid"
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", "invalid"
	}
	if module.manifest.ID != id {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包标识不符：%s", module.manifest.ID))
		return "", "invalid"
	}
	if module.manifest.API != selectedAPI {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包接口版本与槽位不一致：%d != %d", module.manifest.API, selectedAPI))
		return "", "invalid"
	}
	if module.manifest.Version != release.Version {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包版本与清单不一致：%s != %s", module.manifest.Version, release.Version))
		return "", "invalid"
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if d.removedBundledModules()[id] {
		return "", "removed"
	}
	current, err := readModuleManifest(filepath.Join(d.moduleRoot(), id))
	if err != nil {
		return "", "invalid"
	}
	if !newerModuleVersion(module.manifest.Version, current.manifest.Version) {
		return current.manifest.Version, "current"
	}
	if err := moduleConflict(module.manifest); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", "invalid"
	}
	if err := d.writeModuleLocked(id, manifest, code); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", "install_failed"
	}
	d.replaceModuleLocked(module)
	engine.recordManagedModuleUpdate("info", id, fmt.Sprintf("云更新成功：%s -> %s", current.manifest.Version, module.manifest.Version))
	return module.manifest.Version, "updated"
}

func (engine *nativeEngine) fetchManagedModuleRelease(
	ctx context.Context,
	servers []string,
	id string,
) (managedModuleRelease, int, bool, int, error) {
	count := len(servers)
	if count == 0 {
		return managedModuleRelease{}, 0, false, 0, fmt.Errorf("检查 %s 云更新失败：无可用服务器", id)
	}
	type releaseResult struct {
		index       int
		release     managedModuleRelease
		selectedAPI int
		found       bool
		err         error
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan releaseResult, count)
	launch := func(idx int) {
		address := fmt.Sprintf("%s/v1/modules/%s/latest.json", servers[idx], id)
		go func() {
			raw, err := engine.fetchManagedModuleResource(raceCtx, address, managedModuleMetaBytes)
			if err == nil {
				release, selectedAPI, found, parseErr := parseManagedModuleRelease(raw)
				if parseErr == nil {
					results <- releaseResult{index: idx, release: release, selectedAPI: selectedAPI, found: found}
					return
				}
				err = parseErr
			}
			results <- releaseResult{index: idx, err: err}
		}()
	}
	failures := make([]string, count)
	launched, completed := 0, 0
	launch(0)
	launched = 1
	timer := time.NewTimer(250 * time.Millisecond)
	defer timer.Stop()
	for completed < count {
		if launched < count {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					return out.release, out.selectedAPI, out.found, out.index, nil
				}
				failures[out.index] = out.err.Error()
				if completed == launched {
					launch(launched)
					launched++
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timer.Reset(250 * time.Millisecond)
				}
			case <-timer.C:
				launch(launched)
				launched++
				if launched < count {
					timer.Reset(250 * time.Millisecond)
				}
			case <-ctx.Done():
				return managedModuleRelease{}, 0, false, 0, ctx.Err()
			}
		} else {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					return out.release, out.selectedAPI, out.found, out.index, nil
				}
				failures[out.index] = out.err.Error()
			case <-ctx.Done():
				return managedModuleRelease{}, 0, false, 0, ctx.Err()
			}
		}
	}
	nonEmpty := failures[:0]
	for _, f := range failures {
		if f != "" {
			nonEmpty = append(nonEmpty, f)
		}
	}
	return managedModuleRelease{}, 0, false, 0, fmt.Errorf("检查 %s 云更新失败：%s", id, strings.Join(nonEmpty, "；"))
}

func (engine *nativeEngine) fetchManagedModulePackage(
	ctx context.Context,
	servers []string,
	mirror int,
	id string,
	release managedModuleRelease,
	publicKey ed25519.PublicKey,
) ([]byte, string, error) {
	status := "download_failed"
	var failures []string
	for offset := range servers {
		server := servers[(mirror+offset)%len(servers)]
		address := fmt.Sprintf("%s/v1/modules/%s/%s", server, id, release.Path)
		raw, err := engine.fetchManagedModuleResource(ctx, address, modulePackageBytes)
		if err == nil {
			if err = verifyManagedModulePackage(raw, release, publicKey); err == nil {
				return raw, "", nil
			}
			status = "verification_failed"
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return nil, status, fmt.Errorf("下载 %s 云更新失败：%s", id, strings.Join(failures, "；"))
}

func (engine *nativeEngine) recordManagedModuleUpdate(level, id, message string) {
	if engine.downloader == nil {
		return
	}
	engine.downloader.recordDiagnostic(diagnosticEvent{
		Time:    time.Now(),
		Level:   level,
		Event:   "module_cloud_update",
		Source:  id,
		Message: message,
	})
}
