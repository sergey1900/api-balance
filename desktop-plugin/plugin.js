/**
 * API Balance — a status-bar chip that shows how much is left on the inference
 * provider the current profile runs on (tokens for token providers, money for
 * DeepSeek).
 *
 * The chip holds no credentials and never talks to a provider: it reads
 * `GET /api/plugins/api-balance/balance` through `ctx.rest`, which resolves the active
 * provider, hits that provider's own balance endpoint and reports the remainder. When the
 * provider has no balance API, the chip says so instead of inventing a number.
 *
 * Data comes from the app's shared React Query client, so the read dedupes/polls like any core
 * screen; `ctx.onDispose` stops the timer when the plugin is disabled or reloaded.
 */

import { Button, host, icons, Popover, PopoverContent, PopoverTrigger, STATUSBAR_AREAS, haptic, usePluginI18n, useQuery, useValue } from '@hermes/plugin-sdk'
import { useEffect, useState } from 'react'
import { jsx, jsxs } from 'react/jsx-runtime'

const ID = 'api-balance'
const REFRESH_MS = 120_000

// The balance belongs to the provider of the SELECTED model, not to whichever provider the
// config's `model:` block still names. `host.state.model` is the composer's live model slug
// (the runtime-resolved model of the focused chat), so it rides both the query key — a model
// switch re-reads instantly — and the backend call, which resolves that model's provider.
function useBalance(model) {
  return useQuery({
    queryKey: ['api-balance', 'balance', model],
    queryFn: () => rest(model ? `/balance?model=${encodeURIComponent(model)}` : '/balance'),
    refetchInterval: REFRESH_MS,
    staleTime: 60_000,
    retry: false
  })
}

// `ctx.rest` only exists inside register(); the chip component reads the balance through this
// module-level handle, which register() installs before the first render.
let rest = () => Promise.reject(new Error('api-balance backend is not ready'))


const EN = {
  title: 'API Balance',
  loading: 'Reading balance…',
  unavailable: 'Balance unavailable',
  tokensLeft: n => `${n} tokens left`,
  refresh: 'Refresh',
  provider: 'Provider',
  model: 'Model',
  used: 'Used',
  total: 'Limit',
  requests: 'Requests',
  currency: 'Currency',
  granted: 'Granted',
  topUp: 'Topped up',
  lastUsed: 'Last request',
  open: 'Open provider console',
  reasonNoEndpoint: 'No endpoint configured for the active provider.',
  reasonNoKey: 'The provider key is missing from this profile.',
  reasonUnauthorized: 'The provider rejected the key (401).',
  reasonUnsupported: 'This provider exposes no balance endpoint.',
  reasonOffline: 'The provider did not answer.',
}

const LOCALES = {
  en: EN,
  ru: {
    title: 'API Balance',
    loading: 'Читаю остаток…',
    unavailable: 'Остаток недоступен',
    tokensLeft: n => `${n} токенов осталось`,
    refresh: 'Обновить',
    provider: 'Провайдер',
    model: 'Модель',
    used: 'Израсходовано',
    total: 'Лимит',
    requests: 'Запросов',
    currency: 'Валюта',
    granted: 'Бонусы',
    topUp: 'Пополнено',
    lastUsed: 'Последний запрос',
    open: 'Открыть консоль провайдера',
    reasonNoEndpoint: 'У активного провайдера не настроен endpoint.',
    reasonNoKey: 'В профиле нет ключа провайдера.',
    reasonUnauthorized: 'Провайдер отклонил ключ (401).',
    reasonUnsupported: 'У этого провайдера нет эндпоинта баланса.',
    reasonOffline: 'Провайдер не ответил.'
  }
}

// The i18n registry flattens nested objects away, so a reason code maps to a flat key here.
const REASON_KEYS = {
  no_endpoint: 'reasonNoEndpoint',
  no_key: 'reasonNoKey',
  unauthorized: 'reasonUnauthorized',
  unsupported_provider: 'reasonUnsupported'
}

function reasonText(t, data) {
  return t(REASON_KEYS[data?.reason] ?? 'reasonOffline')
}

const CSS = `
.tb-chip{display:inline-flex;align-items:center;gap:4px;height:100%;padding:0 6px;font-size:0.6875rem;line-height:1;
  color:var(--ui-text-tertiary);transition:color .12s ease,background-color .12s ease}
.tb-chip:hover{color:var(--ui-text-primary)}
.tb-chip[data-state=warn]{color:var(--ui-orange)}
.tb-chip[data-state=error]{color:var(--ui-red)}
.tb-chip svg{width:12px;height:12px;flex:none}
.tb-panel{min-width:260px;max-width:320px;padding:10px 12px;font-size:12px;line-height:1.5}
.tb-head{display:flex;align-items:baseline;justify-content:space-between;gap:10px;margin-bottom:8px}
.tb-head-title{font-weight:600;color:var(--ui-text-primary)}
.tb-amount{font-variant-numeric:tabular-nums;color:var(--ui-text-primary)}
.tb-bar{position:relative;height:4px;border-radius:2px;background:var(--ui-bg-quaternary);overflow:hidden;margin:2px 0 10px}
.tb-bar>i{position:absolute;inset:0 auto 0 0;background:var(--ui-accent);border-radius:2px;transition:width .3s ease}
.tb-rows{display:grid;grid-template-columns:auto 1fr;gap:2px 10px;margin:0}
.tb-rows>dt{color:var(--ui-text-tertiary);white-space:nowrap}
.tb-rows>dd{margin:0;color:var(--ui-text-secondary);text-align:right;font-variant-numeric:tabular-nums;
  overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.tb-note{margin-top:8px;color:var(--ui-text-quaternary);font-size:11px;line-height:1.45}
.tb-actions{display:flex;gap:6px;margin-top:10px;padding-top:8px;border-top:1px solid var(--ui-stroke-secondary)}
`

const CURRENCY_SYMBOLS = { CNY: '¥', USD: '$', EUR: '€', GBP: '£', RUB: '₽', JPY: '¥', KRW: '₩', HKD: 'HK$' }

/** Money as text: "¥63.29", "1 234.50 €" — the provider's own currency, never a guessed one. */
function moneyText(value, currency, digits = 2) {
  if (!Number.isFinite(value)) {
    return '—'
  }
  const symbol = CURRENCY_SYMBOLS[currency] || (currency ? `${currency} ` : '')
  return `${symbol}${value.toFixed(digits).replace(/\B(?=(\d{3})+(?!\d))/g, ' ')}`
}

/** 85_163_956 → "85.2M"; keeps the chip narrow at any balance. */
function compact(value, unit, currency) {
  if (!Number.isFinite(value)) {
    return '—'
  }
  if (unit === 'money') {
    return moneyText(value, currency)
  }
  if (unit === 'usd') {
    return `$${value < 10 ? value.toFixed(2) : Math.round(value)}`
  }
  const abs = Math.abs(value)
  const units = [[1e9, 'B'], [1e6, 'M'], [1e3, 'K']]
  for (const [size, suffix] of units) {
    if (abs >= size) {
      const scaled = value / size
      return `${scaled >= 100 ? scaled.toFixed(0) : scaled.toFixed(1).replace(/\.0$/, '')}${suffix}`
    }
  }
  return String(Math.round(value))
}

function exact(value, unit, currency) {
  if (!Number.isFinite(value)) {
    return '—'
  }
  if (unit === 'money') {
    return moneyText(value, currency)
  }
  if (unit === 'usd') {
    return `$${value.toFixed(2)}`
  }
  return String(Math.round(value)).replace(/\B(?=(\d{3})+(?!\d))/g, ' ')
}

/** Low on credit: a tenth of a known limit, or literally nothing left on a no-limit provider. */
function lowBalance(data) {
  if (!data) {
    return false
  }
  if (data.total) {
    return data.remaining / data.total < 0.1
  }
  return Number.isFinite(data.remaining) && data.remaining <= 0
}

/** " CNY" after a money amount: "¥" alone does not say which currency the provider billed in. */
function amountCode(data) {
  return data.unit === 'money' && data.currency ? ` ${data.currency}` : ''
}

function Chip() {
  const t = usePluginI18n(ID)
  const [open, setOpen] = useState(false)
  // The composer's live model slug — the model the user has picked (empty until the app
  // resolves one). Changing it swaps the query key, so the chip re-reads immediately.
  const model = useValue(host.state.model)
  const query = useBalance(model)
  const data = query.data ?? null
  // "If available": a provider with no balance API shows nothing at all rather than a fake dash.
  if (data && !data.available) {
    return null
  }
  const state = !data ? 'idle' : data.spendable === false ? 'error' : lowBalance(data) ? 'warn' : 'ok'

  // "GridAPI: 49.2M" — the provider the number belongs to rides between the icon and the digits,
  // so a switch of model is visible in the bar itself, not only in the popover.
  const providerName = data?.provider_label || data?.provider || ''
  const label = !data ? '…' : [providerName && `${providerName}:`, compact(data.remaining, data.unit, data.currency)]
    .filter(Boolean)
    .join(' ')
  const tip = !data ? t('loading') : `${t('title')}: ${exact(data.remaining, data.unit, data.currency)}${amountCode(data)} · ${providerName || data.provider}`

  return jsxs(Popover, {
    open,
    onOpenChange: value => {
      haptic('tap')
      setOpen(value)
      if (value) {
        void query.refetch()
      }
    },
    children: [
      jsx(PopoverTrigger, {
        asChild: true,
        children: jsx('button', {
          type: 'button',
          className: 'tb-chip',
          'data-state': state,
          'aria-label': tip,
          children: jsxs('span', {
            className: 'inline-flex items-center gap-1',
            children: [jsx(icons.CreditCard, {}), jsx('span', { className: 'tabular-nums', children: label })]
          })
        })
      }),
      jsx(PopoverContent, {
        side: 'top',
        align: 'end',
        className: 'tb-panel',
        'aria-label': t('title'),
        children: jsx(Panel, { data, query, t })
      })
    ]
  })
}

function Panel({ data, query, t }) {
  if (!data) {
    return jsx('div', { className: 'tb-note', children: t('loading') })
  }
  if (!data.available) {
    return jsxs('div', { children: [
      jsx('div', { className: 'tb-head-title', children: t('unavailable') }),
      jsx('div', { className: 'tb-note', children: reasonText(t, data) }),
      jsx('div', { className: 'tb-note', children: `${t('provider')}: ${data.provider}` }),
      jsx('div', { className: 'tb-actions', children: jsx(Button, {
        variant: 'ghost', size: 'micro', onClick: () => void query.refetch(), children: t('refresh')
      }) })
    ] })
  }
  const pct = data.total ? Math.max(0, Math.min(100, (data.remaining / data.total) * 100)) : null
  const amount = exact(data.remaining, data.unit, data.currency)
  const rows = [
    [t('provider'), data.provider_label || data.label || data.provider],
    [t('model'), data.model],
    data.currency && [t('currency'), data.currency],
    data.total != null && [t('total'), exact(data.total, data.unit, data.currency)],
    data.used != null && [t('used'), exact(data.used, data.unit, data.currency)],
    data.topped_up != null && [t('topUp'), exact(data.topped_up, data.unit, data.currency)],
    data.granted != null && [t('granted'), exact(data.granted, data.unit, data.currency)],
    data.requests != null && [t('requests'), String(data.requests)],
    data.last_used_at && [t('lastUsed'), new Date(data.last_used_at).toLocaleString()]
  ].filter(Boolean)

  return jsxs('div', { children: [
    jsxs('div', { className: 'tb-head', children: [
      jsx('span', { className: 'tb-head-title', children: t('title') }),
      jsx('span', { className: 'tb-amount', children: amount })
    ] }),
    pct != null && jsx('div', { className: 'tb-bar', children: jsx('i', { style: { width: `${pct}%` } }) }),
    jsx('dl', { className: 'tb-rows', children: rows.flatMap(([term, value]) => [
      jsx('dt', { children: term }, `${term}-t`),
      jsx('dd', { title: value, children: value }, `${term}-d`)
    ]) }),
    data.hint && jsx('div', { className: 'tb-note', children: data.hint }),
    jsx('div', { className: 'tb-actions', children: jsx(Button, {
      variant: 'ghost', size: 'micro', onClick: () => void query.refetch(), children: t('refresh')
    }) })
  ] })
}

export default {
  id: ID,
  name: 'API Balance',
  description: 'Remaining balance (tokens or money) on the provider of the selected model, with a breakdown popover.',
  register(ctx) {
    rest = ctx.rest
    ctx.i18n.register(LOCALES)
    const style = document.createElement('style')
    style.textContent = CSS
    document.head.append(style)
    ctx.onDispose(() => style.remove())
    ctx.register({ id: 'chip', area: STATUSBAR_AREAS.right, order: 20, render: () => jsx(Chip, {}) })
  }
}
