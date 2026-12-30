package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	modulePackageBytes  = 8 << 20
	moduleManifestBytes = 64 << 10
	modulePackageFolder = "module-packages"
	modulePackageTTL    = time.Hour
)

var modulePackageToken = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeModuleDynamicHosts struct {
	Mode              string   `json:"mode"`
	Sources           []string `json:"sources,omitempty"`
	Max               int      `json:"max"`
	HTTPSOnly         bool     `json:"httpsOnly"`
	IncludeSubdomains bool     `json:"includeSubdomains,omitempty"`
	Active            []string `json:"active,omitempty"`
}

type nativeModuleInfo struct {
	ID               string                    `json:"id"`
	Name             string                    `json:"name"`
	Version          string                    `json:"version"`
	Description      string                    `json:"description"`
	API              int                       `json:"api,omitempty"`
	Hosts            []string                  `json:"hosts"`
	DynamicHosts     *nativeModuleDynamicHosts `json:"dynamicHosts,omitempty"`
	Capabilities     []string                  `json:"capabilities"`
	Adult            bool                      `json:"adult"`
	Installed        bool                      `json:"installed"`
	IndexURL         string                    `json:"indexUrl"`
	PreviousIndexURL string                    `json:"previousIndexUrl"`
	Bundled          bool                      `json:"bundled"`
	Previous         string                    `json:"previous,omitempty"`
	Token            string                    `json:"token,omitempty"`
	Error            string                    `json:"error,omitempty"`
}

func moduleInfo(manifest ModuleManifest) nativeModuleInfo {
	var dynamic *nativeModuleDynamicHosts
	if cfg := manifest.DynamicHosts; cfg != nil {
		dynamic = &nativeModuleDynamicHosts{
			Mode:              cfg.Mode,
			Sources:           cfg.Sources,
			Max:               cfg.effectiveMax(),
			HTTPSOnly:         cfg.httpsOnly(),
			IncludeSubdomains: cfg.IncludeSubdomains,
		}
	}
	return nativeModuleInfo{
		ID:           manifest.ID,
		Name:         manifest.Name,
		Version:      manifest.Version,
		Description:  manifest.Description,
		API:          manifest.API,
		Hosts:        manifest.Hosts,
		DynamicHosts: dynamic,
		Capabilities: manifest.Capabilities,
		Adult:        *manifest.Adult,
	}
}

func (engine *nativeEngine) activeModuleDynamicHosts(module *jsModule) []string {
	if module == nil || module.manifest.DynamicHosts == nil {
		return nil
	}
	if p, ok := engine.downloader.provider(module.manifest.ID); ok {
		if active, ok := p.(*jsProvider); ok {
			return active.module.dynamicHostsSnapshot()
		}
	}
	return engine.downloader.readStoredDynamicHosts(module)
}

func (engine *nativeEngine) modules() ([]nativeModuleInfo, error) {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	entries, err := os.ReadDir(engine.downloader.moduleRoot())
	if errors.Is(err, os.ErrNotExist) {
		return []nativeModuleInfo{}, nil
	}
	if err != nil {
		return nil, err
	}
	items := []nativeModuleInfo{}
	for _, entry := range entries {
		if !entry.IsDir() || strings.HasPrefix(entry.Name(), ".") {
			continue
		}
		module, err := readModuleManifest(filepath.Join(engine.downloader.moduleRoot(), entry.Name()))
		if err != nil {
			items = append(items, nativeModuleInfo{ID: entry.Name(), Name: entry.Name(), Bundled: reservedModuleID(entry.Name()), Error: err.Error()})
			continue
		}
		info := moduleInfo(module.manifest)
		info.Bundled, info.IndexURL = reservedModuleID(info.ID), module.origin.IndexURL
		if info.DynamicHosts != nil {
			info.DynamicHosts.Active = engine.activeModuleDynamicHosts(module)
		}
		if !registeredProviderSource(module.manifest.ID) {
			info.Error = "模块未能加载，详见诊断日志"
		}
		items = append(items, info)
	}
	return items, nil
}

func (engine *nativeEngine) prepareModule(ctx context.Context, file, address, indexed string, bundled bool, indexURL, revision string) (nativeModuleInfo, error) {
	var raw []byte
	var err error
	var entry moduleIndexEntry
	switch {
	case indexed != "" && (address != "" || file != ""), bundled && (indexURL != "" || indexed == ""),
		indexed == "" && (indexURL != "" || revision != ""), address != "" && file != "":
		return nativeModuleInfo{}, errors.New("模块安装来源无效")
	case bundled:
		modules, _ := readBundledModules()
		local, ok := modules[indexed]
		if !ok {
			return nativeModuleInfo{}, fmt.Errorf("安装包没有内置 %s", indexed)
		}
		if revision != "" && revision != local.manifest.Version {
			return nativeModuleInfo{}, errModuleIndexExpired
		}
		raw, err = zipModuleFiles(local.raw, local.code)
	case indexed != "":
		loadedModules.Lock()
		entry, err = engine.moduleIndexes.lookupLocked(indexURL, indexed, revision)
		loadedModules.Unlock()
		if err != nil {
			return nativeModuleInfo{}, err
		}
		raw, err = engine.indexedModulePackage(ctx, entry)
		if errors.Is(err, errUnknownModuleCapability) {
			loadedModules.Lock()
			engine.moduleIndexes.skipUnsupportedLocked(entry)
			loadedModules.Unlock()
		}
	case address != "":
		raw, err = engine.downloadModulePackage(ctx, address)
	default:
		raw, err = readModulePackage(file)
	}
	if err != nil {
		return nativeModuleInfo{}, err
	}
	module, err := unpackModule(raw)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	info := moduleInfo(module.manifest)
	if indexed != "" && info.ID != indexed {
		return nativeModuleInfo{}, fmt.Errorf("索引里的 %s 实际是模块 %s", indexed, info.ID)
	}
	if indexURL != "" && (info.API != entry.API || info.Version != entry.Version || info.Adult != entry.Adult) {
		return nativeModuleInfo{}, errors.New("模块清单与索引的版本、接口或限制级标记不一致")
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := validateModuleSource(module.manifest, bundled); err != nil {
		return nativeModuleInfo{}, err
	}
	previous, err := engine.downloader.moduleInstallationLocked(info.ID)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	info.IndexURL, info.Bundled = indexURL, bundled
	info.Installed, info.Previous, info.PreviousIndexURL = previous.installed, previous.version, previous.origin.IndexURL
	info.Token, err = engine.stageModuleLocked(raw, modulePreview{id: info.ID, indexURL: indexURL, revision: revision, bundled: bundled, previous: previous})
	return info, err
}

func (engine *nativeEngine) installModule(token string, allowSourceChange bool) (map[string]any, error) {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	invalid := errors.New("安装包已失效，请重新选择")
	preview, ok := engine.modulePreviews[token]
	if !ok || time.Now().After(preview.expires) {
		return nil, invalid
	}
	staged := filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip")
	raw, err := readNativeCacheFile(staged, modulePackageBytes)
	if err != nil || sha256.Sum256(raw) != preview.digest {
		return nil, invalid
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		return nil, err
	}
	d := engine.downloader
	id := module.manifest.ID
	if id != preview.id {
		return nil, invalid
	}
	if err := validateModuleSource(module.manifest, preview.bundled); err != nil {
		return nil, err
	}
	current, err := d.moduleInstallationLocked(id)
	if err != nil {
		return nil, err
	}
	if current != preview.previous {
		return nil, invalid
	}
	if current.installed && current.origin.IndexURL != preview.indexURL && !allowSourceChange {
		return nil, errors.New("更换模块来源需要确认")
	}
	if preview.indexURL != "" {
		if _, err := engine.moduleIndexes.lookupLocked(preview.indexURL, id, preview.revision); err != nil {
			return nil, err
		}
	}
	module.origin = current.origin
	if !preview.bundled && (!current.installed || current.origin.IndexURL != preview.indexURL) {
		module.origin = moduleOrigin{IndexURL: preview.indexURL, StateID: newModuleToken()}
	}
	if err := d.writeModuleWithOriginLocked(id, manifest, code, module.origin); err != nil {
		return nil, err
	}
	engine.discardModulePreviewsLocked(id)
	if err := d.markBundledRemoved(id, false); err != nil {
		return nil, err
	}
	d.replaceModuleLocked(module)
	if !registeredProviderSource(id) {
		return nil, errors.New("模块已写入但未能加载，详见诊断日志")
	}
	return map[string]any{"source": id, "sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) uninstallModule(name string) (map[string]any, error) {
	if name == "" || !filepath.IsLocal(name) || filepath.Base(name) != name || strings.HasPrefix(name, ".") {
		return nil, errors.New("模块标识无效")
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	loadedModules.files.Lock()
	err := os.RemoveAll(filepath.Join(d.moduleRoot(), name))
	loadedModules.files.Unlock()
	if err != nil {
		return nil, err
	}
	engine.discardModulePreviewsLocked(name)
	d.RememberSite(name, "")
	d.removeModuleDynamicHosts(name)
	if err := d.markBundledRemoved(name, true); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(name)
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (d *Downloader) writeModuleLocked(id string, manifest, code []byte) error {
	return d.writeModuleWithOriginLocked(id, manifest, code, moduleOrigin{})
}

func (d *Downloader) writeModuleWithOriginLocked(id string, manifest, code []byte, origin moduleOrigin) error {
	root := d.moduleRoot()
	temporary := filepath.Join(root, "."+id+".installing")
	if err := os.RemoveAll(temporary); err != nil {
		return err
	}
	if err := os.MkdirAll(temporary, 0o700); err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	if err := os.WriteFile(filepath.Join(temporary, moduleManifest), manifest, 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(temporary, moduleEntry), code, 0o600); err != nil {
		return err
	}
	if origin != (moduleOrigin{}) {
		raw, err := json.Marshal(origin)
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(temporary, moduleSourceFile), raw, 0o600); err != nil {
			return err
		}
	}
	target := filepath.Join(root, id)
	backup := filepath.Join(root, "."+id+".previous")
	loadedModules.files.Lock()
	defer loadedModules.files.Unlock()
	if err := os.RemoveAll(backup); err != nil {
		return err
	}
	moveErr := os.Rename(target, backup)
	if moveErr != nil && !errors.Is(moveErr, os.ErrNotExist) {
		return moveErr
	}
	if err := os.Rename(temporary, target); err != nil {
		if moveErr == nil {
			return errors.Join(err, os.Rename(backup, target))
		}
		return err
	}
	if moveErr == nil {
		_ = os.RemoveAll(backup)
	}
	return nil
}

func (engine *nativeEngine) downloadModulePackage(ctx context.Context, address string) ([]byte, error) {
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, errors.New("请填写以 http:// 或 https:// 开头的安装包地址")
	}
	raw, err := fetchLimited(ctx, engine.downloader.client, parsed.String(), modulePackageBytes)
	if err != nil {
		return nil, fmt.Errorf("下载安装包失败：%w", err)
	}
	return raw, nil
}

type moduleHTTPStatus int

func (status moduleHTTPStatus) Error() string { return fmt.Sprintf("HTTP %d", status) }

func fetchLimited(ctx context.Context, client *http.Client, address string, limit int) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, moduleHTTPStatus(response.StatusCode)
	}
	return readLimitedBody(response.Body, limit)
}

func readLimitedBody(reader io.Reader, limit int) ([]byte, error) {
	raw, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		if limit >= 1<<20 {
			return nil, fmt.Errorf("文件超过 %d MB", limit>>20)
		}
		return nil, fmt.Errorf("文件超过 %d KB", limit>>10)
	}
	return raw, nil
}

func readModulePackage(file string) ([]byte, error) {
	handle, err := os.Open(file)
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	raw, err := io.ReadAll(io.LimitReader(handle, modulePackageBytes+1))
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if len(raw) > modulePackageBytes {
		return nil, fmt.Errorf("安装包超过 %d MB", modulePackageBytes>>20)
	}
	return raw, nil
}

func unpackModule(raw []byte) (*jsModule, error) {
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	return parseModule(manifest, code)
}

func modulePackageFiles(raw []byte) (manifest, code []byte, err error) {
	archive, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, nil, errors.New("安装包不是有效的 zip 文件")
	}
	files := map[string]*zip.File{}
	var prefixes []string
	for _, file := range archive.File {
		name := strings.TrimPrefix(strings.ReplaceAll(file.Name, `\`, "/"), "./")
		files[name] = file
		if name == moduleManifest {
			prefixes = append(prefixes, "")
		} else if folder, base := path.Split(name); base == moduleManifest && strings.Count(folder, "/") == 1 {
			prefixes = append(prefixes, folder)
		}
	}
	if len(prefixes) != 1 {
		return nil, nil, fmt.Errorf("安装包根目录或唯一的文件夹里应有 %s 和 %s", moduleManifest, moduleEntry)
	}
	if manifest, err = readPackageFile(files[prefixes[0]+moduleManifest], moduleManifestBytes); err != nil {
		return nil, nil, err
	}
	if code, err = readPackageFile(files[prefixes[0]+moduleEntry], moduleEntryBytes); err != nil {
		return nil, nil, err
	}
	return manifest, code, nil
}

func readPackageFile(file *zip.File, limit int) ([]byte, error) {
	if file == nil {
		return nil, fmt.Errorf("安装包里缺少 %s", moduleEntry)
	}
	if file.UncompressedSize64 > uint64(limit) {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	reader, err := file.Open()
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	defer reader.Close()
	data, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	if len(data) > limit {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	return data, nil
}
