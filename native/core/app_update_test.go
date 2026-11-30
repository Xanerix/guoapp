package core

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
)

func TestInstallIDConcurrentInitialization(t *testing.T) {
	dir := t.TempDir()
	engine := &nativeEngine{directory: dir}

	const workers = 16
	ids := make([]string, workers)
	errs := make([]error, workers)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			<-start
			ids[index], errs[index] = engine.installID()
		}(i)
	}
	close(start)
	wg.Wait()

	for i, err := range errs {
		if err != nil {
			t.Fatalf("worker %d returned error: %v", i, err)
		}
		if !nativeInstallIDPattern.MatchString(ids[i]) {
			t.Fatalf("worker %d returned invalid id %q", i, ids[i])
		}
		if ids[i] != ids[0] {
			t.Fatalf("worker %d returned id %q, want %q", i, ids[i], ids[0])
		}
	}

	raw, err := os.ReadFile(filepath.Join(dir, "install-id"))
	if err != nil {
		t.Fatalf("read install-id: %v", err)
	}
	if string(raw) != ids[0] {
		t.Fatalf("disk install-id = %q, want %q", string(raw), ids[0])
	}
}
