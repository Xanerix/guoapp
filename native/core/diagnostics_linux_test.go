package core

import (
	"fmt"
	"os"
	"os/exec"
	"sync"
	"testing"
)

func TestDiagnosticLinuxProcesses(t *testing.T) {
	const count = 40
	const limit = 14000
	if dir := os.Getenv("GUOAPP_TEST_DIAGNOSTIC_DIR"); dir != "" {
		log := newDiagnosticLog(dir)
		log.limit = limit
		for i := range count {
			if err := log.write(diagnosticEvent{Event: "app.test", Message: fmt.Sprintf("%d-%d", os.Getpid(), i)}); err != nil {
				t.Fatal(err)
			}
		}
		return
	}
	dir := t.TempDir()
	log := newDiagnosticLog(dir)
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			cmd := exec.Command(os.Args[0], "-test.run=^TestDiagnosticLinuxProcesses$")
			cmd.Env = append(os.Environ(), "GUOAPP_TEST_DIAGNOSTIC_DIR="+dir)
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Errorf("child: %v %s", err, out)
			}
		})
	}
	wg.Wait()
	seen := map[string]bool{}
	for _, path := range []string{log.path, log.path + ".1"} {
		info, err := os.Stat(path)
		if err != nil || info.Size() > limit {
			t.Fatalf("bad rotation: %v %v", info, err)
		}
		for _, event := range readDiagnosticEvents(t, path) {
			seen[event.Message] = true
		}
	}
	if len(seen) != 4*count {
		t.Fatalf("got %d distinct events", len(seen))
	}
}
