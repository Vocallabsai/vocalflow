'use strict';
// AgentPanda's Chrome extension: the toolbar popup. Shows whether the AgentPanda app and the call's tab are talking, and
// "Copy report" copies what the extension can see on the call's page (names and counts), for
// fixing it when Meet, Zoom or Teams changes.

const APPS = { meet: 'Google Meet', zoom: 'Zoom', teams: 'Microsoft Teams' };

function row(id, state, detail) {
  const el = document.getElementById(id);
  el.className = state; // 'ok' | 'warn' | ''
  el.querySelector('small').textContent = detail;
}

async function activeMeetTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  return tab;
}

async function pageReport(tab) {
  if (!tab?.id) return null;
  try {
    return await chrome.tabs.sendMessage(tab.id, { type: 'report' });
  } catch {
    return null; // not a Meet tab, or the page was open before the extension was installed
  }
}

function ago(ms) {
  const seconds = Math.round((Date.now() - ms) / 1000);
  return seconds < 60 ? `${seconds}s ago` : `${Math.round(seconds / 60)} min ago`;
}

async function refresh() {
  const [status, page] = await Promise.all([
    chrome.runtime.sendMessage({ type: 'status' }).catch(() => null),
    activeMeetTab().then(pageReport),
  ]);
  document.getElementById('version').textContent = status ? `v${status.version}` : '';

  const linked = status?.link === 'connected';
  row('app', linked ? 'ok' : '', linked
    ? (status.recording ? 'Connected · recording this meeting' : 'Connected · start a meeting in AgentPanda to record')
    : status?.link === 'connecting' ? 'Connecting…' : 'Not running. Open AgentPanda on this Mac.');

  const meeting = status?.meeting;
  const inCall = Boolean(page?.joined || meeting);
  row('meet', inCall ? 'ok' : '', inCall
    ? `In ${meeting?.title || (meeting?.app !== 'zoom' && meeting?.code) || 'a call'}`
    : page ? 'Not in a call yet' : 'Open a Meet, Zoom or Teams call in Chrome');
  document.querySelector('#meet strong').textContent = APPS[page?.app || meeting?.app] || 'Call';

  const names = (page?.participants || []).filter((p) => p.name && !p.self).map((p) => p.name);
  row('names', names.length ? 'ok' : inCall ? 'warn' : '', names.length
    ? names.slice(0, 4).join(', ') + (names.length > 4 ? ` +${names.length - 4}` : '')
    : inCall ? 'No one else found yet' : '—');

  const stats = page?.stats || status?.stats;
  const now = page?.speakingNow?.length ? `${page.speakingNow.join(', ')} now` : null;
  row('speaking', stats?.speakingEvents ? 'ok' : inCall ? 'warn' : '', stats?.speakingEvents
    ? now || `${stats.lastSpeaker || 'Someone'}, ${ago(stats.lastSpeakerAt)}`
    : inCall ? 'Waiting for someone to talk' : '—');

  // Start / Stop notes in AgentPanda, only on the user's click.
  const notes = document.getElementById('notes');
  notes.hidden = !linked;
  if (!busy) {
    notes.disabled = false;
    notes.textContent = status?.recording ? 'Stop notes' : 'Start notes';
    notes.dataset.action = status?.recording ? 'stop' : 'start';
  }

  let hint = '';
  if (!linked) hint = 'AgentPanda listens only on this Mac (127.0.0.1). Start the app and this turns green.';
  else if (inCall && !status.recording) hint = 'Names go into the transcript while AgentPanda records the meeting.';
  document.getElementById('hint').textContent = hint;
  return { status, page };
}

let busy = false;
document.getElementById('notes').addEventListener('click', async (event) => {
  const button = event.currentTarget;
  busy = true;
  button.disabled = true;
  button.textContent = button.dataset.action === 'stop' ? 'Stopping…' : 'Starting…';
  const answer = await chrome.runtime.sendMessage({ type: 'command', action: button.dataset.action }).catch(() => null);
  if (!answer?.ok) document.getElementById('hint').textContent = 'AgentPanda isn\u2019t connected. Open the app on this Mac.';
  // The app says when it starts or stops recording; the next refresh shows it.
  setTimeout(() => { busy = false; refresh(); }, 1500);
});

document.getElementById('report').addEventListener('click', async () => {
  const { status, page } = await refresh();
  const report = { extension: status, page, userAgent: navigator.userAgent, at: new Date().toISOString() };
  await navigator.clipboard.writeText(JSON.stringify(report, null, 2));
  document.getElementById('copied').textContent = 'Copied';
});

refresh();
setInterval(refresh, 1000);
