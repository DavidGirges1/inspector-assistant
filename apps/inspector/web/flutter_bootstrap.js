{{flutter_js}}
{{flutter_build_config}}

// A sealed startup waits for the exact, integrity-checked shell before opening
// the local database. An unsealed developer build still uses Flutter normally.
function startInspector() {
  _flutter.loader.load();
}
const inspectorSealed = /* inspector-release-offline */ false;
if (inspectorSealed && (!window.isSecureContext || !('serviceWorker' in navigator))) {
  const label = document.querySelector('#inspection-start span');
  if (label) label.textContent = 'Inspector needs a secure browser with offline storage support.';
} else if (inspectorSealed) {
  (function () {
    const scope = new URL('.', document.baseURI).href;
    const workerUrl = new URL('inspector-shell.js', document.baseURI);
    const bootToken = /* inspector-boot-token */ '__INSPECTOR_BOOT_TOKEN__';
    const state = {
      state: 'installing', offlineReady: false, version: '', appVersion: '',
      waitingVersion: '', waitingAppVersion: '', error: null, postponed: false,
    };
    let registration = null;
    let isBusy = false;
    let started = false;
    let initialError = null;
    let runningCheck = null;
    let lastCheckAt = 0;
    let syncNumber = 0;
    let lastWaiting = null;
    let latestInstalling = null;
    const watched = new WeakSet();

    function emit() {
      window.dispatchEvent(new CustomEvent('inspector-shell-state', {detail: {...state}}));
    }

    function showStartup(message, canRetry = false) {
      if (started) return;
      const label = document.querySelector('#inspection-start span');
      const retry = document.getElementById('inspection-retry');
      if (label) label.textContent = message;
      if (retry) retry.hidden = !canRetry;
    }

    function queryWorkerVersion(worker) {
      return new Promise(resolve => {
        if (!worker) return resolve(null);
        const mc = new MessageChannel();
        let timer;
        const finish = result => {
          clearTimeout(timer);
          mc.port1.close();
          resolve(result);
        };
        timer = setTimeout(() => finish(null), 5000);
        mc.port1.onmessage = ev => finish(ev.data || null);
        try { worker.postMessage({type: 'GET_VERSION'}, [mc.port2]); }
        catch (_) { finish(null); }
      });
    }

    async function syncVersions() {
      if (!registration) return;
      const run = ++syncNumber;
      const controller = navigator.serviceWorker.controller;
      const waiting = registration.waiting;
      const [info, wInfo] = await Promise.all([
        queryWorkerVersion(controller), queryWorkerVersion(waiting),
      ]);
      // Ignore stale async answers (e.g. an installer replaced its predecessor).
      if (run !== syncNumber) return;
      if (controller !== navigator.serviceWorker.controller || waiting !== registration.waiting) {
        return syncVersions();
      }
      state.offlineReady = Boolean(info && info.bootToken === bootToken);
      if (state.offlineReady) {
        state.version = info.version;
        state.appVersion = info.appVersion;
        if (!started) {
          started = true;
          startInspector();
        }
      } else if (controller && !started) {
        showStartup('A different app release is installed. Close all Inspector tabs and reopen. Your saved work stays on this device.', true);
      }
      if (waiting !== lastWaiting) {
        lastWaiting = waiting;
        state.postponed = false;
      }
      state.waitingVersion = wInfo?.version || '';
      state.waitingAppVersion = wInfo?.appVersion || '';
      if (!started && registration.active?.state === 'activated') {
        // An uncontrolled hard reload can bypass the old worker but must not
        // launch against different files or silently claim a verified update.
        state.state = 'error';
        showStartup('Close every Inspector tab, including this one, and reopen to use the installed release.', true);
      } else if (waiting && wInfo) {
        state.state = 'update-ready';
      } else if (registration.installing || waiting) {
        state.state = started ? 'update-downloading' : 'installing';
      } else if (state.offlineReady) {
        state.state = state.error ? 'error' : 'ready';
      } else if (!started && initialError) {
        state.state = 'error';
        showStartup(initialError, true);
      } else if (!started && (controller || registration.active)) {
        state.state = 'error';
        showStartup('Close every Inspector tab, including this one, and reopen to use the installed release.', true);
      }
      emit();
    }

    function watchInstalling(worker) {
      if (!worker || watched.has(worker)) return;
      watched.add(worker);
      latestInstalling = worker;
      let wasInstalled = false;
      state.state = started ? 'update-downloading' : 'installing';
      state.error = null;
      initialError = null;
      if (!started) showStartup('Verifying the offline app…');
      emit();
      worker.addEventListener('statechange', () => {
        if (worker.state === 'installed' || worker.state === 'activated') {
          wasInstalled = true;
          syncVersions();
        } else if (worker.state === 'redundant') {
          if (wasInstalled || latestInstalling !== worker) {
            syncVersions();
            return;
          }
          state.error = started
            ? 'Update download was interrupted or rejected. Keeping the working version.'
            : 'The app could not verify its offline files. Reconnect and try again.';
          initialError = state.error;
          syncVersions();
        }
      });
    }

    async function checkForUpdates(manual) {
      if (!registration) return {...state};
      if (runningCheck) return runningCheck;
      const now = Date.now();
      if (!manual && now - lastCheckAt < 60000) return {...state};
      lastCheckAt = now;
      if (manual) {
        state.error = null;
        state.postponed = false;
        state.state = 'checking';
        emit();
      }
      const run = async () => {
        try {
          await registration.update();
          if (registration.installing) watchInstalling(registration.installing);
        } catch (_) {
          if (manual) state.error = 'Could not reach the update server. Reconnect to check again.';
        }
        await syncVersions();
        return {...state};
      };
      runningCheck = run();
      try { return await runningCheck; } finally { runningCheck = null; }
    }

    window.__inspectorShell = {
      getState: () => ({...state}),
      checkForUpdates: manual => checkForUpdates(Boolean(manual)),
      // Keep the public bridge compatible with prior Flutter clients. Neither a
      // heartbeat nor a momentarily idle editor can prove that a peer is gone.
      // Let the browser activate only after ALL old controlled clients depart.
      applyUpdate: () => {
        if (!registration?.waiting) return;
        state.error = null;
        if (isBusy) state.postponed = false;
        emit();
      },
      setBusy: busy => { isBusy = Boolean(busy); },
      setPostponed: postponed => { state.postponed = Boolean(postponed); emit(); },
    };

    navigator.serviceWorker.addEventListener('controllerchange', () => {
      syncVersions();
    });
    // In case the cache is slow or the browser loses its installer, keep a
    // visible escape from startup rather than an endless spinner.
    setTimeout(() => showStartup('Still preparing the verified offline app. Check your connection or try again.', true), 30000);
    document.getElementById('inspection-retry')?.addEventListener('click', () => window.location.replace(scope));

    navigator.serviceWorker.register(workerUrl, {scope, updateViaCache: 'none'}).then(reg => {
      registration = reg;
      watchInstalling(reg.installing);
      reg.addEventListener('updatefound', () => watchInstalling(reg.installing));
      syncVersions();
      const foregroundCheck = () => {
        if (document.visibilityState === 'visible' && navigator.onLine && !reg.installing) checkForUpdates(false);
      };
      foregroundCheck();
      window.addEventListener('online', foregroundCheck);
      window.addEventListener('pageshow', foregroundCheck);
      document.addEventListener('visibilitychange', foregroundCheck);
      setInterval(foregroundCheck, 15 * 60 * 1000);
    }).catch(() => {
      state.state = 'unsupported';
      state.offlineReady = false;
      showStartup('Secure offline storage is unavailable in this browser. Open Inspector in a supported browser and try again.', true);
      emit();
    });
  })();
} else {
  startInspector();
}
