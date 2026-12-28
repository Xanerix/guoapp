package core

import (
	"os"

	"golang.org/x/sys/unix"
)

func withDiagnosticLock(dir string, work func() error) error {
	file, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer file.Close()
	for {
		err = unix.Flock(int(file.Fd()), unix.LOCK_EX)
		if err != unix.EINTR {
			break
		}
	}
	if err != nil {
		return err
	}
	return work()
}
