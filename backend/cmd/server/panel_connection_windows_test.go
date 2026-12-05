package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
)

func TestWindowsPanelAccountsFromInstallOrRestart(t *testing.T) {
	const account = "S-1-5-21-101-202-303-1001"
	installed, err := windowsPanelInstallAccounts([]string{"Ackwrap", account, "0"})
	if _, allowed := installed[account]; err != nil || !allowed || len(installed) != 1 {
		t.Fatal("a non-interactive administrator install must grant only the installer account")
	}
	for _, args := range [][]string{
		{"Ackwrap"},
		{"Ackwrap", "S-1-5-18", "0"},
	} {
		accounts, err := windowsPanelInstallAccounts(args)
		if err != nil || len(accounts) != 0 {
			t.Fatal("normal restarts and LocalSystem updates must not grant additional accounts")
		}
	}
}

func TestWindowsPanelConnectionReplacesProtectedRecord(t *testing.T) {
	current, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	account := current.User.Sid.String()
	dir := t.TempDir()
	record := filepath.Join(dir, account+".json")
	for _, blob := range []string{
		`{"pid":10,"port":49152,"token":"synthetic-first-connection"}`,
		`{"pid":11,"port":49153,"token":"synthetic-restarted-connection"}`,
	} {
		if err := writeWindowsPanelConnection(dir, account, []byte(blob)); err != nil {
			t.Fatal(err)
		}
		got, err := os.ReadFile(record)
		if err != nil || string(got) != blob {
			t.Fatal("the protected file must contain the latest complete connection")
		}
		security, err := windows.GetNamedSecurityInfo(record, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
		if err != nil {
			t.Fatal(err)
		}
		if dacl := security.String(); !strings.Contains(dacl, "D:P") ||
			!strings.Contains(dacl, ";;;"+account+")") ||
			strings.Contains(dacl, ";;;WD)") || strings.Contains(dacl, ";;;BU)") ||
			strings.Contains(dacl, ";;;AU)") {
			t.Fatal("the connection file must protect the installing account's credential from other users")
		}
	}
}
