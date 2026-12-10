import { mockOverview } from './mock'
import type { DashboardOverview } from './types'

export const usingMockData = import.meta.env.VITE_USE_MOCK_DATA === 'true'
const requestTimeoutMs = 6_000

function isDashboardOverview(value: unknown): value is DashboardOverview {
  if (typeof value !== 'object' || value === null) return false

  const record = value as Record<string, unknown>
  return (
    typeof record.generatedAt === 'string' &&
    typeof record.metricsAvailable === 'boolean' &&
    Array.isArray(record.applications) &&
    Array.isArray(record.nodes) &&
    Array.isArray(record.pods) &&
    Array.isArray(record.events) &&
    Array.isArray(record.warningEvents) &&
    typeof record.summary === 'object' &&
    record.summary !== null
  )
}

export async function fetchOverview(signal?: AbortSignal): Promise<DashboardOverview> {
  if (usingMockData) {
    return { ...mockOverview, generatedAt: new Date().toISOString() }
  }

  const timeoutSignal = AbortSignal.timeout(requestTimeoutMs)
  const requestSignal = signal
    ? AbortSignal.any([signal, timeoutSignal])
    : timeoutSignal

  try {
    const response = await fetch('/api/overview', {
      cache: 'no-store',
      headers: { Accept: 'application/json' },
      signal: requestSignal,
    })

    if (!response.ok) {
      throw new Error(`Dashboard API returned HTTP ${response.status}.`)
    }

    const payload: unknown = await response.json()
    if (!isDashboardOverview(payload)) {
      throw new Error('Dashboard API returned an invalid overview response.')
    }

    return payload
  } catch (error) {
    if (timeoutSignal.aborted && !signal?.aborted) {
      throw new Error('Dashboard refresh timed out; showing the last successful snapshot.')
    }
    throw error
  }
}
