//go:build !android && !ios

package mobilehost

func lockDataDir(string) (func() error, error) {
	return func() error { return nil }, nil
}
