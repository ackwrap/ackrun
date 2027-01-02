package service

import (
	"errors"
	"strconv"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type trafficRuntimeFixture struct {
	embeddedInstanceFixture
	embeddedRuntimeOps // Only counter reads are used by these tests.
	upload, download   int64
	err                error
}

func (f *trafficRuntimeFixture) trafficTotals() (int64, int64, error) {
	return f.upload, f.download, f.err
}

func testTrafficRecorder(t *testing.T, instance EmbeddedCoreInstance) *TrafficUsageService {
	t.Helper()
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	core := &SingboxService{
		embeddedRun:   &embeddedRun{instance: instance},
		coreStartedAt: time.Now().Add(-time.Minute),
	}
	return NewTrafficUsageService(db, core)
}

func TestTrafficTotalsFollowReadyInstance(t *testing.T) {
	instance := &trafficRuntimeFixture{}
	svc := testTrafficRecorder(t, instance).core
	check := func(wantUp, wantDown int64, wantOK bool) {
		t.Helper()
		up, down, ok := svc.TrafficTotals()
		if up != wantUp || down != wantDown || ok != wantOK {
			t.Fatalf("totals = (%d, %d, %t), want (%d, %d, %t)", up, down, ok, wantUp, wantDown, wantOK)
		}
	}
	check(0, 0, true)
	instance.upload, instance.download = 1<<33, 1<<40
	check(1<<33, 1<<40, true)
	instance.err = errors.New("counter unavailable")
	check(0, 0, false)
	instance.err = nil
	instance.download = -1
	check(0, 0, false)
	svc.embeddedRun = &embeddedRun{instance: &trafficRuntimeFixture{upload: 12, download: 25}}
	check(12, 25, true)
	svc.stopping = true
	check(0, 0, false)
	svc.stopping = false
	svc.closing.Store(true)
	check(0, 0, false)
}

func TestTrafficRecorderCollectsCountersAndPreservesUsageOnFailure(t *testing.T) {
	core := &trafficRuntimeFixture{upload: 1000, download: 2000}
	svc := testTrafficRecorder(t, core)
	svc.Sample()
	core.upload, core.download = 1100, 2300
	svc.Sample()
	got, err := svc.store.GetMonthlyTraffic(time.Now().In(svc.location))
	if err != nil || got.UploadBytes != 100 || got.DownloadBytes != 300 || svc.Error() != "" {
		t.Fatalf("usage = %+v, error = %v, collection error = %q", got, err, svc.Error())
	}
	core.err = errors.New("合成采样失败")
	svc.Sample()
	if svc.Error() != core.err.Error() {
		t.Fatalf("missing collection error: %q", svc.Error())
	}
	core.err = nil
	core.upload, core.download = 1120, 2330
	svc.Sample()
	got, err = svc.store.GetMonthlyTraffic(time.Now().In(svc.location))
	if err != nil || got.UploadBytes != 120 || got.DownloadBytes != 330 || svc.Error() != "" {
		t.Fatalf("recovered usage = %+v, error = %v, collection error = %q", got, err, svc.Error())
	}
	core.upload = -1
	svc.Sample()
	if svc.Error() == "" {
		t.Fatal("accepted invalid counters")
	}
}

func TestTrafficRecorderSkipsUnreadyCoreAndSeparatesReplacementSession(t *testing.T) {
	core := &trafficRuntimeFixture{upload: 1000, download: 2000}
	svc := testTrafficRecorder(t, core)
	svc.core.stopping = true
	core.err = errors.New("不应读取正在停止的实例")
	svc.Sample()
	if svc.Error() != "" {
		t.Fatalf("collected from a stopping instance: %s", svc.Error())
	}
	svc.core.stopping = false
	core.err = nil
	svc.Sample() // Baseline the old instance without counting historical usage.
	core.upload, core.download = 1010, 2020
	svc.core.closing.Store(true)
	svc.Sample() // Still collect the last counters before graceful shutdown.
	svc.core.closing.Store(false)
	svc.core.embeddedRun = &embeddedRun{instance: &trafficRuntimeFixture{upload: 1200, download: 2400}}
	svc.core.coreStartedAt = time.Now()
	svc.Sample()
	got, err := svc.store.GetMonthlyTraffic(time.Now().In(svc.location))
	if err != nil || got.UploadBytes != 1210 || got.DownloadBytes != 2420 || svc.Error() != "" {
		t.Fatalf("usage = %+v, error = %v, collection error = %q", got, err, svc.Error())
	}
}

func TestSubscriptionSummaryIgnoresManualAndFindsNextExpiry(t *testing.T) {
	now := time.Date(2026, 11, 3, 10, 0, 0, 0, time.UTC)
	items := []model.Subscription{
		{Name: "local", URL: "manual://local", TrafficTotalBytes: 1000, ExpireAt: now.Add(time.Hour).UnixMilli()},
		{Name: "expired", TrafficTotalBytes: 100, ExpireAt: now.Add(-time.Hour).UnixMilli()},
		{Name: "later", TrafficTotalBytes: 200, ExpireAt: now.Add(48 * time.Hour).UnixMilli()},
		{Name: "next", TrafficTotalBytes: 300, ExpireAt: now.Add(24 * time.Hour).UnixMilli()},
		{Name: "unknown", TrafficTotalBytes: 0},
	}
	got := summarizeSubscriptions(items, now)
	if got.SubscriptionTotalBytes != 600 || got.SubscriptionCount != 4 || got.TrafficReportedCount != 3 || got.ExpiredSubscriptionCount != 1 || got.NextExpiry == nil || got.NextExpiry.Name != "next" {
		t.Fatalf("subscription summary = %+v", got)
	}
	if empty := summarizeSubscriptions(nil, now); empty.NextExpiry != nil || empty.SubscriptionCount != 0 {
		t.Fatalf("empty summary = %+v", empty)
	}
}

func TestSubscriptionSummaryUsesProviderExpiryMilliseconds(t *testing.T) {
	now := time.Date(2026, 11, 3, 10, 0, 0, 0, time.UTC)
	parseExpiry := func(at time.Time) int64 {
		return parseSubscriptionUserInfo("expire=" + strconv.FormatInt(at.Unix(), 10)).ExpireAt
	}
	items := []model.Subscription{
		{Name: "expired", ExpireAt: parseExpiry(now.Add(-time.Second))},
		{Name: "due-now", ExpireAt: parseExpiry(now)},
		{Name: "next", ExpireAt: parseExpiry(now.Add(time.Hour))},
		{Name: "later", ExpireAt: parseExpiry(now.Add(24 * time.Hour))},
	}
	got := summarizeSubscriptions(items, now)
	if got.ExpiredSubscriptionCount != 2 || got.NextExpiry == nil || got.NextExpiry.Name != "next" || got.NextExpiry.ExpireAt != now.Add(time.Hour).UnixMilli() {
		t.Fatalf("provider expiry summary = %+v", got)
	}
	if expired := summarizeSubscriptions(items[:2], now); expired.NextExpiry != nil || expired.ExpiredSubscriptionCount != 2 {
		t.Fatalf("expired subscriptions were returned as upcoming: %+v", expired)
	}
}
