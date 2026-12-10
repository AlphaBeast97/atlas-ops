import assert from 'node:assert/strict'
import test from 'node:test'
import {
  isPodReady,
  mapKubernetesEvents,
  mapDemoApplications,
  parseCpuMillicores,
  parseMemoryBytes,
  resolveNodeCapacity,
} from './kubernetes.js'

test('parses Kubernetes CPU quantities', () => {
  assert.equal(parseCpuMillicores('250m'), 250)
  assert.equal(parseCpuMillicores('2'), 2_000)
  assert.equal(parseCpuMillicores('1500000n'), 1.5)
  assert.equal(parseCpuMillicores(undefined), null)
  assert.equal(parseCpuMillicores('not-a-quantity'), null)
})

test('parses Kubernetes memory quantities', () => {
  assert.equal(parseMemoryBytes('512Mi'), 512 * 1_024 ** 2)
  assert.equal(parseMemoryBytes('2Gi'), 2 * 1_024 ** 3)
  assert.equal(parseMemoryBytes('1000k'), 1_000_000)
  assert.equal(parseMemoryBytes(undefined), null)
  assert.equal(parseMemoryBytes('12Zi'), null)
})

test('uses configured Minikube node limits instead of host-reported capacity', () => {
  assert.deepEqual(
    resolveNodeCapacity(
      { cpu: '8', memory: '16169448Ki' },
      '2',
      '1800Mi',
    ),
    {
      cpu: '2',
      memory: '1800Mi',
      cpuMillicores: 2_000,
      memoryBytes: 1_800 * 1_024 ** 2,
    },
  )
})

test('does not report a pod ready when its assigned node is unavailable', () => {
  const pod = {
    metadata: { name: 'site-a-pod' },
    status: {
      conditions: [{ type: 'Ready', status: 'True' }],
      containerStatuses: [{ ready: true, restartCount: 0 }],
    },
  }

  assert.equal(isPodReady(pod, false), false)
  assert.equal(isPodReady(pod, true), true)
})

test('keeps warning events visible even when they are older than the latest 12 events', () => {
  const mapped = mapKubernetesEvents({
    items: Array.from({ length: 14 }, (_, index) => {
      const timestamp = new Date(Date.UTC(2026, 0, 1, 0, index)).toISOString()
      return {
        metadata: {
          name: `event-${index}`,
          namespace: 'atlas-demo',
          creationTimestamp: timestamp,
        },
        type: index < 2 ? 'Warning' : 'Normal',
        reason: `Reason${index}`,
        message: `Event ${index}`,
      }
    }),
  })

  assert.equal(mapped.events.length, 12)
  assert.equal(mapped.events[0]?.reason, 'Reason13')
  assert.equal(mapped.warningEvents.length, 2)
  assert.equal(mapped.warningEvents[0]?.reason, 'Reason1')
})

test('maps both demo websites to their live replica and NodePort status', () => {
  const applications = mapDemoApplications(
    {
      items: [
        {
          metadata: {
            name: 'atlas-demo',
            namespace: 'atlas-demo',
            annotations: { 'atlas-lab/display-name': 'Hearthside Coffee' },
          },
          spec: {
            replicas: 2,
            template: {
              spec: {
                securityContext: { runAsNonRoot: true },
                containers: [
                  {
                    securityContext: {
                      allowPrivilegeEscalation: false,
                      readOnlyRootFilesystem: true,
                      capabilities: { drop: ['ALL'] },
                    },
                  },
                ],
              },
            },
          },
          status: { readyReplicas: 1 },
        },
        {
          metadata: {
            name: 'atlas-demo-b',
            namespace: 'atlas-demo',
            annotations: { 'atlas-lab/display-name': 'Ridgeline Supply' },
          },
          spec: { replicas: 2 },
          status: { readyReplicas: 2 },
        },
        {
          metadata: { name: 'atlas-dashboard-ui', namespace: 'atlas-dashboard' },
          spec: { replicas: 2 },
          status: { readyReplicas: 2 },
        },
      ],
    },
    {
      items: [
        {
          metadata: { name: 'atlas-demo', namespace: 'atlas-demo' },
          spec: { ports: [{ nodePort: 30080 }] },
        },
        {
          metadata: { name: 'atlas-demo-b', namespace: 'atlas-demo' },
          spec: { ports: [{ nodePort: 30082 }] },
        },
      ],
    },
  )

  assert.deepEqual(applications, [
    {
      name: 'Hearthside Coffee',
      resourceName: 'atlas-demo',
      namespace: 'atlas-demo',
      desiredReplicas: 2,
      readyReplicas: 1,
      available: false,
      nodePort: 30080,
      securityChecks: {
        runAsNonRoot: true,
        readOnlyRootFilesystem: true,
        privilegeEscalationDisabled: true,
        allCapabilitiesDropped: true,
      },
      secure: true,
    },
    {
      name: 'Ridgeline Supply',
      resourceName: 'atlas-demo-b',
      namespace: 'atlas-demo',
      desiredReplicas: 2,
      readyReplicas: 2,
      available: true,
      nodePort: 30082,
      securityChecks: {
        runAsNonRoot: false,
        readOnlyRootFilesystem: false,
        privilegeEscalationDisabled: false,
        allCapabilitiesDropped: false,
      },
      secure: false,
    },
  ])
})
