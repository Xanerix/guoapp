package core

import "context"

func (engine *nativeEngine) sourceDevices(ctx context.Context, source string, register bool) (map[string]any, error) {
	if !nativeSourceAvailable(source) {
		return map[string]any{"ready": true}, nil
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	devices, ok := providerAs[DeviceProvider](p)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	ready, err := devices.Devices(ctx, register)
	if err != nil {
		return nil, err
	}
	if register {
		engine.mu.Lock()
		engine.commitProviderStateLocked(source)
		var snapshot *nativeCatalogSnapshot
		if engine.downloader.isIncognito(source) {
			engine.markIncognitoSourceLocked(source)
		} else {
			s := engine.snapshotCatalogDiskLocked()
			snapshot = &s
		}
		engine.mu.Unlock()
		if snapshot != nil {
			if err := engine.writeCatalogSnapshot(*snapshot); err != nil {
				return nil, err
			}
		}
	}
	return map[string]any{"ready": ready}, nil
}

func (engine *nativeEngine) sourceAccount(ctx context.Context, source, command string, payload []byte) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	account, ok := providerAs[AccountProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	if source == "hongguo" && (command == "login" || command == "logout") {
		engine.releasePlaybackScopes()
		defer engine.releasePlaybackScopes()
	}
	return account.Account(ctx, command, payload)
}
