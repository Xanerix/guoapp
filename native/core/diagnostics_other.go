//go:build !linux

package core

func withDiagnosticLock(_ string, work func() error) error {
	return work()
}
