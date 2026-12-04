/**
 * API Balance — the desktop status-bar chip.
 *
 * Shows how much is left on the provider of the model the composer is currently
 * on (`host.state.model`), read from this package's own backend:
 *   GET /api/plugins/api-balance/balance?model=<slug>
 * The chip never sees a credential — the Python half (dashboard/plugin_api.py)
 * resolves the provider and calls its balance endpoint.
 *
 * Token providers read in tokens ("◈ ApiDuck 60.7M"), DeepSeek in money in the
 * account's own currency ("◈ DeepSeek ¥63.29").
 *
 * Plain ESM, loaded uncompiled (jsx() calls, no JSX syntax) and deliberately on
 * the smallest plugin-SDK surface (Tip + query + host.state): the chip is loaded
 * by whatever desktop build the user runs, and an import that build does not
 * export takes the whole chip down, not just a popover.
 */

import { cn, haptic, host, Tip, useQuery, useValue } from '@hermes/plugin-sdk'
import { jsx, jsxs } from 'react/jsx-runtime'

const ID = 'api-balance'
const REFRESH_MS = 60_000

const CURRENCY_SYMBOLS = { CNY: '¥', USD: '$', EUR: '€', GBP: '£', RUB: '₽', JPY: '¥', KRW: '₩', HKD: 'HK$' }

/** 85_163_956 → "85.2M", 900 → "900". */
const compact = value => {
  if (!Number.isFinite(value)) {
    return '—'
  }

  const trim = text => text.replace(/\.0$/, '')
  const abs = Math.abs(value)

  if (abs >= 1e9) return trim((value / 1e9).toFixed(1)) + 'B'
  if (abs >= 1e6) return trim((value / 1e6).toFixed(1)) + 'M'
  if (abs >= 1e3) return trim((value / 1e3).toFixed(1)) + 'K'

  return String(Math.round(value))
}

/** Money in the currency the provider bills in: "¥63.29", "1 234.50 €". */
const money = (value, currency) => {
  if (!Number.isFinite(value)) {
    return '—'
  }
  const symbol = CURRENCY_SYMBOLS[currency] || (currency ? `${currency} ` : '')
  return `${symbol}${value.toFixed(2).replace(/\B(?=(\d{3})+(?!\d))/g, ' ')}`
}

/** The chip's text, or '' when there is nothing honest to show. */
const reading = data => {
  if (!data || !data.available || typeof data.remaining !== 'number') {
    return ''
  }
  if (data.unit === 'money') {
    return money(data.remaining, data.currency)
  }
  return data.unit === 'usd' ? '$' + money(data.remaining) : compact(data.remaining)
}

const REASONS = {
  no_endpoint: 'у провайдера нет endpoint для баланса',
  no_key: 'ключ провайдера не найден',
  unauthorized: 'провайдер отклонил ключ',
  unsupported_provider: 'провайдер не отдаёт баланс'
}

/** DeepSeek's peak windows in Moscow time (the schedule is fixed in UTC, MSK = UTC+3, no DST):
 *  Mon-Fri 04:00-07:00 and 09:00-13:00. Weekends are off-peak in full. */
const PEAK_WINDOWS_MSK = [[4, 7], [9, 13]]

/** Peak flag computed in the chip as well: the colour must not depend on the backend being up to
 *  date (or on a field an older backend does not send). */
const peakNow = () => {
  const moment = new Date(Date.now() + 3 * 60 * 60 * 1000) // Moscow wall clock
  const day = moment.getUTCDay()
  if (day === 0 || day === 6) {
    return false
  }
  const hour = moment.getUTCHours() + moment.getUTCMinutes() / 60
  return PEAK_WINDOWS_MSK.some(([from, to]) => hour >= from && hour < to)
}

/** "в 12:00 МСК" — the user reads times in Moscow time, the schedule itself is UTC. */
const mskTime = iso => {
  const moment = new Date(iso)
  if (Number.isNaN(moment.getTime())) {
    return ''
  }
  try {
    return moment.toLocaleTimeString('ru-RU', { timeZone: 'Europe/Moscow', hour: '2-digit', minute: '2-digit' })
  } catch {
    return moment.toISOString().slice(11, 16) + ' UTC'
  }
}

/** DeepSeek's own rate card: peak months 2x the off-peak rate on a fixed UTC window. */
const rateLine = data => {
  if (data.peak === true) {
    return `ПИК: тариф ×2${data.rate_changes_at ? ` до ${mskTime(data.rate_changes_at)} МСК` : ''}`
  }
  if (data.peak === false) {
    return `Не пик: половина тарифа${data.rate_changes_at ? `, пик с ${mskTime(data.rate_changes_at)} МСК` : ''}`
  }
  return ''
}

const tooltip = data => {
  if (!data) {
    return 'API Balance: нет данных'
  }

  const who = data.provider_label || data.provider || 'провайдер'

  if (!data.available) {
    return `API Balance — ${who}: ${REASONS[data.reason] || data.reason || 'недоступно'}`
  }

  const amount =
    data.unit === 'money'
      ? `${money(data.remaining, data.currency)}${data.currency ? ' ' + data.currency : ''}`
      : data.unit === 'usd'
        ? '$' + money(data.remaining)
        : `${data.remaining.toLocaleString('ru-RU')} токенов`
  const lines = [`Остаток: ${amount}`]

  if (typeof data.total === 'number' && typeof data.used === 'number') {
    lines.push(`Истрачено ${data.used.toLocaleString('ru-RU')} из ${data.total.toLocaleString('ru-RU')}`)
  }

  if (typeof data.topped_up === 'number') {
    lines.push(`Пополнено ${money(data.topped_up, data.currency)}`)
  }

  if (typeof data.granted === 'number' && data.granted > 0) {
    lines.push(`Бонусы ${money(data.granted, data.currency)}`)
  }

  if (data.peak !== undefined) {
    lines.push(rateLine(data))
  }

  lines.push(who)

  if (data.model) {
    lines.push(data.model)
  }

  if (data.hint) {
    lines.push(data.hint)
  }

  lines.push('Клик — обновить')

  return lines.join(' · ')
}

function BalanceChip({ rest }) {
  const model = useValue(host.state.model)
  const query = useQuery({
    queryKey: [ID, model],
    queryFn: () => rest(`/balance?model=${encodeURIComponent(model || '')}`),
    refetchInterval: REFRESH_MS,
    retry: false,
    staleTime: 30_000
  })

  const value = reading(query.data)

  if (!value) {
    return null
  }

  const data = query.data
  const who = String(data.provider_label || data.provider || '').trim()
  const label = who.length > 12 ? who.slice(0, 11) + '…' : who
  const share = typeof data.total === 'number' && data.total > 0 ? data.remaining / data.total : null
  const empty = data.spendable === false || (typeof data.remaining === 'number' && data.remaining <= 0)
  // DeepSeek's rate card drives the colour: peak (x2) orange, off-peak green. The backend's flag
  // wins when it sends one; otherwise the chip computes it from the clock (fixed MSK windows).
  const peak = typeof data.peak === 'boolean' ? data.peak : peakNow()
  // Inline colour, not a utility class: the chip must paint on any desktop build, whatever its
  // Tailwind theme knows. Muted tones on purpose — the chip sits in the status bar all day and a
  // saturated green/orange reads as an alert.
  const tint = empty ? '#c98686' : data.unit === 'money' ? (peak ? '#d9a878' : '#8db99b') : null
  const tone = share !== null && share < 0.05 ? 'text-(--ui-warning,var(--ui-text-secondary))' : 'text-(--ui-text-tertiary)'

  return jsx(Tip, {
    label: tooltip({ ...data, peak }),
    children: jsxs('button', {
      className: cn(
        'inline-flex h-full items-center gap-1 px-1.5 text-[0.6875rem] transition-colors',
        tone,
        'hover:bg-(--chrome-action-hover) hover:text-foreground'
      ),
      type: 'button',
      style: tint ? { color: tint } : undefined,
      onClick: () => {
        haptic('tap')
        query.refetch()
      },
      children: [
        jsx('span', { 'aria-hidden': true, children: '◈' }),
        label ? jsx('span', { className: 'font-bold', children: label }) : null,
        jsx('span', { className: 'font-bold tabular-nums', children: value })
      ]
    })
  })
}

export default {
  id: ID,
  name: 'API Balance',
  description: 'Remaining balance (tokens or money) on the provider of the selected model.',
  register(ctx) {
    ctx.register({
      id: 'chip',
      area: 'statusBar.right',
      order: 120,
      render: () => jsx(BalanceChip, { rest: (path, options) => ctx.rest(path, options) })
    })
  }
}
