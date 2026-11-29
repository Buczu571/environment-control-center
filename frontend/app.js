const environmentList = document.querySelector('#environment-list');
const refreshButton = document.querySelector('#refresh-button');

function metric(label, value, good = null) {
  const stateClass = good === null ? '' : good ? 'good' : 'bad';
  return `<div class="metric"><span>${label}</span><strong class="${stateClass}">${value}</strong></div>`;
}

function renderEnvironment(item) {
  const state = item.reachable ? 'online' : 'offline';
  const stateText = item.reachable ? 'DOSTĘPNY' : 'BRAK DOSTĘPU';
  const versionEnabled = item.versioning === 'Enabled';
  const publicBlocked = item.publicAccessBlocked === true;
  const abacEnabled = item.abacEnabled === true;
  const icon = { dev: '⌁', stage: '◇', prod: '⬡' }[item.environment] || '◈';
  return `<article class="env-card ${item.environment}">
    <div class="env-top"><div class="env-name"><span class="env-symbol">${icon}</span><div><div class="env-title">${item.environment}</div><div class="env-subtitle">AWS S3 BUCKET</div></div></div>
      <span class="status-pill ${state}">${stateText}</span></div>
    <div class="bucket-name">${item.bucket}</div>
    <div class="metric-list">
      ${metric('Połączenie z S3', item.reachable ? 'OK' : 'NIEDOSTĘPNE', item.reachable)}
      ${metric('Wersjonowanie', item.versioning.toUpperCase(), versionEnabled)}
      ${metric('Izolacja ABAC', item.abacEnabled === null ? 'NIEZNANA' : abacEnabled ? 'AKTYWNA' : 'WYŁĄCZONA', abacEnabled)}
      ${metric('Rola IAM', item.role, null)}
      ${metric('Blokada publicznego dostępu', item.publicAccessBlocked === null ? 'NIEZNANE' : publicBlocked ? 'AKTYWNA' : 'NIEAKTYWNA', publicBlocked)}
    </div>
    ${item.error ? `<div class="error-message">${escapeHtml(item.error)}</div>` : ''}
  </article>`;
}

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, character => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  })[character]);
}

async function refreshStatus() {
  refreshButton.disabled = true;
  refreshButton.innerHTML = '<span class="refresh-icon">↻</span> Sprawdzanie…';
  environmentList.innerHTML = '<div class="loading-card"><span class="loader"></span> Odczyt statusu z AWS…</div>';
  try {
    const response = await fetch('/api/status', { cache: 'no-store' });
    if (!response.ok) throw new Error(`Backend zwrócił HTTP ${response.status}`);
    const data = await response.json();
    const items = data.environments;
    const online = items.filter(item => item.reachable).length;
    const versioned = items.filter(item => item.versioning === 'Enabled').length;
    document.querySelector('#summary-total').textContent = items.length;
    document.querySelector('#summary-online').innerHTML = `${online}<small> / ${items.length}</small>`;
    document.querySelector('#summary-versioning').innerHTML = `${versioned}<small> / ${items.length}</small>`;
    document.querySelector('.region-stat').textContent = data.region;
    document.querySelector('.region-value').innerHTML = `<span>⌖</span> ${escapeHtml(data.region)}`;
    document.querySelector('#connection-dot').className = `pulse ${online === items.length ? 'online' : online ? '' : 'offline'}`;
    document.querySelector('#connection-text').textContent = online === items.length ? `Połączono · ${escapeHtml(data.profile)}` : `${online}/${items.length} bucketów dostępnych`;
    document.querySelector('#updated-at').textContent = `Ostatnia aktualizacja: ${new Date().toLocaleTimeString('pl-PL')}`;
    environmentList.innerHTML = items.map(renderEnvironment).join('');
  } catch (error) {
    document.querySelector('#connection-dot').className = 'pulse offline';
    document.querySelector('#connection-text').textContent = 'Brak połączenia z backendem';
    document.querySelector('#updated-at').textContent = 'Nie udało się pobrać danych';
    environmentList.innerHTML = `<div class="error-page">Nie można pobrać statusu. ${escapeHtml(error.message)}<br><br>Uruchom backend poleceniem <code>python backend/server.py</code>.</div>`;
  } finally {
    refreshButton.disabled = false;
    refreshButton.innerHTML = '<span class="refresh-icon">↻</span> Odśwież status';
  }
}

refreshButton.addEventListener('click', refreshStatus);
refreshStatus();
