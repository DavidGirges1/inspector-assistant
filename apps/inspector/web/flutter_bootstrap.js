{{flutter_js}}
{{flutter_build_config}}

// Don't start Flutter's retired worker; the release packager seals our shell.
_flutter.loader.load();
if (/* inspector-release-offline */ false && window.isSecureContext && 'serviceWorker' in navigator) {
  navigator.serviceWorker.register(new URL('inspector-shell.js', document.baseURI), {
    scope: new URL('.', document.baseURI).href,
    updateViaCache: 'none',
  }).catch(() => {
    // A blocked registration must not prevent normal online use.
    console.warn('Offline startup is unavailable on this browser.');
  });
}
