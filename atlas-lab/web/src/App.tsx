import { useCallback, useEffect, useState } from 'react'
import { fetchOverview, usingMockData } from './api'
import type { DashboardEvent, DashboardOverview } from './types'
import './App.css'

type MetricKey = 'cpuPercent' | 'memoryPercent'

interface ResourceSnapshot {
  timestamp: string
  nodes: Array<{
    name: string
    cpuPercent: number | null
    memoryPercent: number | null
  }>
}

const securityCheckLabels = [
  ['runAsNonRoot', 'NON-ROOT'],
  ['readOnlyRootFilesystem', 'READ-ONLY ROOT'],
  ['privilegeEscalationDisabled', 'NO PRIVILEGE ESCALATION'],
  ['allCapabilitiesDropped', 'CAPABILITIES DROPPED'],
] as const

function percentLabel(value: number | null): string {
  return value === null ? 'No sample' : `${value.toFixed(1)}%`
}

function UsageBar({
  label,
  value,
  percent,
}: {
  label: string
  value: string | null
  percent: number | null
}) {
  const width = percent === null ? 0 : Math.min(Math.max(percent, 0), 100)

  return (
    <div className="usage-row">
      <div className="usage-label">
        <span>{label}</span>
        <strong>{value ?? 'Waiting for metrics'}</strong>
      </div>
      <div
        className="usage-track"
        role="meter"
        aria-label={`${label} utilization`}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={percent ?? 0}
      >
        <span className="usage-fill" style={{ width: `${width}%` }} />
      </div>
      <span className="usage-percent">{percentLabel(percent)}</span>
    </div>
  )
}

function websiteUrl(nodePort: number): string {
  const url = new URL(window.location.href)
  url.protocol = 'http:'
  url.port = String(nodePort)
  url.pathname = '/'
  url.search = ''
  url.hash = ''
  return url.toString()
}

function EventFeed({
  events,
  emptyMessage,
}: {
  events: DashboardEvent[]
  emptyMessage: string
}) {
  return (
    <div className="event-list">
      {events.map((event) => (
        <article
          className="event-item"
          key={`${event.namespace}/${event.reason}/${event.object}/${event.timestamp}`}
        >
          <span className={`event-marker ${event.type.toLowerCase()}`} />
          <div className="event-content">
            <div className="event-title-row">
              <strong>{event.reason}</strong>
              <time>{event.timestamp ? new Date(event.timestamp).toLocaleTimeString() : '—'}</time>
            </div>
            <p>{event.message || event.object || 'Kubernetes event'}</p>
            <span className="event-origin">
              {event.namespace}{event.object ? ` · ${event.object}` : ''}
            </span>
          </div>
        </article>
      ))}
      {events.length === 0 && <p className="event-empty">{emptyMessage}</p>}
    </div>
  )
}

function ResourceTrend({
  title,
  metric,
  nodes,
  history,
}: {
  title: string
  metric: MetricKey
  nodes: DashboardOverview['nodes']
  history: ResourceSnapshot[]
}) {
  const [hoveredIndex, setHoveredIndex] = useState<number | null>(null)
  const chart = { left: 44, right: 620, top: 16, bottom: 166 }
  const yPosition = (value: number) =>
    chart.bottom - (Math.min(Math.max(value, 0), 100) / 100) * (chart.bottom - chart.top)
  const firstSampleTime = Date.parse(history[0]?.timestamp ?? '')
  const lastSampleTime = Date.parse(history[history.length - 1]?.timestamp ?? '')
  const rawElapsedMs = lastSampleTime - firstSampleTime
  const elapsedMs = Number.isFinite(rawElapsedMs) ? Math.max(rawElapsedMs, 0) : 0
  const elapsedSeconds = Math.round(elapsedMs / 1_000)
  const historyLabel =
    history.length < 2 || elapsedMs === 0
      ? 'COLLECTING'
      : elapsedSeconds < 60
        ? `LAST ${elapsedSeconds}S`
        : `LAST ${Math.ceil(elapsedSeconds / 60)} MIN`
  const series = nodes.map((node) => {
    const points = history.flatMap((snapshot, index) => {
      const value = snapshot.nodes.find((sample) => sample.name === node.name)?.[metric]
      if (value === undefined || value === null) return []

      const x =
        elapsedMs > 0
          ? chart.left +
            ((Date.parse(snapshot.timestamp) - firstSampleTime) / elapsedMs) *
              (chart.right - chart.left)
          : chart.right
      return [{ index, x, y: yPosition(value), value }]
    })
    const color =
      node.site === 'Site A' ? '#4ed9bd' : node.site === 'Site B' ? '#b7a4ff' : '#9aabba'

    return {
      name: node.name,
      site: node.site,
      color,
      points,
      selectedPoint:
        hoveredIndex === null ? undefined : points.find((point) => point.index === hoveredIndex),
    }
  })
  const hasSamples = series.some((item) => item.points.length > 0)
  const hoveredSample =
    hoveredIndex === null ? undefined : history[hoveredIndex]
  const hoveredX =
    hoveredSample && elapsedMs > 0
      ? chart.left +
        ((Date.parse(hoveredSample.timestamp) - firstSampleTime) / elapsedMs) *
          (chart.right - chart.left)
      : hoveredSample
        ? chart.right
        : null

  return (
    <article className="trend-card">
      <div className="trend-heading">
        <h3>{title}</h3>
        <span>{historyLabel}</span>
      </div>
      <div className="trend-plot">
        {hasSamples ? (
          <svg
            viewBox="0 0 640 196"
            role="img"
            aria-label={`${title} by node. Move the pointer over the graph to compare values.`}
            preserveAspectRatio="none"
            onPointerMove={(event) => {
              if (history.length === 0) return
              const bounds = event.currentTarget.getBoundingClientRect()
              const localX = event.clientX - bounds.left
              const plotStart = (chart.left / 640) * bounds.width
              const plotEnd = (chart.right / 640) * bounds.width
              const ratio = Math.min(
                Math.max((localX - plotStart) / (plotEnd - plotStart), 0),
                1,
              )
              setHoveredIndex(Math.round(ratio * (history.length - 1)))
            }}
            onPointerLeave={() => setHoveredIndex(null)}
          >
            {[0, 50, 100].map((value) => {
              const y = yPosition(value)
              return (
                <g key={value}>
                  <line className="trend-gridline" x1={chart.left} y1={y} x2={chart.right} y2={y} />
                  <text className="trend-axis-label" x="2" y={y + 4}>{value}%</text>
                </g>
              )
            })}
            {hoveredX !== null && (
              <line
                className="trend-crosshair"
                x1={hoveredX}
                y1={chart.top}
                x2={hoveredX}
                y2={chart.bottom}
              />
            )}
            {series.map((item) => (
              <g key={item.name}>
                {item.points.length > 1 && (
                  <polyline
                    className="trend-line"
                    points={item.points.map((point) => `${point.x},${point.y}`).join(' ')}
                    stroke={item.color}
                  />
                )}
                {item.points.length > 0 && (
                  <circle
                    cx={item.points[item.points.length - 1]?.x}
                    cy={item.points[item.points.length - 1]?.y}
                    r="3.5"
                    fill={item.color}
                  />
                )}
                {item.selectedPoint && (
                  <circle
                    className="trend-hover-point"
                    cx={item.selectedPoint.x}
                    cy={item.selectedPoint.y}
                    r="5"
                    fill={item.color}
                  />
                )}
              </g>
            ))}
            <text className="trend-axis-label" x={chart.left} y="190">OLDEST</text>
            <text className="trend-axis-label" x={chart.right} y="190" textAnchor="end">NOW</text>
          </svg>
        ) : (
          <p className="trend-empty">Waiting for the first metrics sample…</p>
        )}
        {hoveredSample && (
          <div className="trend-tooltip" role="status">
            <strong>{new Date(hoveredSample.timestamp).toLocaleTimeString()}</strong>
            {series.map((item) => {
              return (
                <span key={item.name}>
                  <i style={{ backgroundColor: item.color }} />
                  {item.name}: {item.selectedPoint ? `${item.selectedPoint.value.toFixed(1)}%` : 'No sample'}
                </span>
              )
            })}
          </div>
        )}
      </div>
      <div className="trend-legend">
        {series.map((item) => (
          <span key={item.name}>
            <i style={{ backgroundColor: item.color }} />
            {item.site}
          </span>
        ))}
        <small>Samples every 5 seconds while this page is open</small>
      </div>
    </article>
  )
}

function App() {
  const [overview, setOverview] = useState<DashboardOverview | null>(null)
  const [resourceHistory, setResourceHistory] = useState<ResourceSnapshot[]>([])
  const [error, setError] = useState<string | null>(null)
  const [isRefreshing, setIsRefreshing] = useState(false)

  const loadOverview = useCallback(async (signal?: AbortSignal) => {
    try {
      const next = await fetchOverview(signal)
      setOverview(next)
      setResourceHistory((previous) => {
        const sample = {
          timestamp: next.generatedAt,
          nodes: next.nodes.map(({ name, cpuPercent, memoryPercent }) => ({
            name,
            cpuPercent,
            memoryPercent,
          })),
        }
        const lastSample = previous[previous.length - 1]
        if (
          lastSample &&
          Date.parse(sample.timestamp) - Date.parse(lastSample.timestamp) < 5_000
        ) {
          return [...previous.slice(0, -1), sample]
        }
        return [...previous, sample].slice(-72)
      })
      setError(null)
    } catch (requestError) {
      if (signal?.aborted) return
      setError(
        requestError instanceof Error
          ? requestError.message
          : 'Unable to load infrastructure data.',
      )
    }
  }, [])

  const refresh = useCallback(async () => {
    setIsRefreshing(true)
    try {
      await loadOverview()
    } finally {
      setIsRefreshing(false)
    }
  }, [loadOverview])

  useEffect(() => {
    const controller = new AbortController()
    let timer: number | undefined
    let disposed = false

    const poll = async () => {
      await loadOverview(controller.signal)
      if (!disposed) {
        timer = window.setTimeout(() => void poll(), 5_000)
      }
    }

    void poll()

    return () => {
      disposed = true
      controller.abort()
      if (timer !== undefined) window.clearTimeout(timer)
    }
  }, [loadOverview])

  const summary = overview?.summary
  const readyState = error && overview
    ? 'Stale data'
    : summary && summary.nodes > 0 && summary.readyNodes === summary.nodes
      ? 'Healthy'
      : 'Degraded'
  const updatedAt = overview
    ? new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', second: '2-digit' })
        .format(new Date(overview.generatedAt))
    : 'Waiting'

  return (
    <div className="app-shell">
      <header className="topbar">
        <a className="brand" href="/" aria-label="Atlas operations home">
          <img className="brand-mark" src="/atlas.svg" alt="" />
          <span className="brand-name">ATLAS<span>/OPS</span></span>
        </a>
        <div className="topbar-right">
          {usingMockData && <span className="mode-pill">MOCK DATA</span>}
          <span className={`connection-pill ${error ? 'connection-error' : ''}`}>
            <span className="connection-dot" />
            {error
              ? 'API UNAVAILABLE'
              : overview
                ? usingMockData
                  ? 'SAMPLE DATA'
                  : 'LIVE CLUSTER'
                : 'CONNECTING'}
          </span>
          <button
            className="refresh-button"
            type="button"
            onClick={() => void refresh()}
            disabled={isRefreshing}
          >
            <span className={isRefreshing ? 'refresh-icon is-spinning' : 'refresh-icon'}>↻</span>
            Refresh
          </button>
        </div>
      </header>

      <main className="dashboard">
        <section className="hero">
          <div>
            <p className="eyebrow">LOCAL RESILIENCE LAB <span> / </span> KUBERNETES</p>
            <h1>Infrastructure <em>overview</em></h1>
            <p className="hero-copy">
              A live read-only view of cluster health, workloads, and site distribution.
            </p>
          </div>
          <div className={`cluster-state ${readyState === 'Healthy' ? 'state-healthy' : 'state-warning'}`}>
            <span className="state-icon">{readyState === 'Healthy' ? '✓' : '!'}</span>
            <span>
              <strong>{overview ? readyState : 'Connecting'}</strong>
              <small>ATLAS-LAB · 3 NODES</small>
            </span>
          </div>
        </section>

        {error && (
          <div className="notice notice-error" role="alert">
            <strong>Could not refresh cluster data.</strong>
            <span>{error}</span>
          </div>
        )}

        {overview && !overview.metricsAvailable && (
          <div className="notice notice-info" role="status">
            <strong>Resource metrics are not available yet.</strong>
            <span>{overview.metricsMessage}</span>
          </div>
        )}

        <section className="summary-grid" aria-label="Cluster summary">
          <article className="summary-card">
            <span className="summary-label">NODES READY</span>
            <strong>{summary ? `${summary.readyNodes}/${summary.nodes}` : '--'}</strong>
            <span className="summary-foot">Kubernetes control plane + workers</span>
          </article>
          <article className="summary-card">
            <span className="summary-label">RUNNING PODS</span>
            <strong>{summary ? `${summary.runningPods}/${summary.pods}` : '--'}</strong>
            <span className="summary-foot">Across all namespaces</span>
          </article>
          <article className="summary-card">
            <span className="summary-label">LOGICAL SITES</span>
            <strong>02</strong>
            <span className="summary-foot">Site A and Site B · one laptop</span>
          </article>
          <a className="summary-card summary-card-alert summary-card-link" href="#warning-events">
            <span className="summary-label">WARNING EVENTS</span>
            <strong>{summary ? summary.warningEvents : '--'}</strong>
            <span className="summary-foot">Review recent warning events ↓</span>
          </a>
        </section>

        <section className="section-block warning-section" id="warning-events" aria-label="Warning events">
          <div className="section-heading">
            <div>
              <p className="eyebrow">ATTENTION</p>
              <h2>Warning events</h2>
            </div>
            <span className="section-meta">
              {summary ? `${summary.warningEvents} IN LATEST EVENT BATCH` : 'WAITING FOR API'}
            </span>
          </div>
          <div className="warning-feed">
            {overview ? (
              <EventFeed
                events={overview.warningEvents}
                emptyMessage="No warning events in the latest Kubernetes event batch."
              />
            ) : (
              <p className="event-empty">Waiting for event data…</p>
            )}
          </div>
        </section>

        <section className="section-block trends-section" aria-label="Resource usage trends">
          <div className="section-heading">
            <div>
              <p className="eyebrow">LIVE METRICS</p>
              <h2>Resource trends</h2>
            </div>
            <span className="section-meta">CLIENT HISTORY · UP TO 6 MINUTES</span>
          </div>
          <div className="trend-grid">
            <ResourceTrend
              title="CPU utilization"
              metric="cpuPercent"
              nodes={overview?.nodes ?? []}
              history={resourceHistory}
            />
            <ResourceTrend
              title="Memory utilization"
              metric="memoryPercent"
              nodes={overview?.nodes ?? []}
              history={resourceHistory}
            />
          </div>
        </section>

        <section className="section-block applications-section" aria-label="Hosted demo websites">
          <div className="section-heading">
            <div>
              <p className="eyebrow">APPLICATION LAYER</p>
              <h2>Hosted websites</h2>
            </div>
            <span className="section-meta">SEPARATE SERVICES · SHARED MULTI-SITE PLATFORM</span>
          </div>
          <div className="application-grid">
            {overview?.applications.map((application) => (
              <article
                className={`application-card ${application.available ? '' : 'application-unavailable'}`}
                key={application.resourceName}
              >
                <div className="application-card-top">
                  <span className="application-namespace">{application.namespace}/{application.resourceName}</span>
                  <span className="application-state">
                    <span />
                    {application.available ? 'AVAILABLE' : 'DEGRADED'}
                  </span>
                </div>
                <h3>{application.name}</h3>
                <p className="application-copy">
                  Independent website service with replicas distributed across both logical sites.
                </p>
                <div className="application-details">
                  <div>
                    <strong>{application.readyReplicas}/{application.desiredReplicas}</strong>
                    <span>READY REPLICAS</span>
                  </div>
                  <div>
                    <strong>Site A + Site B</strong>
                    <span>DESIGNED SPREAD · ONE LAPTOP</span>
                  </div>
                </div>
                <div className="security-checks">
                  <div className="security-heading">
                    <strong>DECLARED SECURITY SETTINGS</strong>
                    <span className={application.secure ? 'security-total' : 'security-total needs-review'}>
                      {application.secure ? '4/4 PASS' : 'REVIEW'}
                    </span>
                  </div>
                  <div className="security-list">
                    {securityCheckLabels.map(([key, label]) => {
                      const passed = application.securityChecks[key]
                      return (
                        <span className={passed ? 'security-check' : 'security-check failed-check'} key={key}>
                          <i>{passed ? '✓' : '!'}</i>
                          {label}
                        </span>
                      )
                    })}
                  </div>
                </div>
                <div className="application-card-footer">
                  <span>NODEPORT :{application.nodePort ?? '--'}</span>
                  {application.nodePort !== null && !usingMockData ? (
                    <a href={websiteUrl(application.nodePort)} target="_blank" rel="noreferrer">
                      Open website <span>↗</span>
                    </a>
                  ) : (
                    <span className="application-preview">
                      {usingMockData ? 'MOCK PREVIEW' : 'SERVICE URL UNAVAILABLE'}
                    </span>
                  )}
                </div>
              </article>
            ))}
            {overview?.applications.length === 0 && (
              <div className="empty-state">
                No demo websites are deployed yet. Run <code>./lab.sh deploy</code> to add them.
              </div>
            )}
            {!overview && (
              <div className="empty-state">Waiting for website deployment status…</div>
            )}
          </div>
          <p className="security-caveat">
            Security indicators check declared Kubernetes settings; they are not a vulnerability scan or penetration test.
          </p>
        </section>

        <section className="section-block">
          <div className="section-heading">
            <div>
              <p className="eyebrow">COMPUTE LAYER</p>
              <h2>Cluster nodes</h2>
            </div>
            <span className="section-meta">
              {overview ? `UPDATED ${updatedAt}` : 'WAITING FOR API'}
            </span>
          </div>
          <div className="node-grid">
            {overview?.nodes.map((node) => (
              <article className="node-card" key={node.name}>
                <div className="node-card-top">
                  <span className={`site-badge ${node.site.toLowerCase().replaceAll(' ', '-')}`}>
                    {node.site}
                  </span>
                  <span className={`ready-badge ${node.ready ? '' : 'not-ready'}`}>
                    <span />
                    {node.ready ? 'READY' : 'NOT READY'}
                  </span>
                </div>
                <h3>{node.name}</h3>
                <p className="node-version">{node.version ?? 'Kubernetes version unavailable'}</p>
                <div className="node-resources">
                  <UsageBar label="CPU" value={node.cpuUsage} percent={node.cpuPercent} />
                  <UsageBar label="MEMORY" value={node.memoryUsage} percent={node.memoryPercent} />
                </div>
                <div className="node-capacity">
                  <span>NODE LIMIT</span>
                  <span>{node.cpuCapacity ?? '--'} CPU · {node.memoryCapacity ?? '--'} RAM</span>
                </div>
              </article>
            ))}
            {!overview && (
              <div className="empty-state">
                {error ? 'Cluster data is unavailable. Use refresh to retry.' : 'Connecting to the cluster API…'}
              </div>
            )}
          </div>
        </section>

        <section className="lower-grid">
          <div className="section-block table-section">
            <div className="section-heading">
              <div>
                <p className="eyebrow">WORKLOADS</p>
                <h2>Pods</h2>
              </div>
              <span className="section-meta">{overview?.pods.length ?? 0} SHOWN</span>
            </div>
            <div className="table-scroll">
              <table>
                <thead>
                  <tr>
                    <th>NAME / NAMESPACE</th>
                    <th>STATUS</th>
                    <th>NODE</th>
                    <th>RESTARTS</th>
                    <th>CPU / MEMORY</th>
                  </tr>
                </thead>
                <tbody>
                  {overview?.pods.map((pod) => (
                    <tr key={`${pod.namespace}/${pod.name}`}>
                      <td>
                        <strong className="pod-name">{pod.name}</strong>
                        <span className="pod-namespace">{pod.namespace}</span>
                      </td>
                      <td>
                        <span
                          className={`pod-status ${
                            pod.ready
                              ? 'ready'
                              : pod.nodeReady === false
                                ? 'not-ready'
                                : pod.phase.toLowerCase()
                          }`}
                        >
                          <span />
                          {pod.ready
                            ? 'Ready'
                            : pod.nodeReady === false
                              ? 'Node unavailable'
                              : pod.phase}
                        </span>
                      </td>
                      <td className="mono">{pod.node}</td>
                      <td className={pod.restarts > 0 ? 'restart-count has-restarts' : 'restart-count'}>
                        {pod.restarts}
                      </td>
                      <td className="mono usage-cell">
                        {pod.cpuUsage ?? '--'} <span>/</span> {pod.memoryUsage ?? '--'}
                      </td>
                    </tr>
                  ))}
                  {!overview && (
                    <tr>
                      <td className="table-empty" colSpan={5}>Waiting for pod data…</td>
                    </tr>
                  )}
                  {overview?.pods.length === 0 && (
                    <tr>
                      <td className="table-empty" colSpan={5}>No pods returned by the API.</td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>
          </div>

          <aside className="section-block events-section">
            <div className="section-heading">
              <div>
                <p className="eyebrow">RECENT ACTIVITY</p>
                <h2>Events</h2>
              </div>
              <span className="section-meta">LATEST 12 · REFRESHES EVERY 10S</span>
            </div>
            {overview ? (
              <EventFeed
                events={overview.events}
                emptyMessage="No recent events reported."
              />
            ) : (
              <p className="event-empty">Waiting for event data…</p>
            )}
          </aside>
        </section>
      </main>

      <footer className="footer">
        <span>ATLAS OPERATIONS DASHBOARD</span>
        <span>READ-ONLY · REFRESHES EVERY 10 SECONDS</span>
        <span>LAST UPDATE {updatedAt}</span>
      </footer>
    </div>
  )
}

export default App
