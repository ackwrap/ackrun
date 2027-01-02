package service

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/gofrs/uuid/v5"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
)

func TestTrafficInsightsAggregatorDimensionsAndFiltering(t *testing.T) {
	baseTime := time.Date(2026, 4, 1, 10, 0, 0, 0, time.UTC)
	agg := newTrafficInsightsAggregator(10, baseTime)

	agg.Record(trafficConnectionRecord{
		Domain:        "api.example.com",
		DestIP:        "198.51.100.10",
		SourceIP:      "192.168.1.20",
		Process:       "chrome.exe",
		Outbound:      "HK-01",
		OutboundType:  "vless",
		Direction:     model.TrafficDirectionProxy,
		Rule:          "domain_suffix=[example.com] => route(proxy)",
		Chain:         []string{"HK-01", "proxy"},
		UploadBytes:   100,
		DownloadBytes: 900,
		SeenAt:        baseTime.Add(1 * time.Second).UnixMilli(),
	})
	agg.Record(trafficConnectionRecord{
		Domain:        "api.example.com",
		DestIP:        "198.51.100.10",
		SourceIP:      "192.168.1.20",
		Process:       "chrome.exe",
		Outbound:      "direct",
		OutboundType:  "direct",
		Direction:     model.TrafficDirectionDirect,
		Rule:          "domain=[api.example.com] => route(direct)",
		Chain:         []string{"direct"},
		UploadBytes:   50,
		DownloadBytes: 150,
		SeenAt:        baseTime.Add(2 * time.Second).UnixMilli(),
	})
	agg.Record(trafficConnectionRecord{
		Domain:        "ads.tracker.invalid",
		DestIP:        "203.0.113.5",
		SourceIP:      "192.168.1.33",
		Outbound:      "block",
		OutboundType:  "block",
		Direction:     model.TrafficDirectionBlock,
		Rule:          "domain_suffix=[tracker.invalid] => reject",
		Chain:         []string{"block"},
		UploadBytes:   0,
		DownloadBytes: 0,
		SeenAt:        baseTime.Add(3 * time.Second).UnixMilli(),
	})

	active := []trafficConnectionRecord{
		{
			Domain:        "video.example.org",
			DestIP:        "198.51.100.25",
			SourceIP:      "192.168.1.21",
			Outbound:      "JP-02",
			OutboundType:  "trojan",
			Direction:     model.TrafficDirectionProxy,
			Rule:          "final",
			Chain:         []string{"JP-02", "proxy"},
			UploadBytes:   300,
			DownloadBytes: 2700,
			SeenAt:        baseTime.Add(4 * time.Second).UnixMilli(),
			Active:        true,
		},
	}

	resp := agg.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain}, active)
	if !resp.CoreRunning {
		t.Fatal("expected CoreRunning=true")
	}
	if resp.Summary.TotalConnections != 4 || resp.Summary.ActiveConnections != 1 || resp.Summary.BlockedConnections != 1 {
		t.Fatalf("unexpected summary counts: %+v", resp.Summary)
	}
	if resp.Summary.ProxyBytes != 4000 || resp.Summary.DirectBytes != 200 {
		t.Fatalf("unexpected summary byte split: %+v", resp.Summary)
	}
	if len(resp.Rows) != 3 {
		t.Fatalf("domain rows = %d, want 3", len(resp.Rows))
	}
	if resp.Rows[0].Key != "video.example.org" || resp.Rows[0].ActiveConnections != 1 {
		t.Fatalf("top row = %+v, want active video.example.org", resp.Rows[0])
	}
	if resp.Rows[1].Key != "api.example.com" || len(resp.Rows[1].Exits) != 2 {
		t.Fatalf("second row = %+v, want api.example.com with 2 exits", resp.Rows[1])
	}
	if resp.Rows[1].LatestMatch == nil || resp.Rows[1].LatestMatch.Rule != "domain=[api.example.com] => route(direct)" {
		t.Fatalf("unexpected latest match: %+v", resp.Rows[1].LatestMatch)
	}

	// Direction filter should restrict per-row exits and bytes to direct only.
	directResp := agg.Query(model.TrafficInsightsQuery{
		Dimension: model.TrafficDimensionDomain,
		Direction: model.TrafficDirectionDirect,
	}, active)
	if len(directResp.Rows) != 1 || directResp.Rows[0].Key != "api.example.com" {
		t.Fatalf("direct filtered rows = %+v, want only api.example.com", directResp.Rows)
	}
	if directResp.Rows[0].UploadBytes != 50 || directResp.Rows[0].DownloadBytes != 150 || len(directResp.Rows[0].Exits) != 1 {
		t.Fatalf("direct filtered row counters wrong: %+v", directResp.Rows[0])
	}

	// Source dimension groups process name when present and source IP otherwise.
	sourceResp := agg.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionSource}, active)
	if len(sourceResp.Rows) != 3 {
		t.Fatalf("source rows = %d, want 3", len(sourceResp.Rows))
	}
	if sourceResp.Rows[0].Label != "192.168.1.21" || sourceResp.Rows[1].Label != "chrome.exe" {
		t.Fatalf("unexpected source ordering: %+v", sourceResp.Rows)
	}

	// Search filter matches rule text as well as domain/exit.
	searchResp := agg.Query(model.TrafficInsightsQuery{
		Dimension: model.TrafficDimensionDomain,
		Search:    "tracker.invalid",
	}, active)
	if len(searchResp.Rows) != 1 || searchResp.Rows[0].Key != "ads.tracker.invalid" {
		t.Fatalf("search rows = %+v, want ads.tracker.invalid", searchResp.Rows)
	}

	// Reset clears accumulated closed buckets.
	agg.Reset(baseTime.Add(10 * time.Second))
	afterReset := agg.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain}, nil)
	if len(afterReset.Rows) != 0 || afterReset.Summary.TotalConnections != 0 {
		t.Fatalf("expected empty after reset, got %+v", afterReset)
	}
}

func TestTrafficInsightsDirectionKeepsMatchingEvidence(t *testing.T) {
	agg := newTrafficInsightsAggregator(10, time.Now())
	for i := range trafficInsightsMaxExitsPerRow {
		agg.Record(trafficConnectionRecord{
			Domain: "shared.invalid", Outbound: fmt.Sprintf("node-%d", i), Direction: model.TrafficDirectionProxy,
			DestIP: "192.0.2.2", Rule: "via proxy", SeenAt: 1, UploadBytes: 10,
		})
	}
	agg.Record(trafficConnectionRecord{
		Domain: "shared.invalid", Outbound: "direct", Direction: model.TrafficDirectionDirect,
		DestIP: "192.0.2.1", Rule: "via direct", SeenAt: 2, UploadBytes: 20,
	})
	active := []trafficConnectionRecord{{
		Domain: "shared.invalid", Outbound: "node-0", Direction: model.TrafficDirectionProxy,
		DestIP: "192.0.2.3", Rule: "active proxy", SeenAt: 3,
	}}
	query := model.TrafficInsightsQuery{Direction: model.TrafficDirectionDirect}
	resp := agg.Query(query, active)
	if len(resp.Rows) != 1 {
		t.Fatal("a new direction disappeared at the exit detail limit")
	}
	row := resp.Rows[0]
	if row.Connections != 1 || row.ActiveConnections != 0 || row.UploadBytes != 20 ||
		row.LatestMatch == nil || row.LatestMatch.Rule != "via direct" || row.SampleIP != "192.0.2.1" || row.LastSeenAt != 2 {
		t.Fatalf("mixed direction evidence: %+v", row)
	}
	query.Search = "active proxy"
	if len(agg.Query(query, active).Rows) != 0 {
		t.Fatal("search matched a different direction")
	}
}

func TestTrafficInsightsLiveOverlayIsIsolated(t *testing.T) {
	agg := newTrafficInsightsAggregator(500, time.Now())
	rec := trafficConnectionRecord{
		Domain: "sample.example", DestIP: "192.0.2.1", SourceIP: "192.0.2.2",
		Direction: model.TrafficDirectionProxy, Outbound: "proxy", Rule: "closed",
		Chain: []string{"proxy"}, UploadBytes: 100, SeenAt: 1,
	}
	agg.Record(rec)
	other := rec
	other.Domain = "other.example"
	agg.Record(other)
	live := rec
	live.Rule, live.SeenAt = "live", 2
	query := model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain}
	for range 2 {
		rows := agg.Query(query, []trafficConnectionRecord{live, live}).Rows
		if len(rows) != 2 || rows[0].UploadBytes != 300 || rows[0].ActiveConnections != 2 ||
			rows[0].LatestMatch.Rule != "live" || rows[0].Exits[0].Connections != 3 {
			t.Fatalf("unexpected live rows: %+v", rows)
		}
		for _, row := range rows {
			row.Exits[0].UploadBytes = 0
			row.LatestMatch.Chain[0] = "changed"
		}
	}
	for _, row := range agg.Query(query, nil).Rows {
		if row.UploadBytes != 100 || row.ActiveConnections != 0 || row.Exits[0].UploadBytes != 100 ||
			row.LatestMatch.Rule != "closed" || row.LatestMatch.Chain[0] != "proxy" {
			t.Fatalf("query changed closed history: %+v", row)
		}
	}
}

func TestTrafficInsightsAggregatorEviction(t *testing.T) {
	baseTime := time.Date(2026, 4, 1, 10, 0, 0, 0, time.UTC)
	agg := newTrafficInsightsAggregator(2, baseTime)

	for i, domain := range []string{"oldest.example", "mid.example", "newest.example"} {
		agg.Record(trafficConnectionRecord{
			Domain:        domain,
			Outbound:      "direct",
			OutboundType:  "direct",
			Direction:     model.TrafficDirectionDirect,
			Rule:          "final",
			UploadBytes:   10,
			DownloadBytes: 20,
			SeenAt:        baseTime.Add(time.Duration(i+1) * time.Second).UnixMilli(),
		})
	}

	resp := agg.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain}, nil)
	if !resp.Summary.Evicted {
		t.Fatal("expected Evicted=true when exceeding bucket cap")
	}
	if len(resp.Rows) != 2 {
		t.Fatalf("rows = %d, want 2", len(resp.Rows))
	}
	for _, row := range resp.Rows {
		if row.Key == "oldest.example" {
			t.Fatalf("oldest.example should have been evicted: %+v", resp.Rows)
		}
	}
}

func TestTrafficInsightsEmbeddedIntegration(t *testing.T) {
	echoLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	defer echoLn.Close()
	go func() {
		for {
			conn, err := echoLn.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				_, _ = io.Copy(c, c)
			}(conn)
		}
	}()
	echoPort := echoLn.Addr().(*net.TCPAddr).Port
	echoAddr := echoLn.Addr().String()

	probeLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("reserve mixed port: %v", err)
	}
	mixedPort := probeLn.Addr().(*net.TCPAddr).Port
	_ = probeLn.Close()
	mixedAddr := fmt.Sprintf("127.0.0.1:%d", mixedPort)

	cfg := fmt.Sprintf(`{
		"log": {"level": "error"},
		"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": %d}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {
			"final": "direct",
			"rules": [{"port": [%d], "outbound": "direct"}]
		}
	}`, mixedPort, echoPort)

	svc := newEmbeddedServiceFixture(t, cfg, NewEmbeddedCore())
	if _, err := svc.Start(); err != nil {
		t.Fatalf("start embedded core: %v", err)
	}
	t.Cleanup(func() { _, _ = svc.Shutdown() })

	openTunnel := func() (net.Conn, *bufio.Reader) {
		t.Helper()
		conn, err := net.DialTimeout("tcp", mixedAddr, 2*time.Second)
		if err != nil {
			t.Fatalf("dial mixed: %v", err)
		}
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			t.Fatalf("set deadline: %v", err)
		}
		if _, err := fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", echoAddr, echoAddr); err != nil {
			t.Fatalf("write CONNECT: %v", err)
		}
		reader := bufio.NewReader(conn)
		resp, err := http.ReadResponse(reader, &http.Request{Method: http.MethodConnect})
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("CONNECT failed: resp=%v err=%v", resp, err)
		}
		_ = conn.SetDeadline(time.Time{})
		return conn, reader
	}

	sendEcho := func(conn net.Conn, reader *bufio.Reader, payload string) {
		t.Helper()
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			t.Fatalf("set deadline: %v", err)
		}
		defer conn.SetDeadline(time.Time{})
		if _, err := io.WriteString(conn, payload); err != nil {
			t.Fatalf("write payload: %v", err)
		}
		buf := make([]byte, len(payload))
		if _, err := io.ReadFull(reader, buf); err != nil {
			t.Fatalf("read echo: %v", err)
		}
	}

	// A second recorder below exercises a full observer buffer against the
	// same real manager, independently of the dashboard's queries and resets.
	instance := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	burst := newTrafficInsightsRecorder(instance.insightsRecorder.Load().manager)

	// First connection closes; second stays active during query.
	closedConn, closedReader := openTunnel()
	const closedPayload = "closed-connection-payload-0123456789\n"
	sendEcho(closedConn, closedReader, closedPayload)
	_ = closedConn.Close()

	activeConn, activeReader := openTunnel()
	t.Cleanup(func() { _ = activeConn.Close() })
	const activePayload = "active-connection-payload-abcdefghij\n"
	sendEcho(activeConn, activeReader, activePayload)

	// The write counter is published just after the peer can read the bytes.
	const beforeReset = int64(len(closedPayload) + len(activePayload))
	var resp model.TrafficInsightsResponse
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		resp = svc.TrafficInsights(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionIP})
		if resp.Summary.TotalConnections == 2 && resp.Summary.ActiveConnections == 1 &&
			resp.Summary.TotalUploadBytes == beforeReset && resp.Summary.TotalDownloadBytes == beforeReset {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}

	if !resp.CoreRunning {
		t.Fatal("expected CoreRunning=true")
	}
	if resp.Summary.TotalConnections != 2 || resp.Summary.ActiveConnections != 1 ||
		resp.Summary.TotalUploadBytes != beforeReset || resp.Summary.TotalDownloadBytes != beforeReset {
		t.Fatalf("expected both echo payloads before reset, got %+v", resp.Summary)
	}
	if len(resp.Rows) == 0 || resp.Rows[0].Key != "127.0.0.1" {
		t.Fatalf("expected aggregated row for 127.0.0.1, got %+v", resp.Rows)
	}
	if resp.Rows[0].LatestMatch == nil || !strings.Contains(resp.Rows[0].LatestMatch.Rule, fmt.Sprintf("%d", echoPort)) {
		t.Fatalf("expected matched rule evidence containing port %d, got %+v", echoPort, resp.Rows[0].LatestMatch)
	}

	if !svc.ResetTrafficInsights() {
		t.Fatal("could not reset while a connection was active")
	}
	query := model.TrafficInsightsQuery{Dimension: model.TrafficDimensionIP}
	if got := svc.TrafficInsights(query); got.Summary.TotalConnections != 0 || len(got.Rows) != 0 {
		t.Fatalf("pre-reset traffic reappeared: %+v", got.Summary)
	}
	const payload = "increment only"
	sendEcho(activeConn, activeReader, payload)
	checkDelta := func(active int64) {
		t.Helper()
		var summary model.TrafficInsightsSummary
		for until := time.Now().Add(2 * time.Second); time.Now().Before(until); {
			summary = svc.TrafficInsights(query).Summary
			if summary.TotalUploadBytes == int64(len(payload)) && summary.TotalDownloadBytes == int64(len(payload)) &&
				summary.TotalConnections == 1 && summary.ActiveConnections == active {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatalf("incorrect post-reset delta: %+v", summary)
	}
	checkDelta(1)
	_ = activeConn.Close()
	checkDelta(0)

	// Drop one close and deliver the other twice. Do not call Query: that
	// would repair the missing record even without observer reconciliation.
	history := burst.manager.ClosedConnections()
	if len(history) != 2 {
		t.Fatalf("expected two closed tunnels, got %d", len(history))
	}
	events := make(chan trafficcontrol.ConnectionEvent, 2)
	for range cap(events) {
		events <- trafficcontrol.ConnectionEvent{Type: trafficcontrol.ConnectionEventClosed, Metadata: history[0]}
	}
	close(events)
	burst.run(events, nil)
	if got := burst.agg.summary; got.TotalConnections != 2 || got.TotalUploadBytes != beforeReset+int64(len(payload)) {
		t.Fatalf("incomplete or duplicated observer history: %+v", got)
	}

	if !svc.ResetTrafficInsights() {
		t.Fatal("expected ResetTrafficInsights() to return true while running")
	}
	afterReset := svc.TrafficInsights(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionIP})
	if len(afterReset.Rows) != 0 || afterReset.Summary.TotalConnections != 0 {
		t.Fatalf("expected empty insights after reset, got %+v", afterReset)
	}
}

func TestTrafficInsightsRecorderResetDropsBoundaryClosed(t *testing.T) {
	recorder := newTrafficInsightsRecorder(nil)
	recorder.Reset()

	// A connection entering leave() during Reset() before active snapshot has
	// ClosedAt <= resetAt and is not in baseline; it must be dropped.
	upBefore := new(atomic.Int64)
	downBefore := new(atomic.Int64)
	upBefore.Store(128)
	downBefore.Store(256)
	boundaryID, _ := uuid.NewV4()
	boundaryMeta := &trafficcontrol.TrackerMetadata{
		ID:           boundaryID,
		Metadata:     adapter.InboundContext{Domain: "boundary.example.com"},
		CreatedAt:    recorder.resetAt.Add(-time.Second),
		ClosedAt:     recorder.resetAt,
		Upload:       upBefore,
		Download:     downBefore,
		Outbound:     "direct",
		OutboundType: "direct",
	}

	recorder.mu.Lock()
	recorder.recordClosedLocked(boundaryMeta)
	recorder.mu.Unlock()

	if resp := recorder.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain}); resp.Summary.TotalConnections != 0 || len(resp.Rows) != 0 {
		t.Fatalf("boundary-closed connection leaked past Reset: %+v", resp)
	}

	// A connection baselined at Reset() that closes in the same tick with additional bytes
	// must only record its post-reset delta.
	upActive := new(atomic.Int64)
	downActive := new(atomic.Int64)
	upActive.Store(150)
	downActive.Store(340)
	activeID, _ := uuid.NewV4()
	recorder.mu.Lock()
	recorder.baseline[activeID] = trafficBaseline{upload: 100, download: 300}
	recorder.recordClosedLocked(&trafficcontrol.TrackerMetadata{
		ID:           activeID,
		Metadata:     adapter.InboundContext{Domain: "delta.example.com"},
		CreatedAt:    recorder.resetAt.Add(-time.Second),
		ClosedAt:     recorder.resetAt,
		Upload:       upActive,
		Download:     downActive,
		Outbound:     "HK-01",
		OutboundType: "vless",
	})
	recorder.mu.Unlock()

	got := recorder.Query(model.TrafficInsightsQuery{Dimension: model.TrafficDimensionDomain})
	if got.Summary.TotalConnections != 1 || got.Summary.TotalUploadBytes != 50 || got.Summary.TotalDownloadBytes != 40 {
		t.Fatalf("unexpected post-reset delta summary: %+v", got.Summary)
	}
}
