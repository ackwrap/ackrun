# Ackwrap GUI

`ackwrap-gui.exe` is a Windows shell for service discovery, a single-instance window, and WebView2. `ackwrap-service.exe` supplies the Vue UI, REST API, WebSocket, database, and sing-box lifecycle.

The default address is `http://127.0.0.1:18080`. The GUI checks the Ackwrap runtime at `/api/v1/runtime` before navigating. Closing the window leaves the service and core running.

## Development

Use Go 1.26.3+, Wails CLI v2.13.0, and Microsoft Edge WebView2 Runtime.

```powershell
go install github.com/wailsapp/wails/v2/cmd/wails@v2.13.0
go test ./...
go vet ./...
go build ./...
wails build -nopackage -clean
```

Run `wails dev` for development. Until the Windows Service entry point is available, start the backend on port 18080.

```powershell
$env:ACKWRAP_LISTEN_ADDR = "127.0.0.1:18080"
Set-Location ..\backend
python scripts/embedded-core.py run ./cmd/server
```

To override the service address for testing, supply a loopback HTTP URL.

```powershell
$env:ACKWRAP_GUI_SERVICE_URL = "http://127.0.0.1:18081"
wails dev
```

## Source Layout

- `main.go` configures the window, loader, and single-instance handling.
- `app.go` validates the service URL and handles probing, retries, and navigation.
- `loader/` contains the lightweight service-unavailable page.

Keep generated `build/bin/` and `loader/wailsjs/` files local.
