import { createServer, type ServerResponse } from 'node:http'
import { getDashboardOverview } from './kubernetes.js'

const port = Number(process.env.PORT ?? '3000')

function sendJson(
  response: ServerResponse,
  statusCode: number,
  value: unknown,
): void {
  response.writeHead(statusCode, {
    'Cache-Control': 'no-store',
    'Content-Type': 'application/json; charset=utf-8',
    'X-Content-Type-Options': 'nosniff',
  })
  response.end(JSON.stringify(value))
}

const server = createServer(async (request, response) => {
  if (request.method !== 'GET') {
    sendJson(response, 405, { error: 'Method not allowed.' })
    return
  }

  if (request.url === '/healthz') {
    sendJson(response, 200, { status: 'ok' })
    return
  }

  if (request.url !== '/api/overview') {
    sendJson(response, 404, { error: 'Not found.' })
    return
  }

  try {
    sendJson(response, 200, await getDashboardOverview())
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Unknown Kubernetes API error.'
    console.error(`Dashboard data request failed: ${message}`)
    sendJson(response, 503, { error: 'Cluster data is temporarily unavailable.' })
  }
})

server.listen(port, '0.0.0.0', () => {
  console.log(`Atlas dashboard API listening on port ${port}.`)
})

server.on('error', (error) => {
  console.error('Dashboard API failed to start.', error)
  process.exitCode = 1
})
