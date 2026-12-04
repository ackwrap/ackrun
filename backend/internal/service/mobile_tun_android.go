package service

import "golang.org/x/sys/unix"

func mobileTUNName(fd int) (string, error) {
	request, err := unix.NewIfreq("")
	if err != nil {
		return "", err
	}
	if err := unix.IoctlIfreq(fd, unix.TUNGETIFF, request); err != nil {
		return "", err
	}
	return request.Name(), nil
}
