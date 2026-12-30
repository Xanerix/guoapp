package core

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const moduleSourceFile = ".source.json"

type moduleOrigin struct {
	IndexURL string `json:"indexUrl"`
	StateID  string `json:"stateId"`
}

type moduleStateKey struct{}

func (module *jsModule) stateKey() string {
	if module.origin.StateID == "" {
		return module.manifest.ID
	}
	return module.manifest.ID + "|" + module.origin.StateID
}

func providerStateKey(p Provider) string {
	if js, ok := p.(*jsProvider); ok {
		return js.module.stateKey()
	}
	return p.Descriptor().ID
}

func (module *jsModule) requestContext(ctx context.Context) context.Context {
	ctx = withProxySource(ctx, module.manifest.ID)
	return context.WithValue(ctx, moduleStateKey{}, module.stateKey())
}

func readModuleOrigin(directory string) (moduleOrigin, error) {
	raw, err := readNativeCacheFile(filepath.Join(directory, moduleSourceFile), 16<<10)
	if errors.Is(err, os.ErrNotExist) {
		return moduleOrigin{}, nil
	}
	var origin moduleOrigin
	if err != nil || json.Unmarshal(raw, &origin) != nil || !modulePackageToken.MatchString(origin.StateID) ||
		(origin.IndexURL != "" && !validModuleResourceURL(origin.IndexURL)) {
		return moduleOrigin{}, errors.New("模块来源记录无效，请卸载后重新安装")
	}
	return origin, nil
}

func reservedModuleID(id string) bool {
	return id == "hongguo" || isBundledModule(id)
}

func validateModuleSource(manifest ModuleManifest, bundled bool) error {
	if !filepath.IsLocal(manifest.ID) {
		return errors.New("模块标识无效")
	}
	if bundled && !isBundledModule(manifest.ID) || !bundled && reservedModuleID(manifest.ID) {
		return errors.New("不能覆盖内置模块")
	}
	return moduleConflict(manifest)
}

type moduleInstallation struct {
	installed      bool
	origin         moduleOrigin
	version        string
	manifest, code [sha256.Size]byte
}

func (d *Downloader) moduleInstallationLocked(id string) (moduleInstallation, error) {
	directory := filepath.Join(d.moduleRoot(), id)
	if _, err := os.Stat(directory); errors.Is(err, os.ErrNotExist) {
		return moduleInstallation{}, nil
	} else if err != nil {
		return moduleInstallation{}, err
	}
	origin, err := readModuleOrigin(directory)
	if err != nil {
		return moduleInstallation{}, err
	}
	state := moduleInstallation{installed: true, origin: origin}
	for name, sum := range map[string]*[sha256.Size]byte{moduleManifest: &state.manifest, moduleEntry: &state.code} {
		raw, err := readNativeCacheFile(filepath.Join(directory, name), moduleEntryBytes)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return moduleInstallation{}, err
		}
		*sum = sha256.Sum256(raw)
		if name == moduleManifest {
			var manifest ModuleManifest
			if json.Unmarshal(raw, &manifest) == nil {
				state.version = manifest.Version
			}
		}
	}
	return state, nil
}

type modulePreview struct {
	id, indexURL, revision string
	bundled                bool
	previous               moduleInstallation
	digest                 [sha256.Size]byte
	expires                time.Time
}

func newModuleToken() string {
	var token [16]byte
	_, _ = rand.Read(token[:])
	return hex.EncodeToString(token[:])
}

func (engine *nativeEngine) discardModulePreviewsLocked(id string) {
	for token, preview := range engine.modulePreviews {
		if preview.id == id || time.Now().After(preview.expires) {
			delete(engine.modulePreviews, token)
			_ = os.Remove(filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip"))
		}
	}
}

func (engine *nativeEngine) stageModuleLocked(raw []byte, preview modulePreview) (string, error) {
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return "", err
	}
	if engine.modulePreviews == nil {
		engine.modulePreviews = make(map[string]modulePreview)
	}
	engine.discardModulePreviewsLocked("")
	if entries, err := os.ReadDir(folder); err == nil {
		for _, entry := range entries {
			token, ok := strings.CutSuffix(entry.Name(), ".zip")
			if _, active := engine.modulePreviews[token]; !active && ok && modulePackageToken.MatchString(token) {
				_ = os.Remove(filepath.Join(folder, entry.Name()))
			}
		}
	}
	token := newModuleToken()
	if err := os.WriteFile(filepath.Join(folder, token+".zip"), raw, 0o600); err != nil {
		return "", err
	}
	preview.digest = sha256.Sum256(raw)
	preview.expires = time.Now().Add(modulePackageTTL)
	engine.modulePreviews[token] = preview
	return token, nil
}
