import { readFileSync } from 'node:fs'
import { request as httpsRequest } from 'node:https'

interface KubeMetadata {
  name: string
  namespace?: string
  labels?: Record<string, string>
  annotations?: Record<string, string>
  creationTimestamp?: string
}

interface KubeList<T> {
  items: T[]
}

interface KubeNode {
  metadata: KubeMetadata
  status?: {
    capacity?: Record<string, string>
    conditions?: Array<{ type: string; status: string }>
    nodeInfo?: { kubeletVersion?: string }
  }
}

interface KubeContainerStatus {
  ready: boolean
  restartCount: number
}

interface KubePod {
  metadata: KubeMetadata
  spec?: { nodeName?: string }
  status?: {
    phase?: string
    conditions?: Array<{ type: string; status: string }>
    containerStatuses?: KubeContainerStatus[]
  }
}

interface KubeDeployment {
  metadata: KubeMetadata
  spec?: {
    replicas?: number
    template?: {
      spec?: {
        securityContext?: { runAsNonRoot?: boolean }
        containers?: Array<{
          securityContext?: {
            allowPrivilegeEscalation?: boolean
            readOnlyRootFilesystem?: boolean
            capabilities?: { drop?: string[] }
          }
        }>
      }
    }
  }
  status?: { readyReplicas?: number }
}

interface KubeService {
  metadata: KubeMetadata
  spec?: { ports?: Array<{ nodePort?: number }> }
}

interface KubeEvent {
  metadata: KubeMetadata
  type?: string
  reason?: string
  message?: string
  eventTime?: string
  lastTimestamp?: string
  series?: { lastObservedTime?: string }
  involvedObject?: { kind?: string; name?: string }
}

interface NodeMetric {
  metadata: KubeMetadata
  usage: Record<string, string>
}

interface PodMetric {
  metadata: KubeMetadata
  containers: Array<{ usage: Record<string, string> }>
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

interface DashboardEvent {
  namespace: string
  type: string
  reason: string
  message: string
  object: string
  timestamp: string | null
}

const serviceAccountDirectory = '/var/run/secrets/kubernetes.io/serviceaccount'
const requestTimeoutMs = 8_000
const maxResponseBytes = 4 * 1024 * 1024

function requestKubernetes<T>(path: string): Promise<T> {
  const host = process.env.KUBERNETES_SERVICE_HOST
  const port = Number(process.env.KUBERNETES_SERVICE_PORT_HTTPS ?? '443')

  if (!host) {
    return Promise.reject(new Error('Kubernetes service host is not configured.'))
  }

  const token = readFileSync(`${serviceAccountDirectory}/token`, 'utf8').trim()
  const ca = readFileSync(`${serviceAccountDirectory}/ca.crt`)

  return new Promise((resolve, reject) => {
    const req = httpsRequest(
      {
        hostname: host,
        port,
        path,
        method: 'GET',
        ca,
        servername: 'kubernetes.default.svc',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${token}`,
        },
        timeout: requestTimeoutMs,
      },
      (response) => {
        let body = ''
        let receivedBytes = 0

        response.on('data', (chunk: Buffer | string) => {
          const text = chunk.toString()
          receivedBytes += Buffer.byteLength(text)
          if (receivedBytes > maxResponseBytes) {
            req.destroy(new Error('Kubernetes API response exceeded the size limit.'))
            return
          }
          body += text
        })

        response.on('end', () => {
          const statusCode = response.statusCode ?? 0
          if (statusCode < 200 || statusCode >= 300) {
            reject(new Error(`Kubernetes API returned HTTP ${statusCode}.`))
            return
          }

          try {
            resolve(JSON.parse(body) as T)
          } catch {
            reject(new Error('Kubernetes API returned invalid JSON.'))
          }
        })
      },
    )

    req.on('timeout', () => req.destroy(new Error('Kubernetes API request timed out.')))
    req.on('error', reject)
    req.end()
  })
}

export function parseCpuMillicores(quantity: string | undefined): number | null {
  if (!quantity) return null
  if (quantity.endsWith('n')) return Number(quantity.slice(0, -1)) / 1_000_000
  if (quantity.endsWith('u')) return Number(quantity.slice(0, -1)) / 1_000
  if (quantity.endsWith('m')) return Number(quantity.slice(0, -1))

  const cores = Number(quantity)
  return Number.isFinite(cores) ? cores * 1_000 : null
}

export function parseMemoryBytes(quantity: string | undefined): number | null {
  if (!quantity) return null

  const match = /^([0-9]+(?:\.[0-9]+)?)([a-zA-Z]*)$/.exec(quantity)
  if (!match) {
    const numeric = Number(quantity)
    return Number.isFinite(numeric) ? numeric : null
  }

  const magnitudeText = match[1]
  const suffix = match[2]
  if (magnitudeText === undefined || suffix === undefined) return null

  const magnitude = Number(magnitudeText)
  if (!Number.isFinite(magnitude)) return null
  const powers: Record<string, number> = {
    '': 1,
    k: 1_000,
    K: 1_000,
    M: 1_000 ** 2,
    G: 1_000 ** 3,
    T: 1_000 ** 4,
    P: 1_000 ** 5,
    E: 1_000 ** 6,
    Ki: 1_024,
    Mi: 1_024 ** 2,
    Gi: 1_024 ** 3,
    Ti: 1_024 ** 4,
    Pi: 1_024 ** 5,
    Ei: 1_024 ** 6,
  }

  const multiplier = powers[suffix]
  return multiplier === undefined ? null : magnitude * multiplier
}

function formatCpu(millicores: number | null): string | null {
  return millicores === null ? null : `${Math.round(millicores)}m`
}

function formatMemory(bytes: number | null): string | null {
  if (bytes === null) return null
  const mebibytes = bytes / 1_024 ** 2
  return `${Math.round(mebibytes)}Mi`
}

function percentage(usage: number | null, capacity: number | null): number | null {
  if (usage === null || capacity === null || capacity <= 0) return null
  return Math.round((usage / capacity) * 1_000) / 10
}

export function resolveNodeCapacity(
  reportedCapacity: Record<string, string>,
  configuredCpu?: string,
  configuredMemory?: string,
): {
  cpu: string | null
  memory: string | null
  cpuMillicores: number | null
  memoryBytes: number | null
} {
  const cpu = configuredCpu ?? reportedCapacity.cpu ?? null
  const memory = configuredMemory ?? reportedCapacity.memory ?? null
  const cpuMillicores = parseCpuMillicores(cpu ?? undefined)
  const memoryBytes = parseMemoryBytes(memory ?? undefined)

  if (configuredCpu !== undefined && (cpuMillicores === null || cpuMillicores <= 0)) {
    throw new Error('ATLAS_LAB_NODE_CPU_CAPACITY must be a positive Kubernetes CPU quantity.')
  }
  if (configuredMemory !== undefined && (memoryBytes === null || memoryBytes <= 0)) {
    throw new Error('ATLAS_LAB_NODE_MEMORY_CAPACITY must be a positive Kubernetes memory quantity.')
  }

  return { cpu, memory, cpuMillicores, memoryBytes }
}

function sumMetricValues(
  containers: Array<{ usage: Record<string, string> }> | undefined,
  key: 'cpu' | 'memory',
): number | null {
  if (!containers?.length) return null

  const values = containers.map((container) =>
    key === 'cpu'
      ? parseCpuMillicores(container.usage[key])
      : parseMemoryBytes(container.usage[key]),
  )

  if (values.some((value) => value === null)) return null
  return values.reduce<number>((total, value) => total + (value ?? 0), 0)
}

function nodeSite(node: KubeNode): string {
  const site = node.metadata.labels?.['lab.atlas/site']
  if (site === 'site-a') return 'Site A'
  if (site === 'site-b') return 'Site B'

  const labels = node.metadata.labels ?? {}
  if ('node-role.kubernetes.io/control-plane' in labels) return 'Control plane'
  if ('node-role.kubernetes.io/master' in labels) return 'Control plane'
  return 'Unassigned'
}

function nodeReady(node: KubeNode): boolean {
  return node.status?.conditions?.some(
    (condition) => condition.type === 'Ready' && condition.status === 'True',
  ) ?? false
}

export function isPodReady(pod: KubePod, assignedNodeIsReady: boolean): boolean {
  const readyCondition = pod.status?.conditions?.find((condition) => condition.type === 'Ready')
  const containerStatuses = pod.status?.containerStatuses ?? []
  const podReportedReady = readyCondition
    ? readyCondition.status === 'True'
    : containerStatuses.length > 0 && containerStatuses.every((status) => status.ready)

  return assignedNodeIsReady && podReportedReady
}

function eventTime(event: KubeEvent): string | null {
  return (
    event.series?.lastObservedTime ??
    event.lastTimestamp ??
    event.eventTime ??
    event.metadata.creationTimestamp ??
    null
  )
}

export function mapDemoApplications(
  deployments: KubeList<KubeDeployment>,
  services: KubeList<KubeService>,
): DashboardOverview['applications'] {
  const servicesByName = new Map(
    services.items
      .filter((service) => service.metadata.namespace === 'atlas-demo')
      .map((service) => [service.metadata.name, service]),
  )

  return deployments.items
    .filter((deployment) => deployment.metadata.namespace === 'atlas-demo')
    .map((deployment) => {
      const desiredReplicas = deployment.spec?.replicas ?? 0
      const readyReplicas = deployment.status?.readyReplicas ?? 0
      const service = servicesByName.get(deployment.metadata.name)
      const nodePort = service?.spec?.ports?.find((port) => port.nodePort !== undefined)?.nodePort
      const podSpec = deployment.spec?.template?.spec
      const containerSecurity = podSpec?.containers?.[0]?.securityContext
      const securityChecks = {
        runAsNonRoot: podSpec?.securityContext?.runAsNonRoot === true,
        readOnlyRootFilesystem: containerSecurity?.readOnlyRootFilesystem === true,
        privilegeEscalationDisabled: containerSecurity?.allowPrivilegeEscalation === false,
        allCapabilitiesDropped: containerSecurity?.capabilities?.drop?.includes('ALL') ?? false,
      }

      return {
        name: deployment.metadata.annotations?.['atlas-lab/display-name'] ?? deployment.metadata.name,
        resourceName: deployment.metadata.name,
        namespace: 'atlas-demo',
        desiredReplicas,
        readyReplicas,
        available: desiredReplicas > 0 && readyReplicas >= desiredReplicas,
        nodePort: nodePort ?? null,
        securityChecks,
        secure: Object.values(securityChecks).every(Boolean),
      }
    })
    .sort((left, right) => left.name.localeCompare(right.name))
}

export function mapKubernetesEvents(eventList: KubeList<KubeEvent>): {
  events: DashboardEvent[]
  warningEvents: DashboardEvent[]
} {
  const mappedEvents = eventList.items
    .map((event) => ({
      namespace: event.metadata.namespace ?? 'cluster',
      type: event.type ?? 'Normal',
      reason: event.reason ?? 'Event',
      message: event.message ?? '',
      object: [event.involvedObject?.kind, event.involvedObject?.name].filter(Boolean).join('/'),
      timestamp: eventTime(event),
    }))
    .sort((left, right) => Date.parse(right.timestamp ?? '') - Date.parse(left.timestamp ?? ''))

  const warningEvents = mappedEvents.filter((event) => event.type === 'Warning')
  return {
    events: mappedEvents.slice(0, 12),
    warningEvents,
  }
}

export async function getDashboardOverview(): Promise<DashboardOverview> {
  const [nodeList, podList, eventList, deploymentList, serviceList] = await Promise.all([
    requestKubernetes<KubeList<KubeNode>>('/api/v1/nodes'),
    requestKubernetes<KubeList<KubePod>>('/api/v1/pods'),
    requestKubernetes<KubeList<KubeEvent>>('/api/v1/events?limit=100'),
    requestKubernetes<KubeList<KubeDeployment>>('/apis/apps/v1/namespaces/atlas-demo/deployments'),
    requestKubernetes<KubeList<KubeService>>('/api/v1/namespaces/atlas-demo/services'),
  ])

  const [nodeMetricsResult, podMetricsResult] = await Promise.allSettled([
    requestKubernetes<KubeList<NodeMetric>>('/apis/metrics.k8s.io/v1beta1/nodes'),
    requestKubernetes<KubeList<PodMetric>>('/apis/metrics.k8s.io/v1beta1/pods'),
  ])
  const metricsAvailable =
    nodeMetricsResult.status === 'fulfilled' && podMetricsResult.status === 'fulfilled'
  const nodeMetrics = metricsAvailable ? nodeMetricsResult.value.items : []
  const podMetrics = metricsAvailable ? podMetricsResult.value.items : []
  const nodeMetricsByName = new Map(nodeMetrics.map((metric) => [metric.metadata.name, metric]))
  const podMetricsByName = new Map(
    podMetrics.map((metric) => [`${metric.metadata.namespace}/${metric.metadata.name}`, metric]),
  )
  const nodeReadinessByName = new Map(nodeList.items.map((node) => [node.metadata.name, nodeReady(node)]))

  const nodes = nodeList.items.map((node) => {
    const capacity = node.status?.capacity ?? {}
    const metric = nodeMetricsByName.get(node.metadata.name)
    const nodeCapacity = resolveNodeCapacity(
      capacity,
      process.env.ATLAS_LAB_NODE_CPU_CAPACITY,
      process.env.ATLAS_LAB_NODE_MEMORY_CAPACITY,
    )
    const cpuUsage = parseCpuMillicores(metric?.usage.cpu)
    const memoryUsage = parseMemoryBytes(metric?.usage.memory)

    return {
      name: node.metadata.name,
      site: nodeSite(node),
      ready: nodeReady(node),
      version: node.status?.nodeInfo?.kubeletVersion ?? null,
      cpuCapacity: nodeCapacity.cpu,
      memoryCapacity: nodeCapacity.memory,
      cpuUsage: formatCpu(cpuUsage),
      memoryUsage: formatMemory(memoryUsage),
      cpuPercent: percentage(cpuUsage, nodeCapacity.cpuMillicores),
      memoryPercent: percentage(memoryUsage, nodeCapacity.memoryBytes),
    }
  })

  const pods = podList.items.map((pod) => {
    const metric = podMetricsByName.get(`${pod.metadata.namespace ?? 'default'}/${pod.metadata.name}`)
    const statuses = pod.status?.containerStatuses ?? []
    const nodeName = pod.spec?.nodeName

    return {
      name: pod.metadata.name,
      namespace: pod.metadata.namespace ?? 'default',
      node: nodeName ?? 'Unscheduled',
      nodeReady: nodeName ? nodeReadinessByName.get(nodeName) ?? false : null,
      phase: pod.status?.phase ?? 'Unknown',
      ready: isPodReady(pod, nodeName ? nodeReadinessByName.get(nodeName) ?? false : false),
      restarts: statuses.reduce((total, status) => total + status.restartCount, 0),
      cpuUsage: formatCpu(sumMetricValues(metric?.containers, 'cpu')),
      memoryUsage: formatMemory(sumMetricValues(metric?.containers, 'memory')),
    }
  })

  const mappedEvents = mapKubernetesEvents(eventList)

  return {
    generatedAt: new Date().toISOString(),
    summary: {
      nodes: nodes.length,
      readyNodes: nodes.filter((node) => node.ready).length,
      pods: pods.length,
      runningPods: pods.filter((pod) => pod.phase === 'Running').length,
      warningEvents: mappedEvents.warningEvents.length,
    },
    metricsAvailable,
    metricsMessage: metricsAvailable
      ? null
      : 'Metrics are unavailable. Enable metrics-server or wait for its first sample.',
    applications: mapDemoApplications(deploymentList, serviceList),
    nodes,
    pods,
    events: mappedEvents.events,
    warningEvents: mappedEvents.warningEvents,
  }
}
