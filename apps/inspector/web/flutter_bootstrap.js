{{flutter_js}}
{{flutter_build_config}}

// Don't start Flutter's retired worker; the release packager seals our shell.
_flutter.loader.load();
if (/* inspector-release-offline */ false && window.isSecureContext && 'serviceWorker' in navigator) {
  (function () {
    const scope = new URL('.', document.baseURI).href;
    const workerUrl = new URL('inspector-shell.js', document.baseURI);
    const state = {
      state: 'installing',
      offlineReady: false,
      version: '',
      appVersion: '',
      waitingVersion: '',
      waitingAppVersion: '',
      error: null,
      postponed: false,
    };
    let registration = null;
    let isBusy = false;
    let reloading = false;
    let pendingActivation = false;
    let lastCheckAt = 0;
    const peerBusy = new Map();
    let channel = null;

    function emit() {
      try {
        window.dispatchEvent(new CustomEvent('inspector-shell-state', {detail: Object.assign({}, state)}));
      } catch (_) {}
    }

    function queryWorkerVersion(worker) {
      return new Promise(resolve => {
        if (!worker) return resolve(null);
        try {
          const mc = new MessageChannel();
          const timer = setTimeout(() => resolve(null), 1500);
          mc.port1.onmessage = ev => {
            clearTimeout(timer);
            resolve(ev.data || null);
          };
          worker.postMessage({type: 'GET_VERSION'}, [mc.port2]);
        } catch (_) {
          resolve(null);
        }
      });
    }

    function anyBusy() {
      if (isBusy) return true;
      const cutoff = Date.now() - 12000;
      for (const [id, info] of peerBusy) {
        if (info.ts < cutoff) peerBusy.delete(id);
        else if (info.busy) return true;
      }
      return false;
    }

    async function syncVersions() {
      if (!registration) return;
      if (registration.active) {
        const info = await queryWorkerVersion(registration.active);
        if (info) {
          state.version = info.version || state.version;
          state.appVersion = info.appVersion || state.appVersion;
        }
      }
      if (registration.waiting) {
        const wInfo = await queryWorkerVersion(registration.waiting);
        if (wInfo) {
          state.waitingVersion = wInfo.version || '';
          state.waitingAppVersion = wInfo.appVersion || '';
        }
        state.state = 'update-ready';
        state.offlineReady = Boolean(navigator.serviceWorker.controller);
      } else {
        state.waitingVersion = '';
        state.waitingAppVersion = '';
        if (navigator.serviceWorker.controller) {
          state.offlineReady = true;
          if (state.state !== 'error') {
            state.state = 'ready';
          }
        }
      }
      emit();
    }

    function tryActivateWaiting() {
      if (!registration || !registration.waiting || anyBusy()) return false;
      pendingActivation = true;
      registration.waiting.postMessage({type: 'SKIP_WAITING'});
      return true;
    }

    function watchInstalling(worker) {
      if (!worker) return;
      state.state = navigator.serviceWorker.controller ? 'update-downloading' : 'installing';
      state.error = null;
      emit();
      worker.addEventListener('statechange', () => {
        if (worker.state === 'installed') {
          if (navigator.serviceWorker.controller) {
            state.postponed = false;
            syncVersions();
          } else {
            state.offlineReady = true;
            state.state = 'ready';
            syncVersions();
          }
        } else if (worker.state === 'activated') {
          syncVersions();
        } else if (worker.state === 'redundant') {
          state.error = navigator.serviceWorker.controller
            ? 'Update download was interrupted or rejected. Keeping the working version.'
            : 'Offline cache did not finish. Reconnect to try again.';
          state.state = 'error';
          emit();
        }
      });
    }

    async function checkForUpdates(manual) {
      if (!registration) return Object.assign({}, state);
      const now = Date.now();
      if (!manual && now - lastCheckAt < 60000) return Object.assign({}, state);
      lastCheckAt = now;
      if (manual) {
        state.error = null;
        state.postponed = false;
        state.state = 'checking';
        emit();
      }
      try {
        await registration.update();
        if (registration.waiting) {
          await syncVersions();
        } else if (!registration.installing) {
          state.state = navigator.serviceWorker.controller ? 'ready' : state.state;
          emit();
        }
      } catch (_) {
        if (manual) {
          state.error = 'Offline — reconnect to check for updates.';
          state.state = 'error';
          emit();
        }
      }
      return Object.assign({}, state);
    }

    try {
      channel = new BroadcastChannel('inspector-assistant-tabs');
      channel.addEventListener('message', ev => {
        const d = ev.data;
        if (!d || typeof d !== 'object' || !d.tabId) return;
        if (d.type === 'bye') peerBusy.delete(d.tabId);
        else peerBusy.set(d.tabId, {busy: Boolean(d.busy), ts: Date.now()});
      });
    } catch (_) {}

    window.__inspectorShell = {
      getState: () => Object.assign({}, state),
      checkForUpdates: manual => checkForUpdates(Boolean(manual)),
      applyUpdate: () => {
        if (anyBusy()) {
          state.error = 'Another tab or active edit is still open. Save first, then restart.';
          emit();
          return;
        }
        tryActivateWaiting();
      },
      setBusy: busy => {
        isBusy = Boolean(busy);
        if (!isBusy && pendingActivation && !anyBusy()) {
          window.location.reload();
        }
      },
      setPostponed: postponed => {
        state.postponed = Boolean(postponed);
        emit();
      },
    };

    navigator.serviceWorker.addEventListener('controllerchange', () => {
      if (reloading) return;
      if (!pendingActivation) {
        syncVersions();
        return;
      }
      if (anyBusy()) return;
      reloading = true;
      window.location.reload();
    });

    navigator.serviceWorker.register(workerUrl, {
      scope,
      updateViaCache: 'none',
    }).then(reg => {
      registration = reg;
      if (reg.installing) watchInstalling(reg.installing);
      reg.addEventListener('updatefound', () => watchInstalling(reg.installing));
      syncVersions();
      window.addEventListener('online', () => {
        if (document.visibilityState === 'visible') checkForUpdates(false);
      });
      setInterval(() => {
        if (document.visibilityState === 'visible' && navigator.onLine) {
          checkForUpdates(false);
        }
      }, 15 * 60 * 1000);
    }).catch(() => {
      state.state = 'unsupported';
      state.offlineReady = false;
      emit();
      console.warn('Offline startup is unavailable on this browser.');
    });
  })();
}
