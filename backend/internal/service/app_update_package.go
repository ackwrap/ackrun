package service

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"errors"
	"io"
	"os"
	"strings"
)

// The release label is checked before downloading. Check the package itself
// after the digest, so an old IPK accidentally labeled as embedded stays blocked.
const embeddedUpdateProfile = "ackwrap-embedded-v1"

const maxUpdateControlArchive = 128 << 10

func verifyEmbeddedUpdatePackage(path, version, arch string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	// build.py puts control.tar.gz before data.tar.gz. Never unpack package data
	// or run package tools or scripts to decide whether an update is compatible.
	compressed, err := gzip.NewReader(file)
	if err != nil {
		return errors.New("Unable to read Ackwrap IPK archive")
	}
	defer compressed.Close()
	outer := tar.NewReader(io.LimitReader(compressed, maxUpdateControlArchive))
	format, err := readUpdateTarEntry(outer, "debian-binary")
	if err != nil || !bytes.Equal(format, []byte("2.0\n")) {
		return errors.New("Ackwrap IPK format not supported")
	}
	controlArchive, err := readUpdateTarEntry(outer, "control.tar.gz")
	if err != nil {
		return err
	}
	if header, err := outer.Next(); err != nil || header.Name != "data.tar.gz" || header.Typeflag != tar.TypeReg || header.Size <= 0 {
		return errors.New("Ackwrap IPK Missing Data Archive")
	}
	controlTar, err := gzip.NewReader(bytes.NewReader(controlArchive))
	if err != nil {
		return errors.New("Unable to read Ackwrap IPK control archive")
	}
	defer controlTar.Close()
	fields := make(map[string]string)
	entries := tar.NewReader(io.LimitReader(controlTar, maxUpdateControlArchive))
	seenControl := false
	for {
		header, err := entries.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return errors.New("Ackwrap IPK control archive incomplete")
		}
		if header.Name != "control" {
			continue
		}
		if seenControl {
			return errors.New("Ackwrap IPK Control File Duplication")
		}
		seenControl = true
		control, err := readBoundedUpdateEntry(entries, header)
		if err != nil {
			return err
		}
		for line := range strings.SplitSeq(string(control), "\n") {
			if line == "" || strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t") {
				continue
			}
			key, value, ok := strings.Cut(line, ":")
			if !ok {
				return errors.New("Ackwrap IPK control field format is invalid")
			}
			key = strings.ToLower(strings.TrimSpace(key))
			if _, duplicate := fields[key]; duplicate {
				return errors.New("Ackwrap IPK Control Field Repeat")
			}
			fields[key] = strings.TrimSpace(value)
		}
	}
	if fields["package"] != "ackwrap" || fields["version"] != version+"-1" ||
		fields["architecture"] != arch || fields["x-ackwrap-runtime"] != embeddedUpdateProfile {
		return errors.New("IPK package name, version, architecture or embedded core tags do not match")
	}
	return nil
}

func readUpdateTarEntry(reader *tar.Reader, name string) ([]byte, error) {
	header, err := reader.Next()
	if err != nil || header.Name != name {
		return nil, errors.New("Ackwrap IPK lacks effective control archive")
	}
	return readBoundedUpdateEntry(reader, header)
}

func readBoundedUpdateEntry(reader *tar.Reader, header *tar.Header) ([]byte, error) {
	if header.Typeflag != tar.TypeReg || header.Size <= 0 || header.Size > maxUpdateControlArchive {
		return nil, errors.New("Ackwrap IPK Control File Invalid")
	}
	data, err := io.ReadAll(reader)
	if err != nil || int64(len(data)) != header.Size {
		return nil, errors.New("Ackwrap IPK Control File Incomplete")
	}
	return data, nil
}
