const status = document.querySelector('[data-service-status]')
const statusLabel = document.querySelector('[data-service-label]')
const updated = document.querySelector('[data-service-updated]')

async function checkService() {
  try {
    const response = await fetch('/healthz', { cache: 'no-store' })
    if (!response.ok) throw new Error('Unhealthy response')
    status.dataset.state = 'up'
    statusLabel.textContent = 'Service operational'
    updated.textContent = `Last checked ${new Date().toLocaleTimeString()}`
  } catch {
    status.dataset.state = 'down'
    statusLabel.textContent = 'Service unavailable'
    updated.textContent = 'Health check failed'
  }
}

checkService()
window.setInterval(checkService, 5000)
