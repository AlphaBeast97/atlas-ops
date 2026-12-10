export interface DashboardEvent {
  namespace: string
  type: string
  reason: string
  message: string
  object: string
  timestamp: string | null
}

export interface DashboardOverview {
  generatedAt: string
  summary: {
    nodes: number
    readyNodes: number
    pods: number
    runningPods: number
    warningEvents: number
  }
  metricsAvailable: boolean
  metricsMessage: string | null
  applications: Array<{
    name: string
    resourceName: string
    namespace: string
    desiredReplicas: number
    readyReplicas: number
    available: boolean
    nodePort: number | null
    securityChecks: {
      runAsNonRoot: boolean
      readOnlyRootFilesystem: boolean
      privilegeEscalationDisabled: boolean
      allCapabilitiesDropped: boolean
    }
    secure: boolean
  }>
  nodes: Array<{
    name: string
    site: string
    ready: boolean
    version: string | null
    cpuCapacity: string | null
    memoryCapacity: string | null
    cpuUsage: string | null
    memoryUsage: string | null
    cpuPercent: number | null
    memoryPercent: number | null
  }>
  pods: Array<{
    name: string
    namespace: string
    node: string
    nodeReady: boolean | null
    phase: string
    ready: boolean
    restarts: number
    cpuUsage: string | null
    memoryUsage: string | null
  }>
  events: DashboardEvent[]
  warningEvents: DashboardEvent[]
}
