//go:build with_ai

package gateway

import (
	"slices"

	"github.com/ackwrap/ackrun/internal/model"
)

// A zero rate from an older workspace meant "unset". New saves include the
// exact list of configured fields, including explicit zero overrides.
func effectiveRates(e Entry, spec *model.AIModelSpec) (model.AIRates, int64) {
	p := e.Provider
	var rates model.AIRates
	var effectiveAt int64
	set := func(dst **float64, name string, value float64, fields []string, at int64) {
		if value > 0 || slices.Contains(fields, name) {
			*dst = &value
			effectiveAt = max(effectiveAt, at)
		}
	}
	apply := func(in, out, read, write float64, fields []string, at int64) {
		set(&rates.Input, "input", in, fields, at)
		set(&rates.Output, "output", out, fields, at)
		set(&rates.CacheRead, "cache_read", read, fields, at)
		set(&rates.CacheWrite, "cache_write", write, fields, at)
	}
	if spec != nil {
		apply(spec.InputPrice, spec.OutputPrice, spec.CacheReadPrice, spec.CacheWritePrice, spec.PriceFields, spec.PriceUpdatedAt)
	}
	// Only inherited prices contribute the provider's effective date.
	inherit := func(dst **float64, name string, v float64) {
		if *dst == nil {
			set(dst, name, v, p.PriceFields, p.PriceUpdatedAt)
		}
	}
	inherit(&rates.Input, "input", p.InputPrice)
	inherit(&rates.Output, "output", p.OutputPrice)
	inherit(&rates.CacheRead, "cache_read", p.CacheReadPrice)
	inherit(&rates.CacheWrite, "cache_write", p.CacheWritePrice)
	return rates, effectiveAt
}

func rateValue(p *float64) float64 {
	if p == nil {
		return 0
	}
	return *p
}

func billUsage(e Entry, spec *model.AIModelSpec, stats usageStats, log *model.AIRequest) {
	rates, at := effectiveRates(e, spec)
	b := &model.AIBilling{Rates: rates, EffectiveAt: at, ReportedInput: stats.input, IncludedCache: stats.includedCache}
	log.Billing = b
	log.Input, log.Output = max(0, stats.input-stats.includedCache), stats.output
	log.CacheRead, log.CacheWrite = stats.cacheRead, stats.cacheWrite
	log.Metered = true
	log.Cost = 0
	log.Priced = stats.input >= stats.includedCache && (rates.Input != nil || rates.Output != nil || rates.CacheRead != nil || rates.CacheWrite != nil)
	var total float64
	charge := func(count int64, price *float64) {
		if count <= 0 {
			return
		}
		if price == nil {
			log.Priced = false
			return
		}
		total += float64(count) * *price
	}
	charge(log.Input, rates.Input)
	charge(log.Output, rates.Output)
	charge(log.CacheRead, rates.CacheRead)
	charge(log.CacheWrite, rates.CacheWrite)
	if log.Priced {
		log.Cost = total / 1e6
	}
	if log.CacheRead > 0 && rates.Input != nil && rates.CacheRead != nil {
		saved := float64(log.CacheRead) * (*rates.Input - *rates.CacheRead) / 1e6
		b.CacheSavings = &saved
	}
}
